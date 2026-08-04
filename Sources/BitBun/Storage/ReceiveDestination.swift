import Foundation

enum ReceiveDestination {
    static func folder(fileManager: FileManager = .default) throws -> URL {
        guard let downloads = fileManager.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
            throw CocoaError(.fileNoSuchFile)
        }

        let folder = downloads.appendingPathComponent("BitBun", isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func uniqueURL(
        for suggestedName: String,
        in directory: URL,
        fileManager: FileManager = .default
    ) -> URL {
        let sanitized = URL(fileURLWithPath: suggestedName).lastPathComponent
        let safeName = sanitized.isEmpty || sanitized == "." ? "Received File" : sanitized
        let original = directory.appendingPathComponent(safeName, isDirectory: false)

        guard fileManager.fileExists(atPath: original.path) else { return original }

        let extensionName = original.pathExtension
        let stem = original.deletingPathExtension().lastPathComponent
        var index = 2

        while true {
            let candidateName = extensionName.isEmpty
                ? "\(stem) \(index)"
                : "\(stem) \(index).\(extensionName)"
            let candidate = directory.appendingPathComponent(candidateName, isDirectory: false)
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
            index += 1
        }
    }

    static func store(
        temporaryURL: URL,
        suggestedName: String,
        fileManager: FileManager = .default
    ) throws -> URL {
        let directory = try folder(fileManager: fileManager)
        let destination = uniqueURL(for: suggestedName, in: directory, fileManager: fileManager)
        let partial = directory.appendingPathComponent(".bitbun-\(UUID().uuidString).partial")

        do {
            try fileManager.copyItem(at: temporaryURL, to: partial)
            try fileManager.moveItem(at: partial, to: destination)
            return destination
        } catch {
            try? fileManager.removeItem(at: partial)
            throw error
        }
    }
}
