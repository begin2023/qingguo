import AppKit
import Openhongguo
import OSLog

// SDK callbacks, URLSession delegates and the player share one ordered writer.
enum Diagnostics {
    static let directory = URL.libraryDirectory.appending(path: "Logs/果果", directoryHint: .isDirectory)
    private static let queue = DispatchQueue(label: "Guoguo.Diagnostics", qos: .utility)
    private static let session = UUID().uuidString
    private static let fileLimit = 4_000_000
    private static let fileCount = 5

    static func record(_ event: String, attempt: UUID? = nil, _ fields: [String: String] = [:], error: Error? = nil) {
        let now = Date()
        queue.async {
            var entry = fields
            entry["event"] = event
            entry["time"] = now.ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true))
            entry["session"] = session
            entry["attempt"] = attempt?.uuidString
            if let error { describe(error, into: &entry) }
            do {
                var line = try JSONEncoder().encode(entry.mapValues(redact))
                line.append(0x0A)
                try append(line)
            } catch {
                Logger().error("Failed to write diagnostic event \(event): \(error.localizedDescription)")
            }
        }
    }

    private static func describe(_ error: Error, into entry: inout [String: String]) {
        entry["errorType"] = String(reflecting: type(of: error))
        if let sdk = error as? OpenhongguoError {
            entry["sdkCode"] = sdk.code.rawValue
            entry["retryable"] = String(sdk.retryable)
            entry["retryAfterMs"] = String(sdk.retryAfterMs)
            entry["message"] = sdk.message
        } else if let local = error as? PlayerError {
            entry["reason"] = String(describing: local)
        } else if error is DecodingError {
            entry["details"] = String(describing: error)
        }
        var cause: NSError? = error as NSError
        var prefix = ""
        var seen = Set<ObjectIdentifier>()
        while let value = cause, seen.insert(ObjectIdentifier(value)).inserted {
            entry[prefix + "domain"] = value.domain
            entry[prefix + "code"] = String(value.code)
            entry[prefix + "description"] = value.localizedDescription
            entry[prefix + "failureReason"] = value.localizedFailureReason
            entry[prefix + "recovery"] = value.localizedRecoverySuggestion
            entry[prefix + "debug"] = value.userInfo[NSDebugDescriptionErrorKey] as? String
            cause = value.userInfo[NSUnderlyingErrorKey] as? NSError
            prefix += "underlying."
        }
    }

    private static func redact(_ text: String) -> String {
        // Keep SDK endpoint paths and diagnostic wording. Drop URL queries and credentials.
        guard text.contains(":") || text.contains("=") else { return text }
        return text.replacingOccurrences(of: #"(?i)(https?://[^\s?\"'<>]+)\?[^\s\"'<>]*"#, with: "$1?[redacted]", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\b(authorization|cookie|set-cookie)\s*[:=][^\r\n]*"#, with: "$1: [redacted]", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\b([\w-]*token|password|content[_-]?key|decryption[_-]?key|signature)[\"']?\s*[:=]\s*[\"']?[^\s,;\"']+"#, with: "$1=[redacted]", options: .regularExpression)
    }

    private static func file(_ index: Int) -> URL {
        directory.appending(path: index == 0 ? "Guoguo.jsonl" : "Guoguo.\(index).jsonl")
    }

    private static func append(_ data: Data) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let current = file(0)
        if manager.fileExists(atPath: current.path) {
            let size = try current.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            if size + data.count <= fileLimit {
                let handle = try FileHandle(forWritingTo: current)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
                return
            }
            let oldest = file(fileCount - 1)
            if manager.fileExists(atPath: oldest.path) { try manager.removeItem(at: oldest) }
            for index in (0..<(fileCount - 1)).reversed() where manager.fileExists(atPath: file(index).path) {
                try manager.moveItem(at: file(index), to: file(index + 1))
            }
        }
        try data.write(to: current, options: .atomic)
    }

    static func flush() { queue.sync {} }

    @MainActor static func reveal() {
        flush()
        NSWorkspace.shared.activateFileViewerSelecting([file(0)])
    }
}
