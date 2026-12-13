import Foundation
import Synchronization

// One delegate per request. Only URLSession's serial delegate queue mutates
// the transfer state after resume(). Cancellation goes through URLSessionTask.
private final class VideoTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let file: FileHandle
    let budget: Int
    var continuation: CheckedContinuation<Int, Error>?
    private var written = 0
    private var failure: Error?
    private var expected: Int
    private var lastPercent = -1
    private let attempt: UUID
    private let started = ContinuousClock.now
    private let progress: @Sendable (Double) -> Void

    init(file: FileHandle, budget: Int, expected: Int, attempt: UUID, progress: @escaping @Sendable (Double) -> Void) {
        self.attempt = attempt
        self.file = file
        self.budget = budget
        self.expected = expected
        self.progress = progress
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        Diagnostics.record("download.response", attempt: attempt, ["status": String(status), "bytes": String(response.expectedContentLength)])
        if status != 200 { failure = PlayerError.http(status) }
        else if response.expectedContentLength > budget { failure = PlayerError.diskLimit }
        if response.expectedContentLength > 0 { expected = Int(response.expectedContentLength) }
        completionHandler(failure == nil ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        do {
            guard data.count <= budget - written else { throw PlayerError.diskLimit }
            try file.write(contentsOf: data)
            written += data.count
            if expected > 0, written * 100 / expected != lastPercent {
                lastPercent = written * 100 / expected
                progress(min(1, Double(written) / Double(expected)))
            }
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        Diagnostics.record("download.complete", attempt: attempt, ["bytes": String(written), "elapsed": started.duration(to: .now).description], error: failure ?? error)
        if let error = failure ?? error { continuation?.resume(throwing: error) }
        else { continuation?.resume(returning: written) }
        continuation = nil
    }
}

func downloadVideo(from url: URL, to destination: URL, budget: Int, expected: Int, attempt: UUID,
                   progress: @escaping @Sendable (Double) -> Void) async throws -> Int {
    try Data().write(to: destination)
    let file = try FileHandle(forWritingTo: destination)
    defer {
        do { try file.close() }
        catch { Diagnostics.record("download.close.failed", attempt: attempt, error: error) }
    }
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.timeoutIntervalForRequest = 25
    config.timeoutIntervalForResource = 180
    let delegate = VideoTransfer(file: file, budget: budget, expected: expected, attempt: attempt, progress: progress)
    let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    let active = Mutex<URLSessionDataTask?>(nil)
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            delegate.continuation = continuation
            let task = session.dataTask(with: url)
            active.withLock { $0 = task }
            task.resume()
            if Task.isCancelled { task.cancel() }
        }
    } onCancel: {
        active.withLock { $0 }?.cancel()
    }
}
