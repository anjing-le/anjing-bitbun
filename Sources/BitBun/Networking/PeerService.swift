import Combine
import Foundation
import MultipeerConnectivity

enum PeerWireMessageError: Error, Equatable {
    case envelopeTooLarge
    case unsupportedVersion
    case invalidPayload
    case textTooLarge
}

struct PeerWireMessage: Codable, Equatable {
    enum Kind: String, Codable {
        case clipboardText = "clipboard.text"
        case acknowledgement
    }

    static let currentVersion: UInt8 = 1
    static let maximumTextBytes = 256 * 1_024
    static let maximumEnvelopeBytes = 512 * 1_024

    let version: UInt8
    let id: UUID
    let kind: Kind
    let text: String?

    static func clipboardText(id: UUID = UUID(), text: String) -> Self {
        Self(version: currentVersion, id: id, kind: .clipboardText, text: text)
    }

    static func acknowledgement(for id: UUID) -> Self {
        Self(version: currentVersion, id: id, kind: .acknowledgement, text: nil)
    }

    func encoded() throws -> Data {
        try validate()
        let data = try JSONEncoder().encode(self)
        guard data.count <= Self.maximumEnvelopeBytes else {
            throw PeerWireMessageError.envelopeTooLarge
        }
        return data
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumEnvelopeBytes else {
            throw PeerWireMessageError.envelopeTooLarge
        }
        let message = try JSONDecoder().decode(Self.self, from: data)
        try message.validate()
        return message
    }

    private func validate() throws {
        guard version == Self.currentVersion else {
            throw PeerWireMessageError.unsupportedVersion
        }

        switch kind {
        case .clipboardText:
            guard let text, !text.isEmpty else {
                throw PeerWireMessageError.invalidPayload
            }
            guard text.utf8.count <= Self.maximumTextBytes else {
                throw PeerWireMessageError.textTooLarge
            }
        case .acknowledgement:
            guard text == nil else {
                throw PeerWireMessageError.invalidPayload
            }
        }
    }
}

struct ResourceWireName: Equatable {
    enum Kind: String {
        case file = "f"
        case clipboardImage = "i"
    }

    // Stable compatibility identifier; do not rename with product branding.
    static let prefix = "anjing-resource-v1."
    private static let maximumWireBytes = 2_048
    private static let maximumDisplayNameBytes = 1_024

    let id: UUID
    let kind: Kind
    let displayName: String

    var encoded: String {
        let nameData = Data(displayName.utf8)
        let base64URL = nameData.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "\(Self.prefix)\(kind.rawValue).\(id.uuidString.lowercased()).\(base64URL)"
    }

    static func decode(_ resourceName: String) -> Self? {
        guard resourceName.utf8.count <= maximumWireBytes,
              resourceName.hasPrefix(prefix) else { return nil }

        let payload = resourceName.dropFirst(prefix.count)
        let parts = payload.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3,
              let kind = Kind(rawValue: String(parts[0])),
              let id = UUID(uuidString: String(parts[1])) else { return nil }

        var base64 = String(parts[2])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let padding = (4 - base64.count % 4) % 4
        base64.append(String(repeating: "=", count: padding))

        guard let nameData = Data(base64Encoded: base64),
              nameData.count <= maximumDisplayNameBytes,
              let displayName = String(data: nameData, encoding: .utf8),
              !displayName.isEmpty,
              displayName != ".",
              URL(fileURLWithPath: displayName).lastPathComponent == displayName else { return nil }
        return Self(id: id, kind: kind, displayName: displayName)
    }
}

private struct IncomingResource {
    let id: UUID
    let displayName: String
    let suggestedFileName: String
    let content: TransferItem.Content
}

final class IncomingInvitation: Identifiable {
    let id = UUID()
    let peerName: String
    fileprivate let respond: (Bool) -> Void

    fileprivate init(peer: MCPeerID, respond: @escaping (Bool) -> Void) {
        peerName = peer.displayName
        self.respond = respond
    }
}

final class PeerService: NSObject, ObservableObject {
    // Stable Bonjour compatibility identifier shared with earlier alpha builds.
    static let serviceType = "anjing-link"
    private static let invitationTimeout: TimeInterval = 30
    private static let connectionTimeout: TimeInterval = 32
    private static let disconnectTimeout: TimeInterval = 2
    private static let clipboardAcknowledgementTimeout: TimeInterval = 10
    private static let maximumClipboardImageBytes = 64 * 1_024 * 1_024
    private static let maximumTransferHistoryCount = 100
    private static let clipboardTemporaryRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("BitBunClipboard", isDirectory: true)

    @Published private(set) var nearbyPeers: [MCPeerID] = []
    @Published private(set) var connectingPeers: [MCPeerID] = []
    @Published private(set) var connectedPeers: [MCPeerID] = []
    @Published private(set) var disconnectingPeers: [MCPeerID] = []
    @Published private(set) var transfers: [TransferItem] = []
    @Published var pendingInvitation: IncomingInvitation?
    @Published var lastError: String?

    private let localPeer: MCPeerID
    private var session: MCSession
    private let advertiser: MCNearbyServiceAdvertiser
    private let browser: MCNearbyServiceBrowser
    private let clipboardTemporaryDirectory: URL
    private var observations: [UUID: NSKeyValueObservation] = [:]
    private var incomingResources: [String: IncomingResource] = [:]
    private let incomingResourcesLock = NSLock()
    private var clipboardAcknowledgementTimeouts: [UUID: DispatchWorkItem] = [:]
    private var connectionTimeoutWorkItem: DispatchWorkItem?
    private var disconnectTimeoutWorkItem: DispatchWorkItem?
    private var pendingInvitationTimeoutWorkItem: DispatchWorkItem?
    private let sessionIdentityLock = NSLock()
    private var activeSessionID: ObjectIdentifier

    override init() {
        let deviceName = Host.current().localizedName ?? "Mac"
        let peer = MCPeerID(displayName: String(deviceName.prefix(63)))
        let initialSession = Self.makeSession(peer: peer)
        let clipboardDirectory = Self.clipboardTemporaryRoot
            .appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        Self.removeStaleClipboardTemporaryDirectories()
        localPeer = peer
        session = initialSession
        activeSessionID = ObjectIdentifier(initialSession)
        advertiser = MCNearbyServiceAdvertiser(
            peer: peer,
            discoveryInfo: ["version": "2", "clipboard": "explicit-v1"],
            serviceType: Self.serviceType
        )
        browser = MCNearbyServiceBrowser(peer: peer, serviceType: Self.serviceType)
        clipboardTemporaryDirectory = clipboardDirectory
        super.init()
        session.delegate = self
        advertiser.delegate = self
        browser.delegate = self
        advertiser.startAdvertisingPeer()
        browser.startBrowsingForPeers()
    }

    deinit {
        connectionTimeoutWorkItem?.cancel()
        disconnectTimeoutWorkItem?.cancel()
        pendingInvitationTimeoutWorkItem?.cancel()
        clipboardAcknowledgementTimeouts.values.forEach { $0.cancel() }
        try? FileManager.default.removeItem(at: clipboardTemporaryDirectory)
        advertiser.stopAdvertisingPeer()
        browser.stopBrowsingForPeers()
        session.disconnect()
    }

    private static func makeSession(peer: MCPeerID) -> MCSession {
        MCSession(peer: peer, securityIdentity: nil, encryptionPreference: .required)
    }

    private static func removeStaleClipboardTemporaryDirectories() {
        let fileManager = FileManager.default
        guard let directories = try? fileManager.contentsOfDirectory(
            at: clipboardTemporaryRoot,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        for directory in directories {
            guard let values = try? directory.resourceValues(
                forKeys: [.contentModificationDateKey, .isDirectoryKey]
            ),
            values.isDirectory == true,
            let modifiedAt = values.contentModificationDate,
            modifiedAt < cutoff else { continue }
            try? fileManager.removeItem(at: directory)
        }
    }

    var primaryPeerName: String? {
        connectedPeers.first?.displayName
    }

    func toggleConnection(to peer: MCPeerID) {
        if session.connectedPeers.contains(peer) {
            disconnect(from: peer)
            return
        }

        guard session.connectedPeers.isEmpty,
              connectedPeers.isEmpty,
              connectingPeers.isEmpty,
              disconnectingPeers.isEmpty else { return }

        beginConnecting(to: peer)
        browser.invitePeer(
            peer,
            to: session,
            withContext: nil,
            timeout: Self.invitationTimeout
        )
    }

    func answer(_ invitation: IncomingInvitation, accept: Bool) {
        guard pendingInvitation?.id == invitation.id else { return }
        pendingInvitationTimeoutWorkItem?.cancel()
        pendingInvitationTimeoutWorkItem = nil
        pendingInvitation = nil
        invitation.respond(accept)
    }

    func sendFiles(_ urls: [URL]) {
        guard disconnectingPeers.isEmpty, let peer = session.connectedPeers.first else {
            lastError = "尚未连接 Mac"
            return
        }

        for url in urls where url.isFileURL {
            sendFile(url, to: peer)
        }
    }

    func sendClipboardText(_ text: String) {
        guard disconnectingPeers.isEmpty, let peer = session.connectedPeers.first else {
            lastError = "尚未连接 Mac"
            return
        }

        let id = UUID()
        let message = PeerWireMessage.clipboardText(id: id, text: text)
        let data: Data
        do {
            data = try message.encoded()
        } catch PeerWireMessageError.textTooLarge {
            lastError = "文字超过 256 KB，请作为文件发送"
            return
        } catch {
            lastError = "无法读取剪贴板文字"
            return
        }

        let sendingSession = session
        addTransfer(
            TransferItem(
                id: id,
                name: Self.clipboardTextPreview(text),
                peerName: peer.displayName,
                direction: .outgoing,
                content: .clipboardText(text)
            )
        )

        do {
            try sendingSession.send(data, toPeers: [peer], with: .reliable)
            scheduleClipboardAcknowledgementTimeout(for: id, in: sendingSession)
        } catch {
            finishClipboardTextTransfer(id: id, error: error, in: sendingSession)
        }
    }

    func sendClipboardImage(_ pngData: Data) {
        guard !pngData.isEmpty, pngData.count <= Self.maximumClipboardImageBytes else {
            lastError = "剪贴板图片过大"
            return
        }
        guard disconnectingPeers.isEmpty, let peer = session.connectedPeers.first else {
            lastError = "尚未连接 Mac"
            return
        }

        let id = UUID()
        let directory = clipboardTemporaryDirectory
        let temporaryURL = directory
            .appendingPathComponent("\(id.uuidString.lowercased()).png", isDirectory: false)

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try pngData.write(to: temporaryURL, options: .atomic)
        } catch {
            lastError = "无法准备剪贴板图片"
            return
        }

        sendFile(
            temporaryURL,
            to: peer,
            id: id,
            content: .clipboardImage,
            displayName: "剪贴板图片",
            deleteAfterCompletion: true
        )
    }

    func refreshTransferFileAvailability() {
        for index in transfers.indices {
            refreshTransferFileAvailability(at: index)
        }
    }

    func refreshTransferFileAvailability(for id: UUID) {
        guard let index = transfers.firstIndex(where: { $0.id == id }) else { return }
        refreshTransferFileAvailability(at: index)
    }

    func availableLocalURL(for id: UUID) -> URL? {
        guard let index = transfers.firstIndex(where: { $0.id == id }) else { return nil }
        refreshTransferFileAvailability(at: index)

        guard case .completed = transfers[index].state,
              transfers[index].localFileAvailability == .available else { return nil }
        return transfers[index].localURL
    }

    func removeTransfer(id: UUID) {
        guard let transfer = transfers.first(where: { $0.id == id }) else { return }
        if case .transferring = transfer.state { return }
        transfers.removeAll { $0.id == id }
    }

    private func beginConnecting(to peer: MCPeerID) {
        connectingPeers = [peer]
        connectedPeers.removeAll()
        disconnectingPeers.removeAll()
        connectionTimeoutWorkItem?.cancel()

        let attemptedSession = session
        let timeout = DispatchWorkItem { [weak self] in
            guard let self,
                  session === attemptedSession,
                  connectingPeers.contains(peer),
                  connectedPeers.isEmpty else { return }

            replaceSession()
            lastError = "无法连接到 \(peer.displayName)"
        }
        connectionTimeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.connectionTimeout,
            execute: timeout
        )
    }

    private func disconnect(from peer: MCPeerID) {
        guard session.connectedPeers.contains(peer),
              disconnectingPeers.isEmpty else { return }

        connectionTimeoutWorkItem?.cancel()
        connectionTimeoutWorkItem = nil
        connectingPeers.removeAll()
        connectedPeers.removeAll()
        disconnectingPeers = [peer]
        failActiveTransfers(reason: "连接已断开")

        let endingSession = session
        endingSession.disconnect()

        disconnectTimeoutWorkItem?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self,
                  session === endingSession,
                  disconnectingPeers.contains(peer) else { return }
            replaceSession()
        }
        disconnectTimeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.disconnectTimeout,
            execute: timeout
        )
    }

    private func replaceSession() {
        connectionTimeoutWorkItem?.cancel()
        connectionTimeoutWorkItem = nil
        disconnectTimeoutWorkItem?.cancel()
        disconnectTimeoutWorkItem = nil
        pendingInvitationTimeoutWorkItem?.cancel()
        pendingInvitationTimeoutWorkItem = nil
        clipboardAcknowledgementTimeouts.values.forEach { $0.cancel() }
        clipboardAcknowledgementTimeouts.removeAll()
        clearIncomingResources()

        if let invitation = pendingInvitation {
            invitation.respond(false)
            pendingInvitation = nil
        }

        let replacement = Self.makeSession(peer: localPeer)
        replacement.delegate = self
        let previousSession = session
        sessionIdentityLock.lock()
        activeSessionID = ObjectIdentifier(replacement)
        sessionIdentityLock.unlock()
        session = replacement
        previousSession.delegate = nil
        previousSession.disconnect()
        connectingPeers.removeAll()
        connectedPeers.removeAll()
        disconnectingPeers.removeAll()
    }

    private func isActiveSession(_ candidate: MCSession) -> Bool {
        sessionIdentityLock.lock()
        defer { sessionIdentityLock.unlock() }
        return activeSessionID == ObjectIdentifier(candidate)
    }

    private func failActiveTransfers(reason: String) {
        for index in transfers.indices {
            if case .transferring = transfers[index].state {
                transfers[index].state = .failed(reason)
            }
        }
        observations.removeAll()
        clearIncomingResources()
        clipboardAcknowledgementTimeouts.values.forEach { $0.cancel() }
        clipboardAcknowledgementTimeouts.removeAll()
    }

    private func sendFile(
        _ url: URL,
        to peer: MCPeerID,
        id: UUID = UUID(),
        content: TransferItem.Content = .file,
        displayName: String? = nil,
        deleteAfterCompletion: Bool = false
    ) {
        let sendingSession = session
        let accessStarted = url.startAccessingSecurityScopedResource()
        let visibleName = displayName ?? url.lastPathComponent
        let resourceKind: ResourceWireName.Kind = content == .clipboardImage
            ? .clipboardImage
            : .file
        let wireName = ResourceWireName(
            id: id,
            kind: resourceKind,
            displayName: visibleName
        ).encoded
        addTransfer(
            TransferItem(
                id: id,
                name: visibleName,
                peerName: peer.displayName,
                direction: .outgoing,
                content: content,
                localURL: deleteAfterCompletion ? nil : url
            )
        )

        let progress = sendingSession.sendResource(
            at: url,
            withName: wireName,
            toPeer: peer
        ) { [weak self] error in
            if accessStarted { url.stopAccessingSecurityScopedResource() }
            if deleteAfterCompletion {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            }
            self?.finishTransfer(id: id, error: error, in: sendingSession)
        }

        guard let progress else {
            if accessStarted { url.stopAccessingSecurityScopedResource() }
            if deleteAfterCompletion {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            }
            finishTransfer(id: id, error: CocoaError(.fileWriteUnknown), in: sendingSession)
            return
        }
        observe(progress, for: id, in: sendingSession)
    }

    private func incomingKey(name: String, peer: MCPeerID) -> String {
        "\(peer.displayName)|\(name)"
    }

    private static func incomingResource(for resourceName: String) -> IncomingResource {
        if let wireName = ResourceWireName.decode(resourceName) {
            switch wireName.kind {
            case .file:
                return IncomingResource(
                    id: wireName.id,
                    displayName: wireName.displayName,
                    suggestedFileName: wireName.displayName,
                    content: .file
                )
            case .clipboardImage:
                return IncomingResource(
                    id: wireName.id,
                    displayName: "剪贴板图片",
                    suggestedFileName: "BitBun Image \(wireName.id.uuidString.prefix(8)).png",
                    content: .clipboardImage
                )
            }
        }

        let sanitized = URL(fileURLWithPath: resourceName).lastPathComponent
        let displayName = sanitized.isEmpty || sanitized == "." ? "Received File" : sanitized
        return IncomingResource(
            id: UUID(),
            displayName: displayName,
            suggestedFileName: displayName,
            content: .file
        )
    }

    private func storeIncomingResource(_ resource: IncomingResource, for key: String) {
        incomingResourcesLock.lock()
        incomingResources[key] = resource
        incomingResourcesLock.unlock()
    }

    private func takeIncomingResource(for key: String) -> IncomingResource? {
        incomingResourcesLock.lock()
        defer { incomingResourcesLock.unlock() }
        return incomingResources.removeValue(forKey: key)
    }

    private func clearIncomingResources() {
        incomingResourcesLock.lock()
        incomingResources.removeAll()
        incomingResourcesLock.unlock()
    }

    private func addTransfer(_ transfer: TransferItem) {
        if Thread.isMainThread {
            insertTransfer(transfer)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.insertTransfer(transfer)
            }
        }
    }

    private func insertTransfer(_ transfer: TransferItem) {
        transfers.insert(transfer, at: 0)
        while transfers.count > Self.maximumTransferHistoryCount {
            guard let index = transfers.lastIndex(where: { item in
                if case .transferring = item.state { return false }
                return true
            }) else { return }
            transfers.remove(at: index)
        }
    }

    private func observe(_ progress: Progress, for id: UUID, in observedSession: MCSession) {
        observations[id] = progress.observe(\.fractionCompleted, options: [.initial, .new]) { [weak self] progress, _ in
            DispatchQueue.main.async {
                guard let self,
                      self.session === observedSession,
                      self.observations[id] != nil else { return }
                self.updateTransfer(id: id) { item in
                    guard case .transferring = item.state else { return }
                    item.fractionCompleted = progress.fractionCompleted
                }
            }
        }
    }

    private func finishTransfer(
        id: UUID,
        error: Error?,
        localURL: URL? = nil,
        in completedSession: MCSession
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self, session === completedSession else { return }
            observations[id] = nil
            guard let index = transfers.firstIndex(where: { $0.id == id }),
                  case .transferring = transfers[index].state else { return }

            transfers[index].fractionCompleted = error == nil ? 1 : transfers[index].fractionCompleted
            transfers[index].state = error.map { .failed($0.localizedDescription) } ?? .completed
            if let localURL { transfers[index].localURL = localURL }
            transfers[index].refreshLocalFileAvailability()
            if let error { lastError = error.localizedDescription }
        }
    }

    private func scheduleClipboardAcknowledgementTimeout(for id: UUID, in sendingSession: MCSession) {
        clipboardAcknowledgementTimeouts[id]?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self,
                  session === sendingSession,
                  clipboardAcknowledgementTimeouts[id] != nil else { return }
            finishClipboardTextTransfer(
                id: id,
                failureReason: "对方未确认剪贴板文字",
                in: sendingSession
            )
        }
        clipboardAcknowledgementTimeouts[id] = timeout
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.clipboardAcknowledgementTimeout,
            execute: timeout
        )
    }

    private func finishClipboardTextTransfer(
        id: UUID,
        error: Error? = nil,
        failureReason: String? = nil,
        in completedSession: MCSession
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self, session === completedSession else { return }
            clipboardAcknowledgementTimeouts.removeValue(forKey: id)?.cancel()
            guard let index = transfers.firstIndex(where: { $0.id == id }),
                  transfers[index].direction == .outgoing,
                  case .clipboardText = transfers[index].content,
                  case .transferring = transfers[index].state else { return }

            let reason = failureReason ?? error?.localizedDescription
            transfers[index].fractionCompleted = reason == nil ? 1 : transfers[index].fractionCompleted
            transfers[index].state = reason.map(TransferItem.State.failed) ?? .completed
            if let reason { lastError = reason }
        }
    }

    private static func clipboardTextPreview(_ text: String) -> String {
        let collapsed = text.split(whereSeparator: \Character.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty else { return "文字" }
        return String(collapsed.prefix(72))
    }

    private func refreshTransferFileAvailability(at index: Int) {
        let previous = transfers[index].localFileAvailability
        var refreshed = transfers[index]
        refreshed.refreshLocalFileAvailability()
        guard refreshed.localFileAvailability != previous else { return }
        transfers[index].localFileAvailability = refreshed.localFileAvailability
    }

    private func updateTransfer(id: UUID, mutate: (inout TransferItem) -> Void) {
        guard let index = transfers.firstIndex(where: { $0.id == id }) else { return }
        mutate(&transfers[index])
    }
}

extension PeerService: MCNearbyServiceBrowserDelegate {
    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !nearbyPeers.contains(peerID) else { return }
            nearbyPeers.append(peerID)
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        DispatchQueue.main.async { [weak self] in
            self?.nearbyPeers.removeAll { $0 == peerID }
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        DispatchQueue.main.async { [weak self] in self?.lastError = error.localizedDescription }
    }
}

extension PeerService: MCNearbyServiceAdvertiserDelegate {
    func advertiser(
        _ advertiser: MCNearbyServiceAdvertiser,
        didReceiveInvitationFromPeer peerID: MCPeerID,
        withContext context: Data?,
        invitationHandler: @escaping (Bool, MCSession?) -> Void
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                invitationHandler(false, nil)
                return
            }

            if connectingPeers.contains(peerID),
               connectedPeers.isEmpty,
               disconnectingPeers.isEmpty {
                invitationHandler(true, session)
                return
            }

            guard connectingPeers.isEmpty,
                  connectedPeers.isEmpty,
                  disconnectingPeers.isEmpty,
                  pendingInvitation == nil else {
                invitationHandler(false, nil)
                return
            }

            let invitation = IncomingInvitation(peer: peerID) { [weak self] accepted in
                guard let self,
                      accepted,
                      connectingPeers.isEmpty,
                      connectedPeers.isEmpty,
                      disconnectingPeers.isEmpty else {
                    invitationHandler(false, nil)
                    return
                }

                beginConnecting(to: peerID)
                invitationHandler(true, session)
            }
            pendingInvitation = invitation

            pendingInvitationTimeoutWorkItem?.cancel()
            let timeout = DispatchWorkItem { [weak self, weak invitation] in
                guard let self,
                      let invitation,
                      pendingInvitation?.id == invitation.id else { return }
                pendingInvitation = nil
                pendingInvitationTimeoutWorkItem = nil
                invitation.respond(false)
            }
            pendingInvitationTimeoutWorkItem = timeout
            DispatchQueue.main.asyncAfter(
                deadline: .now() + Self.invitationTimeout,
                execute: timeout
            )
        }
    }

    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        DispatchQueue.main.async { [weak self] in self?.lastError = error.localizedDescription }
    }
}

extension PeerService: MCSessionDelegate {
    func session(_ callbackSession: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        DispatchQueue.main.async { [weak self] in
            guard let self, session === callbackSession else { return }

            switch state {
            case .connecting:
                if let expectedPeer = connectingPeers.first, expectedPeer != peerID {
                    replaceSession()
                    lastError = "当前只能连接一台 Mac"
                } else if connectingPeers.isEmpty {
                    beginConnecting(to: peerID)
                }

            case .connected:
                guard disconnectingPeers.isEmpty else {
                    callbackSession.disconnect()
                    return
                }
                connectionTimeoutWorkItem?.cancel()
                connectionTimeoutWorkItem = nil
                connectingPeers.removeAll()
                connectedPeers = [peerID]

            case .notConnected:
                let wasConnecting = connectingPeers.contains(peerID)
                let wasConnected = connectedPeers.contains(peerID)
                let wasDisconnecting = disconnectingPeers.contains(peerID)
                guard wasConnecting || wasConnected || wasDisconnecting else { return }

                if wasConnected || wasDisconnecting {
                    failActiveTransfers(reason: "连接已断开")
                }
                replaceSession()
                if wasConnecting && !wasDisconnecting {
                    lastError = "无法连接到 \(peerID.displayName)"
                }

            @unknown default:
                break
            }
        }
    }

    func session(_ callbackSession: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard isActiveSession(callbackSession),
              let message = try? PeerWireMessage.decode(data) else { return }

        switch message.kind {
        case .clipboardText:
            guard let text = message.text else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, session === callbackSession else { return }

                if !transfers.contains(where: { $0.id == message.id }) {
                    insertTransfer(
                        TransferItem(
                            id: message.id,
                            name: Self.clipboardTextPreview(text),
                            peerName: peerID.displayName,
                            direction: .incoming,
                            content: .clipboardText(text),
                            fractionCompleted: 1,
                            state: .completed
                        )
                    )
                }

                guard let acknowledgement = try? PeerWireMessage
                    .acknowledgement(for: message.id)
                    .encoded() else { return }
                try? callbackSession.send(acknowledgement, toPeers: [peerID], with: .reliable)
            }

        case .acknowledgement:
            finishClipboardTextTransfer(id: message.id, in: callbackSession)
        }
    }

    func session(
        _ session: MCSession,
        didReceive stream: InputStream,
        withName streamName: String,
        fromPeer peerID: MCPeerID
    ) {}

    func session(
        _ callbackSession: MCSession,
        didStartReceivingResourceWithName resourceName: String,
        fromPeer peerID: MCPeerID,
        with progress: Progress
    ) {
        guard isActiveSession(callbackSession) else { return }
        let incoming = Self.incomingResource(for: resourceName)
        let key = incomingKey(name: resourceName, peer: peerID)
        storeIncomingResource(incoming, for: key)

        DispatchQueue.main.async { [weak self] in
            guard let self, session === callbackSession else { return }
            insertTransfer(
                TransferItem(
                    id: incoming.id,
                    name: incoming.displayName,
                    peerName: peerID.displayName,
                    direction: .incoming,
                    content: incoming.content
                )
            )
            observe(progress, for: incoming.id, in: callbackSession)
        }
    }

    func session(
        _ callbackSession: MCSession,
        didFinishReceivingResourceWithName resourceName: String,
        fromPeer peerID: MCPeerID,
        at localURL: URL?,
        withError error: Error?
    ) {
        guard isActiveSession(callbackSession) else { return }

        let key = incomingKey(name: resourceName, peer: peerID)
        guard let incoming = takeIncomingResource(for: key) else { return }

        let result: Result<URL, Error>
        if let error {
            result = .failure(error)
        } else if let localURL {
            result = Result {
                try ReceiveDestination.store(
                    temporaryURL: localURL,
                    suggestedName: incoming.suggestedFileName
                )
            }
        } else {
            result = .failure(CocoaError(.fileNoSuchFile))
        }

        DispatchQueue.main.async { [weak self] in
            guard let self, session === callbackSession else { return }

            switch result {
            case let .success(storedURL):
                finishTransfer(id: incoming.id, error: nil, localURL: storedURL, in: callbackSession)
            case let .failure(error):
                finishTransfer(id: incoming.id, error: error, in: callbackSession)
            }
        }
    }

    func session(
        _ session: MCSession,
        didReceiveCertificate certificate: [Any]?,
        fromPeer peerID: MCPeerID,
        certificateHandler: @escaping (Bool) -> Void
    ) {
        certificateHandler(true)
    }
}
