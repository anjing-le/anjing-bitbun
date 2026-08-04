import CryptoKit
import CoreServices
import Foundation
import XCTest
@testable import BitBun

final class SemanticVersionTests: XCTestCase {
    func testSemanticOrderingHandlesNumericComponentsAndPrereleases() throws {
        let patchNine = try XCTUnwrap(SemanticVersion("v0.0.9"))
        let patchTen = try XCTUnwrap(SemanticVersion("v0.0.10"))
        let betaTwo = try XCTUnwrap(SemanticVersion("v1.0.0-beta.2"))
        let betaTen = try XCTUnwrap(SemanticVersion("v1.0.0-beta.10"))
        let stable = try XCTUnwrap(SemanticVersion("v1.0.0"))

        XCTAssertLessThan(patchNine, patchTen)
        XCTAssertLessThan(betaTwo, betaTen)
        XCTAssertLessThan(betaTen, stable)
    }

    func testSemanticParserRejectsLooseOrAmbiguousTags() {
        XCTAssertNil(SemanticVersion("0.0.1"))
        XCTAssertNil(SemanticVersion("v01.0.1"))
        XCTAssertNil(SemanticVersion("v1.0"))
        XCTAssertNil(SemanticVersion("v1.0.0+build"))
        XCTAssertNil(SemanticVersion("v1.0.0-beta..1"))
        XCTAssertNil(SemanticVersion("v1.0.0-β"))
    }
}

final class GitHubReleaseFilteringTests: XCTestCase {
    func testOnlyNewVerifiedOfficialAssetsAreOffered() throws {
        let digest = "sha256:" + String(repeating: "a", count: 64)
        let data = try releaseData([
            release(version: "0.0.3", digest: digest),
            release(version: "0.0.4", assetName: "BitBun-0.0.4-macos-universal-unsigned.dmg", digest: digest),
            release(version: "0.0.5", digest: nil),
            release(version: "0.0.6", draft: true, digest: digest),
            release(version: "0.0.1", digest: digest),
            release(version: "0.0.7", digest: digest, duplicateAsset: true),
            release(version: "0.0.8-beta.1", prerelease: true, digest: digest),
            release(version: "0.0.9", digest: digest, officialPage: false),
            release(version: "0.0.10", state: "starter", digest: digest)
        ])

        let releases = try GitHubReleaseClient.decodeAvailableReleases(
            from: data,
            currentVersion: try XCTUnwrap(SemanticVersion("v0.0.2")),
            includesPrereleases: true
        )

        XCTAssertEqual(releases.map(\.version.description), ["0.0.8-beta.1", "0.0.3"])
        XCTAssertEqual(releases.last?.asset.sha256, String(repeating: "a", count: 64))
    }

    func testStableChannelExcludesPrereleases() throws {
        let digest = "sha256:" + String(repeating: "b", count: 64)
        let data = try releaseData([
            release(version: "1.1.0-beta.1", prerelease: true, digest: digest),
            release(version: "1.0.1", digest: digest)
        ])

        let releases = try GitHubReleaseClient.decodeAvailableReleases(
            from: data,
            currentVersion: try XCTUnwrap(SemanticVersion("v1.0.0")),
            includesPrereleases: false
        )

        XCTAssertEqual(releases.map(\.version.description), ["1.0.1"])
    }

    func testCurrentPrereleaseContinuesReceivingPrereleaseUpdates() async throws {
        let digest = "sha256:" + String(repeating: "c", count: 64)
        let data = try releaseData([
            release(version: "1.0.0-beta.2", prerelease: true, digest: digest)
        ])
        let response = try XCTUnwrap(HTTPURLResponse(
            url: GitHubReleaseClient.releasesURL,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Length": "\(data.count)"]
        ))
        let client = GitHubReleaseClient(
            session: APISessionStub(data: data, response: response)
        )

        let releases = try await client.availableReleases(
            currentVersion: try XCTUnwrap(SemanticVersion("v1.0.0-beta.1"))
        )

        XCTAssertEqual(releases.map(\.version.description), ["1.0.0-beta.2"])
    }

    func testDownloadURLAllowlistUsesExactHostBoundaries() throws {
        XCTAssertTrue(GitHubReleaseClient.isEligibleDownloadURL(
            try XCTUnwrap(URL(string: "https://github.com/anjing-le/anjing-bitbun/releases/download/v0.0.2/BitBun-0.0.2-macos-universal.dmg"))
        ))
        XCTAssertFalse(GitHubReleaseClient.isEligibleDownloadURL(
            try XCTUnwrap(URL(string: "https://github.com.evil.example/anjing-le/anjing-bitbun/releases/download/v0.0.2/file.dmg"))
        ))
        let version = try XCTUnwrap(SemanticVersion("v0.0.2"))
        XCTAssertFalse(GitHubReleaseClient.isEligibleDownloadURL(
            try XCTUnwrap(URL(string: "https://github.com/anjing-le/anjing-bitbun/releases/download/v9.9.9/BitBun-0.0.2-macos-universal.dmg")),
            for: version
        ))
        XCTAssertTrue(GitHubReleaseClient.isAllowedDownloadResponseURL(
            try XCTUnwrap(URL(string: "https://release-assets.githubusercontent.com/file"))
        ))
        XCTAssertFalse(GitHubReleaseClient.isAllowedDownloadResponseURL(
            try XCTUnwrap(URL(string: "https://githubusercontent.com.evil.example/file"))
        ))
    }

    private func releaseData(_ releases: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: releases)
    }

    private func release(
        version: String,
        assetName: String? = nil,
        draft: Bool = false,
        prerelease: Bool = false,
        state: String = "uploaded",
        digest: String?,
        duplicateAsset: Bool = false,
        officialPage: Bool = true
    ) -> [String: Any] {
        let name = assetName ?? "BitBun-\(version)-macos-universal.dmg"
        let asset: [String: Any] = [
            "id": Int64.random(in: 1...Int64.max),
            "name": name,
            "state": state,
            "size": 128,
            "digest": digest ?? NSNull(),
            "browser_download_url": "https://github.com/anjing-le/anjing-bitbun/releases/download/v\(version)/\(name)"
        ]
        return [
            "id": Int64.random(in: 1...Int64.max),
            "tag_name": "v\(version)",
            "html_url": officialPage
                ? "https://github.com/anjing-le/anjing-bitbun/releases/tag/v\(version)"
                : "https://example.com/releases/v\(version)",
            "draft": draft,
            "prerelease": prerelease,
            "published_at": NSNull(),
            "assets": duplicateAsset ? [asset, asset] : [asset]
        ]
    }
}

final class BoundedDownloadTransportTests: XCTestCase {
    func testStopsWhenReceivedBytesExceedMaximum() async throws {
        let folder = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = makeTransport(temporaryDirectory: folder)

        do {
            _ = try await transport.download(
                from: URL(string: "https://updates.test/oversize")!,
                expectedByteCount: 10,
                maximumByteCount: 4,
                progress: { _ in }
            )
            XCTFail("Expected maximum size failure")
        } catch {
            XCTAssertEqual(error as? UpdateServiceError, .downloadTooLarge)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testRejectsWrongContentLengthBeforeAcceptingBody() async throws {
        let folder = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = makeTransport(temporaryDirectory: folder)

        do {
            _ = try await transport.download(
                from: URL(string: "https://updates.test/wrong-length")!,
                expectedByteCount: 5,
                maximumByteCount: 10,
                progress: { _ in }
            )
            XCTFail("Expected content length failure")
        } catch {
            XCTAssertEqual(error as? UpdateServiceError, .sizeMismatch)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    private func makeTransport(temporaryDirectory: URL) -> BoundedDownloadTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UpdateDownloadURLProtocol.self]
        return BoundedDownloadTransport(
            allowsURL: { $0?.scheme == "https" && $0?.host == "updates.test" },
            configuration: configuration,
            temporaryDirectory: temporaryDirectory
        )
    }

    private func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

final class GitHubReleaseDownloadTests: XCTestCase {
    func testVerifiedDownloadMovesIntoUpdateCache() async throws {
        let data = Data("trusted update".utf8)
        let source = temporaryFile(data: data)
        let cache = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: cache) }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let release = makeRelease(byteCount: Int64(data.count), digest: digest)
        let response = try XCTUnwrap(HTTPURLResponse(
            url: URL(string: "https://release-assets.githubusercontent.com/asset")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Length": "\(data.count)"]
        ))
        let transport = DownloadTransportStub(fileURL: source, response: response)
        let client = GitHubReleaseClient(
            downloadTransport: transport,
            cacheDirectory: cache
        )

        let result = try await client.download(release) { _ in }

        XCTAssertEqual(try Data(contentsOf: result), data)
        XCTAssertEqual(result.lastPathComponent, release.asset.name)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        let quarantine = try result.resourceValues(forKeys: [.quarantinePropertiesKey])
            .quarantineProperties
        XCTAssertEqual(
            quarantine?[kLSQuarantineTypeKey as String] as? String,
            kLSQuarantineTypeWebDownload as String
        )
        try await client.validateDownload(release, at: result)
    }

    func testDigestMismatchDeletesTemporaryDownload() async throws {
        let data = Data("tampered update".utf8)
        let source = temporaryFile(data: data)
        let cache = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: cache) }
        let release = makeRelease(
            byteCount: Int64(data.count),
            digest: String(repeating: "a", count: 64)
        )
        let response = try XCTUnwrap(HTTPURLResponse(
            url: URL(string: "https://objects.githubusercontent.com/asset")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Length": "\(data.count)"]
        ))
        let client = GitHubReleaseClient(
            downloadTransport: DownloadTransportStub(fileURL: source, response: response),
            cacheDirectory: cache
        )

        do {
            _ = try await client.download(release) { _ in }
            XCTFail("Expected digest mismatch")
        } catch {
            XCTAssertEqual(error as? UpdateServiceError, .digestMismatch)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
    }

    func testOpenTimeValidationRejectsAndDeletesTamperedCache() async throws {
        let data = Data("trusted update".utf8)
        let source = temporaryFile(data: data)
        let cache = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: cache) }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let release = makeRelease(byteCount: Int64(data.count), digest: digest)
        let response = try XCTUnwrap(HTTPURLResponse(
            url: URL(string: "https://release-assets.githubusercontent.com/asset")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Length": "\(data.count)"]
        ))
        let client = GitHubReleaseClient(
            downloadTransport: DownloadTransportStub(fileURL: source, response: response),
            cacheDirectory: cache
        )
        let result = try await client.download(release) { _ in }
        try Data("tampered".utf8).write(to: result)

        do {
            try await client.validateDownload(release, at: result)
            XCTFail("Expected validation failure")
        } catch {
            XCTAssertEqual(error as? UpdateServiceError, .downloadUnavailable)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.deletingLastPathComponent().path))
    }

    func testSizeMismatchDeletesTemporaryDownload() async throws {
        let data = Data("short".utf8)
        let source = temporaryFile(data: data)
        let cache = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: cache) }
        let release = makeRelease(
            byteCount: Int64(data.count + 1),
            digest: String(repeating: "a", count: 64)
        )
        let response = try XCTUnwrap(HTTPURLResponse(
            url: URL(string: "https://objects.githubusercontent.com/asset")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Length": "\(data.count + 1)"]
        ))
        let client = GitHubReleaseClient(
            downloadTransport: DownloadTransportStub(fileURL: source, response: response),
            cacheDirectory: cache
        )

        do {
            _ = try await client.download(release) { _ in }
            XCTFail("Expected size mismatch")
        } catch {
            XCTAssertEqual(error as? UpdateServiceError, .sizeMismatch)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
    }

    private func makeRelease(byteCount: Int64, digest: String) -> AppRelease {
        let version = SemanticVersion(major: 0, minor: 0, patch: 2)
        let name = GitHubReleaseClient.expectedAssetName(for: version)
        return AppRelease(
            id: 2,
            version: version,
            publishedAt: nil,
            isPrerelease: true,
            releasePageURL: URL(string: "https://github.com/anjing-le/anjing-bitbun/releases/tag/v0.0.2")!,
            asset: ReleaseAsset(
                id: 20,
                name: name,
                byteCount: byteCount,
                sha256: digest,
                downloadURL: URL(string: "https://github.com/anjing-le/anjing-bitbun/releases/download/v0.0.2/\(name)")!
            )
        )
    }

    private func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func temporaryFile(data: Data) -> URL {
        let directory = temporaryDirectory()
        let url = directory.appendingPathComponent("download.tmp")
        FileManager.default.createFile(atPath: url.path, contents: data)
        return url
    }
}

@MainActor
final class UpdateModelTests: XCTestCase {
    func testModelDoesNothingBeforeExplicitPresentation() async throws {
        let service = UpdateServiceStub(releases: [], downloadURL: URL(fileURLWithPath: "/tmp/unused"))
        let opener = UpdateOpenerSpy()
        _ = UpdateModel(
            service: service,
            opener: opener,
            currentVersion: try XCTUnwrap(SemanticVersion("v0.0.1"))
        )

        let counts = await service.counts()
        XCTAssertEqual(counts.checks, 0)
        XCTAssertEqual(counts.downloads, 0)
        XCTAssertEqual(opener.openCount, 0)
    }

    func testVerifiedDownloadOpensOnlyAfterExplicitAction() async throws {
        let release = testRelease()
        let service = UpdateServiceStub(
            releases: [release],
            downloadURL: URL(fileURLWithPath: "/tmp/BitBun-test.dmg")
        )
        let opener = UpdateOpenerSpy()
        let model = UpdateModel(
            service: service,
            opener: opener,
            currentVersion: try XCTUnwrap(SemanticVersion("v0.0.1"))
        )

        model.present()
        await wait { model.state == .ready }
        model.downloadSelected()
        await wait {
            if case .verified = model.state { return true }
            return false
        }

        XCTAssertEqual(opener.openCount, 0)
        model.openVerifiedDownload()
        await wait { opener.openCount == 1 }
        XCTAssertEqual(opener.openCount, 1)
    }

    func testFailedOpenTimeValidationNeverCallsWorkspace() async throws {
        let release = testRelease()
        let service = UpdateServiceStub(
            releases: [release],
            downloadURL: URL(fileURLWithPath: "/tmp/BitBun-invalid.dmg"),
            validationError: .downloadUnavailable
        )
        let opener = UpdateOpenerSpy()
        let model = UpdateModel(
            service: service,
            opener: opener,
            currentVersion: try XCTUnwrap(SemanticVersion("v0.0.1"))
        )

        model.present()
        await wait { model.state == .ready }
        model.downloadSelected()
        await wait {
            if case .verified = model.state { return true }
            return false
        }
        model.openVerifiedDownload()
        await wait {
            if case .failed = model.state { return true }
            return false
        }

        XCTAssertEqual(opener.openCount, 0)
        let counts = await service.counts()
        XCTAssertEqual(counts.validations, 1)
    }

    private func wait(
        attempts: Int = 100,
        until condition: @escaping @MainActor () -> Bool
    ) async {
        for _ in 0..<attempts {
            if condition() { return }
            await Task.yield()
        }
        XCTFail("Timed out waiting for state")
    }

    private func testRelease() -> AppRelease {
        let version = SemanticVersion(major: 0, minor: 0, patch: 2)
        return AppRelease(
            id: 2,
            version: version,
            publishedAt: nil,
            isPrerelease: true,
            releasePageURL: URL(string: "https://github.com/anjing-le/anjing-bitbun/releases/tag/v0.0.2")!,
            asset: ReleaseAsset(
                id: 20,
                name: GitHubReleaseClient.expectedAssetName(for: version),
                byteCount: 1,
                sha256: String(repeating: "a", count: 64),
                downloadURL: URL(string: "https://github.com/anjing-le/anjing-bitbun/releases/download/v0.0.2/file")!
            )
        )
    }
}

private final class DownloadTransportStub: DownloadTransporting, @unchecked Sendable {
    let fileURL: URL
    let response: HTTPURLResponse

    init(fileURL: URL, response: HTTPURLResponse) {
        self.fileURL = fileURL
        self.response = response
    }

    func download(
        from url: URL,
        expectedByteCount: Int64,
        maximumByteCount: Int64,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> DownloadTransportResult {
        progress(1)
        return DownloadTransportResult(
            fileURL: fileURL,
            response: response
        )
    }
}

private struct APISessionStub: URLSessioning, @unchecked Sendable {
    let data: Data
    let response: HTTPURLResponse

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        (data, response)
    }
}

private final class UpdateDownloadURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "updates.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let body = Data(repeating: 0x42, count: 5)
        let headers: [String: String]? = url.path == "/wrong-length"
            ? ["Content-Length": "6"]
            : nil
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private actor UpdateServiceStub: UpdateServing {
    let releases: [AppRelease]
    let downloadURL: URL
    let validationError: UpdateServiceError?
    private var checkCount = 0
    private var downloadCount = 0
    private var validationCount = 0

    init(
        releases: [AppRelease],
        downloadURL: URL,
        validationError: UpdateServiceError? = nil
    ) {
        self.releases = releases
        self.downloadURL = downloadURL
        self.validationError = validationError
    }

    func availableReleases(currentVersion: SemanticVersion) async throws -> [AppRelease] {
        checkCount += 1
        return releases
    }

    func download(
        _ release: AppRelease,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        downloadCount += 1
        progress(1)
        return downloadURL
    }

    func validateDownload(_ release: AppRelease, at url: URL) async throws {
        validationCount += 1
        if let validationError { throw validationError }
    }

    func discardDownload(at url: URL) async {}

    func counts() -> (checks: Int, downloads: Int, validations: Int) {
        (checkCount, downloadCount, validationCount)
    }
}

@MainActor
private final class UpdateOpenerSpy: UpdateOpening {
    private(set) var openCount = 0

    func open(_ url: URL) -> Bool {
        openCount += 1
        return true
    }
}
