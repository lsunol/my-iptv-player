import Foundation

/// Streams an HTTP response straight into a file: the raw document never
/// enters the heap. Reports bytes written; enforces a byte ceiling (a disk /
/// anti-endless-stream guard, not a heap guard).
final class FileDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Result {
        let finalUrl: String
        let contentType: String?
        let bytes: Int64
    }

    private let destination: URL
    private let maxBytes: Int64
    private let onProgress: (Int64, Int64) -> Void
    private let lock = NSLock()
    private var handle: FileHandle?
    private var written: Int64 = 0
    private var expected: Int64 = -1
    private var failure: Error?
    private var response: HTTPURLResponse?
    private var continuation: CheckedContinuation<Result, Error>?

    init(destination: URL, maxBytes: Int64, onProgress: @escaping (Int64, Int64) -> Void) {
        self.destination = destination
        self.maxBytes = maxBytes
        self.onProgress = onProgress
    }

    func run(_ request: URLRequest, configuration: URLSessionConfiguration) async throws -> Result {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                self.continuation = continuation
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            failure = PlaylistError.unknown
            completionHandler(.cancel)
            return
        }
        self.response = http
        if !(200...299).contains(http.statusCode) {
            failure = PlaylistError.http(http.statusCode)
            completionHandler(.cancel)
            return
        }
        if let type = http.value(forHTTPHeaderField: "Content-Type"), type.lowercased().contains("text/html") {
            failure = PlaylistError.html
            completionHandler(.cancel)
            return
        }
        do {
            FileManager.default.createFile(atPath: destination.path, contents: nil)
            handle = try FileHandle(forWritingTo: destination)
            try handle?.truncate(atOffset: 0)
        } catch {
            failure = PlaylistError.unknown
            completionHandler(.cancel)
            return
        }
        expected = http.expectedContentLength
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil, let handle else { return }
        written += Int64(data.count)
        if written > maxBytes {
            failure = PlaylistError.tooLarge(written)
            dataTask.cancel()
            return
        }
        do {
            try handle.write(contentsOf: data)
        } catch {
            failure = PlaylistError.unknown
            dataTask.cancel()
            return
        }
        onProgress(written, expected)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close()
        handle = nil
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        guard let continuation else { return }
        if let failure {
            continuation.resume(throwing: failure)
        } else if let error {
            continuation.resume(throwing: PlaylistError.from(error))
        } else {
            continuation.resume(returning: Result(
                finalUrl: (response?.url ?? task.originalRequest?.url)?.absoluteString ?? "",
                contentType: response?.value(forHTTPHeaderField: "Content-Type"),
                bytes: written
            ))
        }
    }
}
