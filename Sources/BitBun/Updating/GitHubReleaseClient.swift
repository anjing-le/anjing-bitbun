import CryptoKit
import CoreServices
import Foundation

protocol URLSessioning: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

extension URLSession: URLSessioning {}

protocol UpdateServing: Sendable {
    func availableReleases(currentVersion: SemanticVersion) async throws -> [AppRelease]
    func download(
        _ release: AppRelease,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL
    func validateDownload(_ release: AppRelease, at url: URL) async throws
    func discardDownload(at url: URL) async
}

enum UpdateServiceError: LocalizedError, Equatable {
    case serviceUnavailable
    case responseTooLarge
    case invalidReleaseData
    case unsafeDownload
    case downloadTooLarge
    case sizeMismatch
    case digestMismatch
    case quarantineFailed
    case downloadUnavailable
    case cannotStoreDownload

    var errorDescription: String? {
        switch self {
        case .serviceUnavailable: "暂时无法连接 GitHub"
        case .responseTooLarge, .invalidReleaseData: "更新信息不可信"
        case .unsafeDownload: "更新下载地址不可信"
        case .downloadTooLarge: "更新文件大小异常"
        case .sizeMismatch, .digestMismatch: "更新校验失败，文件已删除"
        case .quarantineFailed: "无法安全标记更新文件"
        case .downloadUnavailable: "更新文件已失效，请重新下载"
        case .cannotStoreDownload: "无法保存更新文件"
        }
    }
}

actor GitHubReleaseClient: UpdateServing {
    static let releasesURL = URL(
        string: "https://api.github.com/repos/anjing-le/anjing-bitbun/releases?per_page=20"
    )!

    private static let maximumReleaseResponseBytes = 2 * 1_024 * 1_024
    private static let maximumDownloadBytes: Int64 = 512 * 1_024 * 1_024
    private static let maximumVisibleReleases = 5

    private let session: any URLSessioning
    private let downloadTransport: any DownloadTransporting
    private let fileManager: FileManager
    private let cacheDirectory: URL

    init(
        session: any URLSessioning = URLSession.shared,
        downloadTransport: (any DownloadTransporting)? = nil,
        fileManager: FileManager = .default,
        cacheDirectory: URL? = nil
    ) {
        self.session = session
        self.downloadTransport = downloadTransport ?? BoundedDownloadTransport(
            allowsURL: { GitHubReleaseClient.isAllowedDownloadResponseURL($0) }
        )
        self.fileManager = fileManager
        self.cacheDirectory = cacheDirectory
            ?? fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("BitBun/Updates", isDirectory: true)
    }

    func availableReleases(currentVersion: SemanticVersion) async throws -> [AppRelease] {
        var request = URLRequest(url: Self.releasesURL)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("BitBun/\(currentVersion.description)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              Self.isOfficialAPIURL(http.url ?? request.url),
              http.expectedContentLength <= Self.maximumReleaseResponseBytes,
              data.count <= Self.maximumReleaseResponseBytes else {
            throw UpdateServiceError.serviceUnavailable
        }

        return try Self.decodeAvailableReleases(
            from: data,
            currentVersion: currentVersion,
            includesPrereleases: currentVersion.major == 0 || currentVersion.isPrerelease
        )
    }

    func download(
        _ release: AppRelease,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        guard Self.isEligibleDownloadURL(release.asset.downloadURL, for: release.version),
              release.asset.name == Self.expectedAssetName(for: release.version),
              release.asset.byteCount > 0,
              release.asset.byteCount <= Self.maximumDownloadBytes,
              Self.isValidSHA256(release.asset.sha256) else {
            throw UpdateServiceError.unsafeDownload
        }

        let result = try await downloadTransport.download(
            from: release.asset.downloadURL,
            expectedByteCount: release.asset.byteCount,
            maximumByteCount: Self.maximumDownloadBytes,
            progress: progress
        )
        let temporaryURL = result.fileURL
        defer { try? fileManager.removeItem(at: temporaryURL) }
        try Task.checkCancellation()

        guard (200...299).contains(result.response.statusCode),
              Self.isAllowedDownloadResponseURL(result.response.url) else {
            throw UpdateServiceError.unsafeDownload
        }

        let fileSize = try temporaryURL.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let fileSize, Int64(fileSize) == release.asset.byteCount else {
            throw UpdateServiceError.sizeMismatch
        }

        let digest = try Self.sha256(of: temporaryURL)
        guard digest == release.asset.sha256 else {
            throw UpdateServiceError.digestMismatch
        }
        try Task.checkCancellation()

        let versionDirectory = cacheDirectory
            .appendingPathComponent(release.version.description, isDirectory: true)
        let operationDirectory = versionDirectory.appendingPathComponent(
            UUID().uuidString,
            isDirectory: true
        )
        let staging = operationDirectory.appendingPathComponent(
            ".download",
            isDirectory: false
        )
        let destination = operationDirectory.appendingPathComponent(
            release.asset.name,
            isDirectory: false
        )
        defer { try? fileManager.removeItem(at: staging) }

        do {
            try fileManager.createDirectory(
                at: operationDirectory,
                withIntermediateDirectories: true
            )
            try fileManager.moveItem(at: temporaryURL, to: staging)
            try fileManager.moveItem(at: staging, to: destination)
            try Self.applyQuarantine(to: destination, release: release)
            try validateDownloadFile(release, at: destination)
            try Task.checkCancellation()
            return destination
        } catch is CancellationError {
            try? fileManager.removeItem(at: operationDirectory)
            throw CancellationError()
        } catch let error as UpdateServiceError {
            try? fileManager.removeItem(at: operationDirectory)
            throw error
        } catch {
            try? fileManager.removeItem(at: operationDirectory)
            throw UpdateServiceError.cannotStoreDownload
        }
    }

    func validateDownload(_ release: AppRelease, at url: URL) async throws {
        do {
            try validateDownloadFile(release, at: url)
        } catch {
            discardDownloadFile(at: url)
            throw error
        }
    }

    func discardDownload(at url: URL) async {
        discardDownloadFile(at: url)
    }

    private func validateDownloadFile(_ release: AppRelease, at url: URL) throws {
        guard let operationDirectory = operationDirectory(for: url, release: release) else {
            throw UpdateServiceError.downloadUnavailable
        }

        let values = try url.resourceValues(forKeys: [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .quarantinePropertiesKey
        ])
        guard values.isRegularFile == true,
              values.isSymbolicLink != true,
              let fileSize = values.fileSize,
              Int64(fileSize) == release.asset.byteCount,
              Self.hasValidQuarantine(values.quarantineProperties),
              try Self.sha256(of: url) == release.asset.sha256,
              fileManager.fileExists(atPath: operationDirectory.path) else {
            throw UpdateServiceError.downloadUnavailable
        }
    }

    private func operationDirectory(for url: URL, release: AppRelease) -> URL? {
        let base = cacheDirectory.standardizedFileURL
        let candidate = url.standardizedFileURL
        let expectedVersionDirectory = base.appendingPathComponent(
            release.version.description,
            isDirectory: true
        )
        let operationDirectory = candidate.deletingLastPathComponent()

        guard candidate.lastPathComponent == release.asset.name,
              operationDirectory.deletingLastPathComponent() == expectedVersionDirectory,
              !operationDirectory.lastPathComponent.isEmpty else { return nil }

        let resolvedBase = base.resolvingSymlinksInPath()
        let resolvedCandidate = candidate.resolvingSymlinksInPath()
        guard resolvedCandidate.path.hasPrefix(resolvedBase.path + "/") else { return nil }
        return operationDirectory
    }

    private func discardDownloadFile(at url: URL) {
        let base = cacheDirectory.standardizedFileURL
        let candidate = url.standardizedFileURL
        guard candidate.path.hasPrefix(base.path + "/") else { return }
        let relative = candidate.path.dropFirst(base.path.count + 1).split(separator: "/")
        guard relative.count == 3 else { return }
        try? fileManager.removeItem(at: candidate.deletingLastPathComponent())
    }

    static func decodeAvailableReleases(
        from data: Data,
        currentVersion: SemanticVersion,
        includesPrereleases: Bool
    ) throws -> [AppRelease] {
        guard data.count <= maximumReleaseResponseBytes else {
            throw UpdateServiceError.responseTooLarge
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let responses: [GitHubReleaseResponse]
        do {
            responses = try decoder.decode([GitHubReleaseResponse].self, from: data)
        } catch {
            throw UpdateServiceError.invalidReleaseData
        }

        let releases = responses.compactMap { response -> AppRelease? in
            guard !response.draft,
                  let version = SemanticVersion(response.tagName),
                  version > currentVersion,
                  includesPrereleases || (!response.prerelease && !version.isPrerelease),
                  isOfficialReleasePageURL(response.htmlURL, version: version) else { return nil }

            let expectedName = expectedAssetName(for: version)
            let matchingAssets = response.assets.filter { $0.name == expectedName }
            guard matchingAssets.count == 1,
                  let sourceAsset = matchingAssets.first,
                  sourceAsset.state == "uploaded",
                  sourceAsset.size > 0,
                  sourceAsset.size <= maximumDownloadBytes,
                  let digest = normalizedSHA256(sourceAsset.digest),
                  isEligibleDownloadURL(sourceAsset.browserDownloadURL, for: version) else { return nil }

            let asset = ReleaseAsset(
                id: sourceAsset.id,
                name: sourceAsset.name,
                byteCount: sourceAsset.size,
                sha256: digest,
                downloadURL: sourceAsset.browserDownloadURL
            )
            return AppRelease(
                id: response.id,
                version: version,
                publishedAt: response.publishedAt,
                isPrerelease: response.prerelease || version.isPrerelease,
                releasePageURL: response.htmlURL,
                asset: asset
            )
        }

        return Array(
            releases
                .sorted { $0.version > $1.version }
                .prefix(maximumVisibleReleases)
        )
    }

    static func expectedAssetName(for version: SemanticVersion) -> String {
        "BitBun-\(version.description)-macos-universal.dmg"
    }

    static func isEligibleDownloadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "github.com" else { return false }
        return url.path.hasPrefix("/anjing-le/anjing-bitbun/releases/download/")
    }

    static func isEligibleDownloadURL(_ url: URL, for version: SemanticVersion) -> Bool {
        guard isEligibleDownloadURL(url) else { return false }
        return url.path == "/anjing-le/anjing-bitbun/releases/download/"
            + "\(version.tagName)/\(expectedAssetName(for: version))"
    }

    static func isAllowedDownloadResponseURL(_ url: URL?) -> Bool {
        guard let url,
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else { return false }
        return host == "github.com" || host.hasSuffix(".githubusercontent.com")
    }

    private static func isOfficialAPIURL(_ url: URL?) -> Bool {
        guard let url,
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "api.github.com" else { return false }
        return url.path == "/repos/anjing-le/anjing-bitbun/releases"
    }

    private static func isOfficialReleasePageURL(
        _ url: URL,
        version: SemanticVersion
    ) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "github.com" else { return false }
        return url.path == "/anjing-le/anjing-bitbun/releases/tag/\(version.tagName)"
    }

    private static func applyQuarantine(to url: URL, release: AppRelease) throws {
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineAgentBundleIdentifierKey as String:
                Bundle.main.bundleIdentifier ?? "cc.anjing.bitbun",
            kLSQuarantineTimeStampKey as String: Date(),
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
            kLSQuarantineDataURLKey as String: release.asset.downloadURL,
            kLSQuarantineOriginURLKey as String: release.releasePageURL
        ]
        var writableURL = url
        do {
            try writableURL.setResourceValues(values)
            let stored = try url.resourceValues(forKeys: [.quarantinePropertiesKey])
                .quarantineProperties
            guard hasValidQuarantine(stored) else {
                throw UpdateServiceError.quarantineFailed
            }
        } catch let error as UpdateServiceError {
            throw error
        } catch {
            throw UpdateServiceError.quarantineFailed
        }
    }

    private static func hasValidQuarantine(_ properties: [String: Any]?) -> Bool {
        guard let properties,
              properties[kLSQuarantineTypeKey as String] as? String
                == kLSQuarantineTypeWebDownload as String,
              properties[kLSQuarantineAgentBundleIdentifierKey as String] != nil else {
            return false
        }
        return true
    }

    private static func normalizedSHA256(_ digest: String?) -> String? {
        guard let digest = digest?.lowercased(), digest.hasPrefix("sha256:") else { return nil }
        let value = String(digest.dropFirst("sha256:".count))
        return isValidSHA256(value) ? value : nil
    }

    private static func isValidSHA256(_ value: String) -> Bool {
        value.count == 64 && value.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (97...102).contains(byte)
        }
    }

    private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()

        while true {
            try Task.checkCancellation()
            let data = try handle.read(upToCount: 1_024 * 1_024) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }

        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

private struct GitHubReleaseResponse: Decodable {
    let id: Int64
    let tagName: String
    let htmlURL: URL
    let draft: Bool
    let prerelease: Bool
    let publishedAt: Date?
    let assets: [GitHubAssetResponse]

    enum CodingKeys: String, CodingKey {
        case id
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case draft
        case prerelease
        case publishedAt = "published_at"
        case assets
    }
}

private struct GitHubAssetResponse: Decodable {
    let id: Int64
    let name: String
    let state: String
    let size: Int64
    let digest: String?
    let browserDownloadURL: URL

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case state
        case size
        case digest
        case browserDownloadURL = "browser_download_url"
    }
}
