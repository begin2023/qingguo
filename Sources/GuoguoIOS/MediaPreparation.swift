import Foundation

// The caller runs on the Media actor, never the UI thread. The synchronous
// callback stays on the same Swift task, including during FFmpeg reads.
enum MediaPreparation {
    static func prepare(input: URL, output: URL, key: String, remaining: Int, attempt: UUID) async throws {
        try Task.checkCancellation()
        guard remaining > 0 else { throw PlayerError.diskLimit }
        let status = guoguo_prepare_mp4(input.path, output.path, key, Int64(remaining),
                                        { _ in Task.isCancelled ? 1 : 0 }, nil)
        Diagnostics.record("media.prepare", attempt: attempt, ["status": String(status)])
        switch Int(status) {
        case GG_MEDIA_OK: return
        case GG_MEDIA_CANCELLED: throw CancellationError()
        case GG_MEDIA_DISK_LIMIT: throw PlayerError.diskLimit
        default: throw PlayerError.invalidVideo
        }
    }
}
