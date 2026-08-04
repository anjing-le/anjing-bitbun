import AppKit
import ImageIO
import MultipeerConnectivity
import SwiftUI
import UniformTypeIdentifiers

enum BitBunPalette {
    static let background = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(calibratedRed: 0.075, green: 0.072, blue: 0.085, alpha: 1)
            : NSColor(calibratedRed: 0.965, green: 0.955, blue: 0.925, alpha: 1)
    })
}

struct ContentView: View {
    @EnvironmentObject private var peers: PeerService
    @Environment(\.scenePhase) private var scenePhase
    @State private var showImporter = false
    @State private var showHistory = false
    @State private var isDropTargeted = false
    @State private var isHeaderHovered = false
    @State private var isStatusHovered = false
    @State private var isPeerTriggerHovered = false
    @State private var isPeerPanelHovered = false
    @State private var isPeerPickerPinned = false
    @State private var showPeerPicker = false
    @State private var isHistoryTriggerHovered = false
    @State private var isHistoryPanelHovered = false
    @State private var isHistoryPinned = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            BitBunPalette.background.ignoresSafeArea()

            VStack(spacing: 18) {
                header
                    .zIndex(2)
                ZStack {
                    VStack(spacing: 18) {
                        DropSurface(isTargeted: isDropTargeted, connected: peers.primaryPeerName != nil) {
                            closePanels()
                            showImporter = true
                        }
                        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isDropTargeted, perform: handleDrop)

                        compactStatus
                    }

                    if showPeerPicker || showHistory {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { closePanels() }
                            .zIndex(1)
                    }
                }
            }
            .padding(22)

            if showPeerPicker {
                peerPanel
                    .padding(.top, 64)
                    .padding(.trailing, 64)
                    .transition(
                        .opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing))
                    )
                    .zIndex(4)
            }

            if showHistory {
                TransferDrawer(
                    transfers: peers.transfers,
                    onOpen: openTransfer,
                    onCopy: copyTransfer,
                    onRemove: { peers.removeTransfer(id: $0) },
                    onRefresh: { peers.refreshTransferFileAvailability(for: $0) }
                )
                    .onHover(perform: handleHistoryPanelHover)
                    .padding(.top, 64)
                    .padding(.trailing, 22)
                    .transition(
                        .opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing))
                    )
                    .zIndex(5)
            }
        }
        .onExitCommand { closePanels() }
        .onPasteCommand(of: [.fileURL, .png, .tiff, .image, .plainText]) { providers in
            handlePaste(providers)
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            if case let .success(urls) = result { peers.sendFiles(urls) }
        }
        .alert(item: $peers.pendingInvitation) { invitation in
            Alert(
                title: Text(invitation.peerName),
                message: Text("允许连接？"),
                primaryButton: .default(Text("允许")) { peers.answer(invitation, accept: true) },
                secondaryButton: .cancel(Text("拒绝")) { peers.answer(invitation, accept: false) }
            )
        }
        .alert("BitBun", isPresented: errorBinding) {
            Button("好") { peers.lastError = nil }
        } message: {
            Text(peers.lastError ?? "")
        }
        .onChange(of: showHistory) { _, isShown in
            if isShown { peers.refreshTransferFileAvailability() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { peers.refreshTransferFileAvailability() }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            HStack(spacing: 2) {
                windowButton(symbol: "xmark", help: "关闭") {
                    NSApp.keyWindow?.close()
                }
                windowButton(symbol: "minus", help: "最小化") {
                    NSApp.keyWindow?.miniaturize(nil)
                }
            }
            .opacity(isHeaderHovered ? 1 : 0.01)

            Spacer()

            peerMenu

            historyMenu
        }
        .frame(height: 32)
        .contentShape(Rectangle())
        .onHover { isHeaderHovered = $0 }
    }

    private func windowButton(symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .medium))
                .frame(width: 26, height: 26)
                .background(.primary.opacity(isHeaderHovered ? 0.07 : 0))
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var peerMenu: some View {
        Button {
            isHistoryPinned = false
            showHistory = false
            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                isPeerPickerPinned.toggle()
                showPeerPicker = isPeerPickerPinned
            }
        } label: {
            HStack(spacing: 8) {
                Image(
                    systemName: peers.primaryPeerName == nil && peers.disconnectingPeers.isEmpty
                        ? "dot.radiowaves.left.and.right"
                        : "laptopcomputer"
                )
                    .symbolEffect(
                        .pulse,
                        isActive: peers.primaryPeerName == nil && peers.disconnectingPeers.isEmpty
                    )
                    .foregroundStyle(
                        peers.primaryPeerName == nil
                            && (!peers.connectingPeers.isEmpty || !peers.disconnectingPeers.isEmpty)
                            ? Color.orange
                            : Color.primary
                    )
                if let name = peers.primaryPeerName {
                    Text(name)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Circle()
                        .fill(Color.green)
                        .frame(width: 6, height: 6)
                } else if let peer = peers.connectingPeers.first {
                    Text(peer.displayName)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.orange)
                        .frame(width: 10, height: 10)
                } else if let peer = peers.disconnectingPeers.first {
                    Text(peer.displayName)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.orange)
                        .frame(width: 10, height: 10)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(showPeerPicker ? 180 : 0))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(.primary.opacity(showPeerPicker ? 0.09 : 0.055))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover(perform: handlePeerTriggerHover)
        .zIndex(3)
        .help(peerMenuHelp)
    }

    private var historyMenu: some View {
        Button {
            isPeerPickerPinned = false
            showPeerPicker = false
            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                isHistoryPinned.toggle()
                showHistory = isHistoryPinned
            }
        } label: {
            Image(systemName: "tray.full")
                .frame(width: 30, height: 30)
                .background(.primary.opacity(showHistory ? 0.09 : 0.045))
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover(perform: handleHistoryTriggerHover)
        .zIndex(4)
        .help("传输记录")
    }

    private var peerOptions: [MCPeerID] {
        var options: [MCPeerID] = []
        let activePeers = peers.connectedPeers
            + peers.connectingPeers
            + peers.disconnectingPeers
        let allPeers = activePeers.isEmpty ? peers.nearbyPeers : activePeers
        for peer in allPeers where !options.contains(peer) {
            options.append(peer)
        }
        return options
    }

    private var peerPanel: some View {
        VStack(spacing: 3) {
            if peerOptions.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .symbolEffect(.pulse)
                    Text("正在发现")
                    Spacer()
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .frame(height: 44)
            } else {
                ForEach(peerOptions, id: \.self) { peer in
                    let state = peerRowState(for: peer)
                    PeerPickerRow(
                        name: peer.displayName,
                        state: state
                    ) {
                        guard state != .connecting, state != .disconnecting else { return }
                        peers.toggleConnection(to: peer)
                        isPeerPickerPinned = false
                        withAnimation(.easeOut(duration: 0.16)) {
                            showPeerPicker = false
                        }
                    }
                }
            }
        }
        .padding(6)
        .frame(width: 300)
        .onHover(perform: handlePeerPanelHover)
        .background {
            FloatingPanelSurface()
        }
    }

    private var peerMenuHelp: String {
        if let name = peers.primaryPeerName { return "已连接到 \(name)" }
        if let peer = peers.connectingPeers.first { return "正在连接 \(peer.displayName)" }
        if let peer = peers.disconnectingPeers.first { return "正在断开 \(peer.displayName)" }
        return "选择附近的 Mac"
    }

    private func peerRowState(for peer: MCPeerID) -> PeerRowState {
        if peers.disconnectingPeers.contains(peer) { return .disconnecting }
        if peers.connectedPeers.contains(peer) { return .connected }
        if peers.connectingPeers.contains(peer) { return .connecting }
        return .available
    }

    @ViewBuilder
    private var compactStatus: some View {
        if let transfer = peers.transfers.first {
            Button {
                closePanels()
                if case .clipboardText = transfer.content {
                    _ = copyTransfer(id: transfer.id)
                } else if let localURL = peers.availableLocalURL(for: transfer.id) {
                    revealInFinder(localURL)
                } else {
                    isHistoryPinned = true
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        showHistory = true
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: transfer.direction == .outgoing ? "arrow.up.right" : "arrow.down.left")
                    Text(transfer.name).lineLimit(1)
                    Spacer()
                    stateSymbol(for: transfer, finderHint: isStatusHovered)
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 14)
                .frame(height: 42)
                .background(.primary.opacity(0.045))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { isStatusHovered = $0 }
            .help(compactStatusHelp(for: transfer))
        } else {
            Color.clear.frame(height: 42)
        }
    }

    @ViewBuilder
    private func stateSymbol(for transfer: TransferItem, finderHint: Bool) -> some View {
        switch transfer.state {
        case .transferring:
            ProgressView(value: transfer.fractionCompleted).frame(width: 72)
        case .completed:
            if case .clipboardText = transfer.content {
                Image(systemName: finderHint ? "doc.on.doc" : "checkmark")
                    .foregroundStyle(finderHint ? Color.primary : Color.green)
            } else if transfer.localFileAvailability == .missing {
                Image(systemName: "minus.circle")
                    .foregroundStyle(.secondary)
            } else {
                let canReveal = transfer.localFileAvailability == .available
                Image(systemName: finderHint && canReveal ? "folder" : "checkmark")
                    .foregroundStyle(finderHint && canReveal ? Color.primary : Color.green)
            }
        case .failed:
            Image(systemName: "exclamationmark").foregroundStyle(.red)
        }
    }

    private func compactStatusHelp(for transfer: TransferItem) -> String {
        guard case .completed = transfer.state else { return "传输记录" }
        if case .clipboardText = transfer.content { return "复制文字" }
        switch transfer.localFileAvailability {
        case .available: return "在 Finder 中显示"
        case .missing: return "本机文件已移动或删除"
        case .unknown: return "传输记录"
        }
    }

    private func openTransfer(id: UUID) {
        guard let localURL = peers.availableLocalURL(for: id) else { return }
        revealInFinder(localURL)
    }

    @discardableResult
    private func copyTransfer(id: UUID) -> Bool {
        guard let transfer = peers.transfers.first(where: { $0.id == id }),
              case .completed = transfer.state else { return false }

        switch transfer.content {
        case let .clipboardText(text):
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            return pasteboard.setString(text, forType: .string)

        case .clipboardImage:
            guard let localURL = peers.availableLocalURL(for: id) else { return false }
            let accessStarted = localURL.startAccessingSecurityScopedResource()
            defer {
                if accessStarted { localURL.stopAccessingSecurityScopedResource() }
            }
            guard let image = NSImage(contentsOf: localURL) else { return false }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            return pasteboard.writeObjects([image])

        case .file:
            return false
        }
    }

    private func revealInFinder(_ url: URL) {
        let accessStarted = url.startAccessingSecurityScopedResource()
        defer {
            if accessStarted { url.stopAccessingSecurityScopedResource() }
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func closePanels() {
        guard showPeerPicker || showHistory else { return }
        isPeerPickerPinned = false
        isHistoryPinned = false
        withAnimation(.easeOut(duration: 0.16)) {
            showPeerPicker = false
            showHistory = false
        }
    }

    private func handlePeerTriggerHover(_ isHovered: Bool) {
        isPeerTriggerHovered = isHovered

        if isHovered {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                guard isPeerTriggerHovered, !showPeerPicker else { return }
                isHistoryPinned = false
                showHistory = false
                withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                    showPeerPicker = true
                }
            }
        } else {
            schedulePeerPickerClose(after: 0.22)
        }
    }

    private func handleHistoryTriggerHover(_ isHovered: Bool) {
        isHistoryTriggerHovered = isHovered

        if isHovered {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                guard isHistoryTriggerHovered, !showHistory else { return }
                isPeerPickerPinned = false
                showPeerPicker = false
                withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                    showHistory = true
                }
            }
        } else {
            scheduleHistoryClose(after: 0.22)
        }
    }

    private func handleHistoryPanelHover(_ isHovered: Bool) {
        isHistoryPanelHovered = isHovered
        if !isHovered {
            scheduleHistoryClose(after: 0.16)
        }
    }

    private func scheduleHistoryClose(after delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard !isHistoryPinned,
                  !isHistoryTriggerHovered,
                  !isHistoryPanelHovered,
                  showHistory else { return }

            withAnimation(.easeOut(duration: 0.16)) {
                showHistory = false
            }
        }
    }

    private func handlePeerPanelHover(_ isHovered: Bool) {
        isPeerPanelHovered = isHovered
        if !isHovered {
            schedulePeerPickerClose(after: 0.16)
        }
    }

    private func schedulePeerPickerClose(after delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard !isPeerPickerPinned,
                  !isPeerTriggerHovered,
                  !isPeerPanelHovered,
                  showPeerPicker else { return }

            withAnimation(.easeOut(duration: 0.16)) {
                showPeerPicker = false
            }
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { peers.lastError != nil },
            set: { if !$0 { peers.lastError = nil } }
        )
    }

    private func handlePaste(_ providers: [NSItemProvider]) {
        guard peers.primaryPeerName != nil else {
            peers.lastError = "尚未连接 Mac"
            return
        }

        let fileProviders = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }
        if !fileProviders.isEmpty {
            sendFileProviders(fileProviders)
            return
        }

        if let imageProvider = providers.first(where: { preferredImageType(for: $0) != nil }),
           let typeIdentifier = preferredImageType(for: imageProvider) {
            imageProvider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, _ in
                guard let data,
                      let pngData = ClipboardImageEncoder.pngData(
                        from: data,
                        typeIdentifier: typeIdentifier
                      ) else {
                    DispatchQueue.main.async { peers.lastError = "无法读取剪贴板图片" }
                    return
                }
                DispatchQueue.main.async { peers.sendClipboardImage(pngData) }
            }
            return
        }

        guard let textProvider = providers.first(where: {
            $0.canLoadObject(ofClass: NSString.self)
                || $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
        }) else {
            peers.lastError = "剪贴板中没有可发送的内容"
            return
        }

        textProvider.loadObject(ofClass: NSString.self) { object, _ in
            let text = (object as? NSString).map(String.init)
            DispatchQueue.main.async {
                guard let text, !text.isEmpty else {
                    peers.lastError = "剪贴板中没有可发送的文字"
                    return
                }
                peers.sendClipboardText(text)
            }
        }
    }

    private func preferredImageType(for provider: NSItemProvider) -> String? {
        let registered = provider.registeredTypeIdentifiers
        if registered.contains(UTType.png.identifier) { return UTType.png.identifier }
        if registered.contains(UTType.tiff.identifier) { return UTType.tiff.identifier }
        return registered.first { identifier in
            UTType(identifier)?.conforms(to: .image) == true
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        sendFileProviders(providers)
        return true
    }

    private func sendFileProviders(_ providers: [NSItemProvider]) {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []

        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                defer { group.leave() }
                guard let data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                lock.lock()
                urls.append(url)
                lock.unlock()
            }
        }

        group.notify(queue: .main) {
            if urls.isEmpty {
                peers.lastError = "无法读取文件"
            } else {
                peers.sendFiles(urls)
            }
        }
    }
}

enum ClipboardImageEncoder {
    private static let maximumPixelCount = 50_000_000

    static func pngData(from data: Data, typeIdentifier: String) -> Data? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(
                data as CFData,
                [kCGImageSourceShouldCache: false] as CFDictionary
              ),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0,
              height > 0,
              width <= maximumPixelCount / height else { return nil }

        let actualType = CGImageSourceGetType(source).flatMap { UTType($0 as String) }
        if UTType(typeIdentifier)?.conforms(to: .png) == true,
           actualType?.conforms(to: .png) == true {
            return data
        }

        guard let image = CGImageSourceCreateImageAtIndex(
            source,
            0,
            [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        ) else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: image)
        return bitmap.representation(using: .png, properties: [:])
    }
}

private enum PeerRowState {
    case available
    case connecting
    case connected
    case disconnecting
}

private struct PeerPickerRow: View {
    let name: String
    let state: PeerRowState
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "laptopcomputer")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 30, height: 30)
                    .background(.primary.opacity(isHovered ? 0.08 : 0.045))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                Text(name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)

                Spacer()

                trailingStatus
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .frame(minHeight: 44)
            .background(.primary.opacity(isHovered ? 0.055 : (state == .connected ? 0.025 : 0)))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered in
            withAnimation(.easeOut(duration: 0.12)) { isHovered = hovered }
        }
        .help(helpText)
    }

    private var helpText: String {
        switch state {
        case .available: "连接 \(name)"
        case .connecting: "正在连接 \(name)"
        case .connected: "断开 \(name)"
        case .disconnecting: "正在断开 \(name)"
        }
    }

    @ViewBuilder
    private var trailingStatus: some View {
        Group {
            switch state {
            case .connecting, .disconnecting:
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.orange)
                    Text(state == .connecting ? "连接中" : "断开中")
                }
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.orange)

            case .available, .connected:
                if isHovered {
                    Text(state == .connected ? "断开" : "连接")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(state == .connected ? Color.red : Color.primary)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(
                            (state == .connected ? Color.red : Color.primary)
                                .opacity(state == .connected ? 0.1 : 0.07)
                        )
                        .clipShape(Capsule())
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                } else {
                    Circle()
                        .fill(state == .connected ? Color.green : Color.secondary.opacity(0.28))
                        .frame(width: 7, height: 7)
                        .transition(.opacity)
                }
            }
        }
        .frame(minWidth: 46, alignment: .trailing)
    }
}
