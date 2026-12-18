import Foundation

// Some downloads have an .mp4 suffix but contain Matroska. Keep the original URL
// as the playlist/progress identity and only give AVPlayer a temporary MP4.
enum LocalRemux {
    static func isMatroska(_ header: Data) -> Bool {
        header.starts(with: [0x1a, 0x45, 0xdf, 0xa3]) &&
            header.prefix(4096).range(of: Data("matroska".utf8)) != nil
    }

    static func prepare(_ source: URL, attempt: UUID) async throws -> URL {
        try Task.checkCancellation()
        let file = try FileHandle(forReadingFrom: source)
        defer { try? file.close() }
        let header = try file.read(upToCount: 65536) ?? Data()
        guard isMatroska(header) else { return source }
        guard let helper = Bundle.main.url(forAuxiliaryExecutable: "LocalRemux") else {
            throw PlayerError.missingHelper
        }
        let folder = Media.cache.appending(path: "Local", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let capacity = try folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize
        if let capacity, let size, capacity - size < 512 * Limits.mb { throw PlayerError.diskLimit }

        let output = folder.appending(path: UUID().uuidString + ".mp4")
        let process = Process()
        process.executableURL = helper
        // Uppercase V excludes attached cover art. Tag HEVC for Apple decoders.
        var arguments = ["-nostdin", "-v", "error", "-n", "-f", "matroska", "-i", source.path,
                         "-map", "0:V:0", "-map", "0:a?", "-c", "copy"]
        if header.range(of: Data("V_MPEGH/ISO/HEVC".utf8)) != nil {
            arguments += ["-tag:v", "hvc1"]
        }
        process.arguments = arguments + [output.path]
        process.standardError = FileHandle.nullDevice
        do {
            let status: Int32 = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    process.terminationHandler = { child in
                        continuation.resume(returning: child.terminationStatus)
                    }
                    do {
                        try Task.checkCancellation()
                        try process.run()
                        if Task.isCancelled && process.isRunning { process.terminate() }
                    } catch {
                        process.terminationHandler = nil
                        continuation.resume(throwing: error)
                    }
                }
            } onCancel: {
                if process.isRunning { process.terminate() }
            }
            try Task.checkCancellation()
            Diagnostics.record("local.remux", attempt: attempt, ["status": String(status)])
            guard status == 0 else { throw PlayerError.invalidVideo }
            return output
        } catch {
            Media.remove(output, attempt: attempt)
            throw error
        }
    }
}
