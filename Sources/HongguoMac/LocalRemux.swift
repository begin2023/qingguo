import Foundation

// Some downloads have an .mp4 suffix but contain Matroska, while others use
// HEVC sample entry hev1 that AVFoundation rejects. Keep the original URL as
// the playlist/progress identity and only give AVPlayer a temporary MP4.
enum LocalRemux {
    private static let cacheVersion = "v2"

    static func isMatroska(_ header: Data) -> Bool {
        header.starts(with: [0x1a, 0x45, 0xdf, 0xa3]) &&
            header.prefix(4096).range(of: Data("matroska".utf8)) != nil
    }

    static func isISOBaseMedia(_ header: Data) -> Bool {
        header.count >= 12 && header[4..<8] == Data("ftyp".utf8)
    }

    static func needsHEVCTagFix(at source: URL) throws -> Bool {
        let file = try FileHandle(forReadingFrom: source)
        defer { try? file.close() }
        let length = UInt64(try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        var offset: UInt64 = 0
        while offset + 8 <= length {
            try file.seek(toOffset: offset)
            let header = try file.read(upToCount: 16) ?? Data()
            guard header.count >= 8 else { return false }
            var size = UInt64(header.prefix(4).reduce(0) { ($0 << 8) | UInt64($1) })
            let type = header[4..<8]
            var headerSize: UInt64 = 8
            if size == 1 {
                guard header.count >= 16 else { return false }
                size = header[8..<16].reduce(0) { ($0 << 8) | UInt64($1) }
                headerSize = 16
            } else if size == 0 {
                size = length - offset
            }
            guard size >= headerSize else { return false }
            if type == Data("moov".utf8) {
                guard size <= 64 * 1024 * 1024 else { return false }
                try file.seek(toOffset: offset)
                let data = try file.read(upToCount: Int(size)) ?? Data()
                return data.range(of: Data("hev1".utf8)) != nil
            }
            offset += size
        }
        return false
    }

    static func prepare(_ source: URL, attempt: UUID) async throws -> URL {
        try await prepare(source, attempt: attempt, destination: nil)
    }

    static func needsPreparation(at source: URL) throws -> Bool {
        let file = try FileHandle(forReadingFrom: source)
        defer { try? file.close() }
        let header = try file.read(upToCount: 65536) ?? Data()
        if isMatroska(header) { return true }
        return try isISOBaseMedia(header) && needsHEVCTagFix(at: source)
    }

    static func prepareCached(_ source: URL, mediaID: String) async throws -> URL {
        guard try needsPreparation(at: source) else { return source }
        let folder = Media.cache.appending(path: "LAN", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let output = folder.appending(path: "\(mediaID)-\(cacheVersion).mp4")
        let legacy = folder.appending(path: mediaID + ".mp4")
        if let size = try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 {
            try? FileManager.default.removeItem(at: legacy)
            return output
        }
        let prepared = try await prepare(source, attempt: UUID(), destination: output)
        try? FileManager.default.removeItem(at: legacy)
        return prepared
    }

    static func removeCache(mediaID: String) {
        let folder = Media.cache.appending(path: "LAN", directoryHint: .isDirectory)
        let current = folder.appending(path: "\(mediaID)-\(cacheVersion).mp4")
        let legacy = folder.appending(path: mediaID + ".mp4")
        try? FileManager.default.removeItem(at: current)
        try? FileManager.default.removeItem(at: legacy)
    }

    static func remuxArguments(
        source: URL,
        output: URL,
        matroska: Bool,
        tagHEVC: Bool
    ) -> [String] {
        var arguments = ["-nostdin", "-v", "error", "-n"]
        if matroska { arguments += ["-f", "matroska"] }
        // AVFoundation enables every default audio track in a file. Keep one
        // track so dual-audio downloads cannot play two soundtracks at once.
        arguments += ["-i", source.path, "-map", "0:V:0", "-map", "0:a:0?", "-c", "copy"]
        if tagHEVC { arguments += ["-tag:v", "hvc1"] }
        return arguments + [output.path]
    }

    private static func prepare(_ source: URL, attempt: UUID, destination: URL?) async throws -> URL {
        try Task.checkCancellation()
        let file = try FileHandle(forReadingFrom: source)
        defer { try? file.close() }
        let header = try file.read(upToCount: 65536) ?? Data()
        let matroska = isMatroska(header)
        let hev1: Bool
        if !matroska && isISOBaseMedia(header) {
            hev1 = try needsHEVCTagFix(at: source)
        } else {
            hev1 = false
        }
        guard matroska || hev1 else { return source }
        guard let helper = Bundle.main.url(forAuxiliaryExecutable: "LocalRemux") else {
            throw PlayerError.missingHelper
        }
        let folder = destination?.deletingLastPathComponent()
            ?? Media.cache.appending(path: "Local", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let capacity = try folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize
        if let capacity, let size, capacity - size < 512 * Limits.mb { throw PlayerError.diskLimit }

        let output = destination ?? folder.appending(path: UUID().uuidString + ".mp4")
        let temporary = destination.map { _ in
            folder.appending(path: UUID().uuidString + ".tmp.mp4")
        }
        let writeURL = temporary ?? output
        let process = Process()
        process.executableURL = helper
        // Uppercase V excludes attached cover art. Tag HEVC for Apple decoders.
        process.arguments = remuxArguments(
            source: source,
            output: writeURL,
            matroska: matroska,
            tagHEVC: hev1 || header.range(of: Data("V_MPEGH/ISO/HEVC".utf8)) != nil
        )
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
            if let temporary {
                if FileManager.default.fileExists(atPath: output.path) {
                    try FileManager.default.removeItem(at: output)
                }
                try FileManager.default.moveItem(at: temporary, to: output)
            }
            return output
        } catch {
            Media.remove(writeURL, attempt: attempt)
            throw error
        }
    }

    static func thumbnail(from source: URL, to output: URL) async throws {
        try Task.checkCancellation()
        let file = try FileHandle(forReadingFrom: source)
        defer { try? file.close() }
        let header = try file.read(upToCount: 65536) ?? Data()
        let matroska = isMatroska(header)
        guard matroska || isISOBaseMedia(header) else { throw PlayerError.invalidVideo }
        guard let helper = Bundle.main.url(forAuxiliaryExecutable: "LocalRemux") else {
            throw PlayerError.missingHelper
        }
        var arguments = ["-nostdin", "-v", "error", "-y", "-ss", "120"]
        if matroska { arguments += ["-f", "matroska"] }
        arguments += ["-i", source.path,
                         "-map", "0:V:0", "-frames:v", "1",
                         "-vf", "scale=720:960:force_original_aspect_ratio=decrease",
                         "-q:v", "3", output.path]
        var status: Int32 = 1
        for position in ["120", "5", "0"] {
            try Task.checkCancellation()
            arguments[5] = position
            status = try await run(helper, arguments: arguments)
            if status == 0, FileManager.default.fileExists(atPath: output.path) { break }
            try? FileManager.default.removeItem(at: output)
        }
        try Task.checkCancellation()
        guard status == 0, FileManager.default.fileExists(atPath: output.path) else {
            throw PlayerError.invalidVideo
        }
    }

    private static func run(_ executable: URL, arguments: [String]) async throws -> Int32 {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        return try await withTaskCancellationHandler {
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
    }
}
