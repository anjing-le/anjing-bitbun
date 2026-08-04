import Foundation

struct TransferItem: Identifiable, Equatable {
    enum Direction: Equatable {
        case incoming
        case outgoing
    }

    enum State: Equatable {
        case transferring
        case completed
        case failed(String)
    }

    enum LocalFileAvailability: Equatable {
        case unknown
        case available
        case missing
    }

    enum Content: Equatable {
        case file
        case clipboardImage
        case clipboardText(String)
    }

    let id: UUID
    let name: String
    let peerName: String
    let direction: Direction
    let startedAt: Date
    let content: Content
    var localURL: URL?
    var localFileAvailability: LocalFileAvailability
    var fractionCompleted: Double
    var state: State

    init(
        id: UUID = UUID(),
        name: String,
        peerName: String,
        direction: Direction,
        startedAt: Date = Date(),
        content: Content = .file,
        localURL: URL? = nil,
        localFileAvailability: LocalFileAvailability = .unknown,
        fractionCompleted: Double = 0,
        state: State = .transferring
    ) {
        self.id = id
        self.name = name
        self.peerName = peerName
        self.direction = direction
        self.startedAt = startedAt
        self.content = content
        self.localURL = localURL
        self.localFileAvailability = localFileAvailability
        self.fractionCompleted = fractionCompleted
        self.state = state
    }

    mutating func refreshLocalFileAvailability(fileManager: FileManager = .default) {
        guard case .completed = state, let localURL else {
            localFileAvailability = .unknown
            return
        }

        let accessStarted = localURL.startAccessingSecurityScopedResource()
        defer {
            if accessStarted { localURL.stopAccessingSecurityScopedResource() }
        }

        localFileAvailability = fileManager.fileExists(atPath: localURL.path)
            ? .available
            : .missing
    }
}
