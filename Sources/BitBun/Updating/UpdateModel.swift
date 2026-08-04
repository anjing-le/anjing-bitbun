import AppKit
import Combine
import Foundation

enum UpdateState: Equatable {
    case idle
    case checking
    case ready
    case upToDate
    case downloading(AppRelease)
    case verified(AppRelease, URL)
    case validating(AppRelease, URL)
    case failed(String, UpdateRecovery)
}

enum UpdateRecovery: Equatable {
    case check
    case download(AppRelease)
    case open(AppRelease, URL)
}

@MainActor
protocol UpdateOpening {
    func open(_ url: URL) -> Bool
}

struct WorkspaceUpdateOpener: UpdateOpening {
    func open(_ url: URL) -> Bool {
        NSWorkspace.shared.open(url)
    }
}

@MainActor
final class UpdateModel: ObservableObject {
    @Published var isPresented = false
    @Published private(set) var state: UpdateState = .idle
    @Published private(set) var releases: [AppRelease] = []
    @Published private(set) var selectedReleaseID: AppRelease.ID?
    @Published private(set) var downloadProgress = 0.0

    let currentVersion: SemanticVersion

    private let service: any UpdateServing
    private let opener: any UpdateOpening
    private var operation: Task<Void, Never>?
    private var operationID = UUID()

    init(
        service: any UpdateServing = GitHubReleaseClient(),
        opener: (any UpdateOpening)? = nil,
        currentVersion: SemanticVersion = Bundle.main.semanticVersion
    ) {
        self.service = service
        self.opener = opener ?? WorkspaceUpdateOpener()
        self.currentVersion = currentVersion
    }

    var selectedRelease: AppRelease? {
        releases.first { $0.id == selectedReleaseID }
    }

    var isBusy: Bool {
        switch state {
        case .downloading, .validating: return true
        default: return false
        }
    }

    func present() {
        isPresented = true
        check()
    }

    func dismiss() {
        isPresented = false
        cancelOperation()
    }

    func check() {
        beginOperation()
        releases = []
        selectedReleaseID = nil
        state = .checking
        let id = operationID

        operation = Task { [weak self] in
            guard let self else { return }
            do {
                let releases = try await service.availableReleases(
                    currentVersion: currentVersion
                )
                guard !Task.isCancelled, operationID == id else { return }
                self.releases = releases
                selectedReleaseID = releases.first?.id
                state = releases.isEmpty ? .upToDate : .ready
                operation = nil
            } catch {
                guard !Task.isCancelled, operationID == id else { return }
                state = .failed(Self.message(for: error, fallback: "检查更新失败"), .check)
                operation = nil
            }
        }
    }

    func select(_ release: AppRelease) {
        guard state == .ready, releases.contains(release) else { return }
        selectedReleaseID = release.id
    }

    func downloadSelected() {
        guard state == .ready, let release = selectedRelease else { return }
        download(release)
    }

    func retry() {
        guard case let .failed(_, recovery) = state else { return }
        switch recovery {
        case .check:
            check()
        case let .download(release):
            download(release)
        case let .open(release, url):
            state = .verified(release, url)
            openVerifiedDownload()
        }
    }

    var retryTitle: String {
        guard case let .failed(_, recovery) = state else { return "重试" }
        switch recovery {
        case .check: return "重新检查"
        case .download: return "重新下载"
        case .open: return "再次打开"
        }
    }

    private func download(_ release: AppRelease) {
        guard releases.contains(release) else { return }
        beginOperation()
        downloadProgress = 0
        state = .downloading(release)
        let id = operationID

        operation = Task { [weak self] in
            guard let self else { return }
            do {
                let url = try await service.download(release) { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, self.operationID == id else { return }
                        self.downloadProgress = fraction
                    }
                }
                guard !Task.isCancelled, operationID == id else {
                    await service.discardDownload(at: url)
                    return
                }
                downloadProgress = 1
                state = .verified(release, url)
                operation = nil
            } catch {
                guard !Task.isCancelled, operationID == id else { return }
                state = .failed(
                    Self.message(for: error, fallback: "下载失败"),
                    .download(release)
                )
                operation = nil
            }
        }
    }

    func cancelDownload() {
        guard case .downloading = state else { return }
        cancelOperation()
        state = releases.isEmpty ? .idle : .ready
    }

    func openVerifiedDownload() {
        guard case let .verified(release, url) = state else { return }
        beginOperation()
        state = .validating(release, url)
        let id = operationID

        operation = Task { [weak self] in
            guard let self else { return }
            do {
                try await service.validateDownload(release, at: url)
                guard !Task.isCancelled, operationID == id else { return }
                guard opener.open(url) else {
                    state = .failed("无法打开更新文件", .open(release, url))
                    operation = nil
                    return
                }
                operation = nil
                isPresented = false
            } catch {
                guard !Task.isCancelled, operationID == id else { return }
                state = .failed(
                    Self.message(for: error, fallback: "更新文件已失效"),
                    .download(release)
                )
                operation = nil
            }
        }
    }

    private func beginOperation() {
        operation?.cancel()
        operationID = UUID()
    }

    private func cancelOperation() {
        operation?.cancel()
        operation = nil
        operationID = UUID()
        if state == .checking { state = .idle }
        if case .downloading = state { state = releases.isEmpty ? .idle : .ready }
        if case let .validating(release, url) = state { state = .verified(release, url) }
    }

    private static func message(for error: Error, fallback: String) -> String {
        if let description = (error as? LocalizedError)?.errorDescription,
           !description.isEmpty {
            return description
        }
        return fallback
    }
}
