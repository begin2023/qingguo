import Foundation

enum MediaPreparation {
    private static func playerHelper() throws -> URL {
        if let bundled = Bundle.main.url(forAuxiliaryExecutable: "PlayerHelper") { return bundled }
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = root.appending(path: ".build/player/PlayerHelper")
        guard FileManager.default.isExecutableFile(atPath: file.path) else { throw PlayerError.missingHelper }
        return file
    }

    static func prepare(input: URL, output: URL, key: String, remaining: Int, attempt: UUID) async throws {
        let helper = try playerHelper()
        let process = Process()
        let pipe = Pipe()
        let diagnostics = Pipe()
        process.executableURL = helper
        process.standardInput = pipe
        process.standardError = diagnostics
        process.arguments = [input.path, output.path, String(remaining)]
        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { child in
                    Diagnostics.record("helper.exit", attempt: attempt, ["status": String(child.terminationStatus),
                        "signal": String(child.terminationReason == .uncaughtSignal)])
                    continuation.resume(returning: child.terminationStatus)
                }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                    return
                }
                // Drain stderr concurrently so a verbose helper can always finish.
                DispatchQueue.global(qos: .utility).async {
                    do {
                        while let data = try diagnostics.fileHandleForReading.read(upToCount: 16384), !data.isEmpty {
                            let message = String(decoding: data, as: UTF8.self).replacingOccurrences(of: key, with: "[redacted]")
                            Diagnostics.record("helper.stderr", attempt: attempt, ["message": message])
                        }
                    } catch { Diagnostics.record("helper.read.failed", attempt: attempt, error: error) }
                }
                // A closed or incomplete pipe also makes the helper exit.
                do { try pipe.fileHandleForWriting.write(contentsOf: Data(key.utf8)) }
                catch { Diagnostics.record("helper.write.failed", attempt: attempt, error: error) }
                do { try pipe.fileHandleForWriting.close() }
                catch { Diagnostics.record("helper.close.failed", attempt: attempt, error: error) }
                if Task.isCancelled && process.isRunning { process.terminate() }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        try Task.checkCancellation()
        if status == SIGXFSZ || status == 3 { throw PlayerError.diskLimit }
        if status != 0 { throw PlayerError.invalidVideo }
    }
}
