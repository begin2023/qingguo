import AVFoundation
import Foundation
import Openhongguo

// Opt-in live check. Don't expose titles, playback URLs or SDK secrets.
@main enum PlaybackProbe {
    @MainActor static func main() async {
        var stage = "SDK"
        do {
            let client = try OpenhongguoClient.create()
            stage = "榜单"
            let catalog = Catalog()
            await catalog.load(.chart(.hot), from: client)
            guard let drama = catalog.items.first else { throw PlayerError.unavailable }
            stage = "iPhone 选集、取址和播放准备"
            let suite = "PlaybackProbe." + UUID().uuidString
            guard let defaults = UserDefaults(suiteName: suite) else { throw PlayerError.unavailable }
            defer { defaults.removePersistentDomain(forName: suite) }
            let library = Library(client: client, defaults: defaults)
            let session = PhonePlayback(drama: drama, library: library)
            defer { session.stop() }
            session.player.isMuted = true
            try await session.play(quality: 720, diskMB: Limits.disk, rate: .normal)
            guard let movie = session.movie, let item = session.player.currentItem else { throw PlayerError.unavailable }
            stage = "解码"
            let frame = try await AVAssetImageGenerator(asset: item.asset).image(at: .zero).image
            stage = "AVPlayer"
            let player = session.player
            for _ in 0..<200 {
                if item.status == .failed { break }
                if player.currentTime().seconds >= 1 {
                    session.setActive(false)
                    guard player.timeControlStatus == .paused, (library.progress(drama)?.seconds ?? 0) >= 1 else {
                        throw PlayerError.stalled
                    }
                    session.stop()
                    guard !movie.url.isFileURL || !FileManager.default.fileExists(atPath: movie.url.path) else {
                        throw PlayerError.invalidVideo
                    }
                    print("AVPlayer 播放通过，首帧 \(frame.width)×\(frame.height)，本地临时文件 \(movie.url.isFileURL)")
                    return
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw item.error ?? PlayerError.stalled
        } catch {
            let reason = (error as? OpenhongguoError)?.code.rawValue ?? String((error as NSError).code)
            print("\(stage) 检查失败，错误类型 \(type(of: error))，代码 \(reason)")
            exit(1)
        }
    }
}
