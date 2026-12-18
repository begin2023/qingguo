import Foundation
import Openhongguo

enum PlayerError: LocalizedError, Equatable {
    case unavailable, missingHelper, invalidVideo, diskLimit, timeout, stalled
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .unavailable: "本集暂无兼容的播放地址"
        case .missingHelper: "缺少播放组件，请重新安装果果"
        case .invalidVideo: "视频加载失败，请重试或切换分集"
        case .diskLimit: "本集超过播放临时文件上限，请降低清晰度或在设置中提高上限"
        case .timeout: "准备播放超时，请检查网络后重试"
        case .stalled: "视频缓冲超时，请重试或降低清晰度"
        case .http(let code): "视频服务器返回 HTTP \(code)，请重新获取播放地址"
        }
    }
}

struct Movie: Sendable {
    let url: URL
    let definition: String

    func removeTemporaryFile(attempt: UUID) {
        if url.isFileURL { Media.remove(url, attempt: attempt) }
    }
}

extension Openhongguo.Stream {
    var resolution: Int {
        Int(definition.prefix(while: \.isNumber)) ?? min(width, height)
    }
}

extension Playback {
    var compatible: [Openhongguo.Stream] {
        streams.filter { !$0.dash && !$0.url.isEmpty && !($0.hls && (protected || $0.protected)) }
    }

    func preferredStream(_ quality: Int) -> Openhongguo.Stream? {
        let candidates = compatible.sorted { $0.resolution > $1.resolution }
        if quality <= 0 { return candidates.first }
        return candidates.first { $0.resolution <= quality } ?? candidates.last
    }
}

actor Media {
    static let shared = Media()
    static let cache = URL.cachesDirectory.appending(path: "HongguoMac/Playback", directoryHint: .isDirectory)
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    static func remove(_ url: URL, attempt: UUID) {
        do { try FileManager.default.removeItem(at: url) }
        catch CocoaError.fileNoSuchFile { }
        catch { Diagnostics.record("cache.remove.failed", attempt: attempt, error: error) }
    }

    func usage() -> Int {
        let files = try? FileManager.default.contentsOfDirectory(at: Self.cache, includingPropertiesForKeys: [.fileSizeKey])
        return files?.reduce(0) { size, file in
            size + ((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        } ?? 0
    }

    // Wait for the previous transfer and its helper to release their disk space.
    func load(_ result: PlaybackResult, quality: Int, budget: Int, attempt: UUID, prefetch: Bool = false,
              progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Movie {
        if busy { await withCheckedContinuation { waiters.append($0) } }
        busy = true
        defer {
            if waiters.isEmpty { busy = false }
            else { waiters.removeFirst().resume() }
        }
        try Task.checkCancellation()
        guard let stream = result.playback.preferredStream(quality) else { throw PlayerError.unavailable }
        let urls = [stream.url, stream.backupUrl].compactMap { value -> URL? in
            guard let url = URL(string: value), ["http", "https"].contains(url.scheme) else { return nil }
            return url
        }
        guard let first = urls.first else { throw PlayerError.unavailable }
        let definition = stream.definition.isEmpty ? "\(stream.resolution)p" : stream.definition
        Diagnostics.record("stream.selected", attempt: attempt, ["definition": definition, "width": String(stream.width),
            "height": String(stream.height), "bytes": String(stream.size), "sources": String(urls.count)])
        let requiresPreparation = result.playback.protected || stream.protected
        if !requiresPreparation && (!prefetch || stream.hls) {
            return Movie(url: first, definition: definition)
        }
        if requiresPreparation, let error = result.contentKeyError { throw error }
        let directory = Self.cache
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        // The currently playing file must stay readable while we prepare its successor.
        let budget = budget - usage()
        guard budget > 0, stream.size < budget else { throw PlayerError.diskLimit }
        if prefetch && requiresPreparation && stream.size > budget / 2 {
            throw PlayerError.diskLimit
        }
        let input = directory.appending(path: UUID().uuidString + ".part")
        let output = directory.appending(path: UUID().uuidString + ".mp4")
        defer { Self.remove(input, attempt: attempt) }
        for (index, url) in urls.enumerated() {
            do {
                try Task.checkCancellation()
                Diagnostics.record("download.start", attempt: attempt, ["source": String(index), "host": url.host ?? ""])
                let size = try await downloadVideo(from: url, to: input, budget: budget, expected: stream.size, attempt: attempt, progress: progress)
                guard size < budget else { throw PlayerError.diskLimit }
                try Task.checkCancellation()
                if requiresPreparation {
                    guard let key = result.contentKey?.key, !key.isEmpty else { throw PlayerError.unavailable }
                    try await MediaPreparation.prepare(input: input, output: output, key: key, remaining: budget - size, attempt: attempt)
                } else {
                    try manager.moveItem(at: input, to: output)
                }
                try Task.checkCancellation()
                return Movie(url: output, definition: definition)
            } catch {
                Diagnostics.record("stream.failed", attempt: attempt, ["source": String(index)], error: error)
                if manager.fileExists(atPath: output.path) { try manager.removeItem(at: output) }
                try Task.checkCancellation()
                if url == urls.last || error as? PlayerError == .diskLimit { throw error }
            }
        }
        throw PlayerError.invalidVideo
    }
}
