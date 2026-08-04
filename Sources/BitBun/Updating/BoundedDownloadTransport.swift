import Foundation

struct DownloadTransportResult: @unchecked Sendable {
    let fileURL: URL
    let response: HTTPURLResponse
}

protocol DownloadTransporting: Sendable {
    func download(
        from url: URL,
        expectedByteCount: Int64,
        maximumByteCount: Int64,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> DownloadTransportResult
}

final class BoundedDownloadTransport: DownloadTransporting, @unchecked Sendable {
    private let allowsURL: @Sendable (URL?) -> Bool
    private let configuration: URLSessionConfiguration
    private let temporaryDirectory: URL

    init(
        allowsURL: @escaping @Sendable (URL?) -> Bool,
        configuration: URLSessionConfiguration = .ephemeral,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) {
        self.allowsURL = allowsURL
        self.configuration = configuration
        self.temporaryDirectory = temporaryDirectory
    }

    func download(
        from url: URL,
        expectedByteCount: Int64,
        maximumByteCount: Int64,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> DownloadTransportResult {
        let worker = try BoundedDownloadWorker(
            sourceURL: url,
            expectedByteCount: expectedByteCount,
            maximumByteCount: maximumByteCount,
            allowsURL: allowsURL,
            configuration: configuration,
            temporaryDirectory: temporaryDirectory,
            progress: progress
        )
        return try await withTaskCancellationHandler {
            try await worker.run()
        } onCancel: {
            worker.cancel()
        }
    }
}

private final class BoundedDownloadWorker: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let sourceURL: URL
    private let expectedByteCount: Int64
    private let maximumByteCount: Int64
    private let allowsURL: @Sendable (URL?) -> Bool
    private let configuration: URLSessionConfiguration
    private let progress: @Sendable (Double) -> Void
    private let temporaryURL: URL
    private let handle: FileHandle
    private let delegateQueue: OperationQueue

    private var continuation: CheckedContinuation<DownloadTransportResult, Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var response: HTTPURLResponse?
    private var receivedByteCount: Int64 = 0
    private var isCancelled = false
    private var isFinished = false

    init(
        sourceURL: URL,
        expectedByteCount: Int64,
        maximumByteCount: Int64,
        allowsURL: @escaping @Sendable (URL?) -> Bool,
        configuration: URLSessionConfiguration,
        temporaryDirectory: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) throws {
        self.sourceURL = sourceURL
        self.expectedByteCount = expectedByteCount
        self.maximumByteCount = maximumByteCount
        self.allowsURL = allowsURL
        self.configuration = configuration.copy() as? URLSessionConfiguration ?? configuration
        self.progress = progress
        temporaryURL = temporaryDirectory
            .appendingPathComponent("BitBun-\(UUID().uuidString).download")
        guard FileManager.default.createFile(atPath: temporaryURL.path, contents: nil) else {
            throw UpdateServiceError.cannotStoreDownload
        }
        do {
            handle = try FileHandle(forWritingTo: temporaryURL)
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
            throw UpdateServiceError.cannotStoreDownload
        }
        delegateQueue = OperationQueue()
        delegateQueue.name = "cc.anjing.bitbun.update-download"
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.qualityOfService = .userInitiated
        super.init()
    }

    func run() async throws -> DownloadTransportResult {
        try await withCheckedThrowingContinuation { continuation in
            delegateQueue.addOperation { [weak self] in
                guard let self else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                guard !isCancelled else {
                    finish(.failure(CancellationError()), continuation: continuation)
                    return
                }
                self.continuation = continuation
                start()
            }
        }
    }

    func cancel() {
        delegateQueue.addOperation { [weak self] in
            guard let self, !isFinished else { return }
            isCancelled = true
            if let task {
                task.cancel()
            } else if continuation != nil {
                finish(.failure(CancellationError()))
            }
        }
    }

    private func start() {
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 10 * 60
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil

        let session = URLSession(
            configuration: configuration,
            delegate: self,
            delegateQueue: delegateQueue
        )
        self.session = session
        var request = URLRequest(url: sourceURL)
        request.timeoutInterval = 30
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        let task = session.dataTask(with: request)
        self.task = task
        task.resume()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard allowsURL(request.url) else {
            completionHandler(nil)
            finish(.failure(UpdateServiceError.unsafeDownload))
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              allowsURL(http.url) else {
            completionHandler(.cancel)
            finish(.failure(UpdateServiceError.unsafeDownload))
            return
        }
        if http.expectedContentLength > maximumByteCount {
            completionHandler(.cancel)
            finish(.failure(UpdateServiceError.downloadTooLarge))
            return
        }
        if http.expectedContentLength >= 0,
           http.expectedContentLength != expectedByteCount {
            completionHandler(.cancel)
            finish(.failure(UpdateServiceError.sizeMismatch))
            return
        }
        self.response = http
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !isFinished else { return }
        let nextByteCount = receivedByteCount + Int64(data.count)
        if nextByteCount > maximumByteCount {
            finish(.failure(UpdateServiceError.downloadTooLarge))
            return
        }
        if nextByteCount > expectedByteCount {
            finish(.failure(UpdateServiceError.sizeMismatch))
            return
        }

        do {
            try handle.write(contentsOf: data)
            receivedByteCount = nextByteCount
            progress(min(Double(receivedByteCount) / Double(expectedByteCount), 1))
        } catch {
            finish(.failure(UpdateServiceError.cannotStoreDownload))
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard !isFinished else { return }
        if isCancelled {
            finish(.failure(CancellationError()))
            return
        }
        if let error {
            finish(.failure(error))
            return
        }
        guard receivedByteCount == expectedByteCount,
              let response else {
            finish(.failure(UpdateServiceError.sizeMismatch))
            return
        }
        finish(.success(DownloadTransportResult(fileURL: temporaryURL, response: response)))
    }

    private func finish(
        _ result: Result<DownloadTransportResult, Error>,
        continuation suppliedContinuation: CheckedContinuation<DownloadTransportResult, Error>? = nil
    ) {
        guard !isFinished else { return }
        isFinished = true
        try? handle.close()
        task?.cancel()
        session?.invalidateAndCancel()
        if case .failure = result {
            try? FileManager.default.removeItem(at: temporaryURL)
        }
        let continuation = suppliedContinuation ?? self.continuation
        self.continuation = nil
        continuation?.resume(with: result)
    }
}
