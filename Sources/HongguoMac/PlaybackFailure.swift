import SwiftUI
import Openhongguo

struct PlaybackFailure: View {
    let message: String
    let attempt: UUID
    let retry: () -> Void
    let lowerQuality: Int?
    let switchQuality: (Int) -> Void
    let episodes: [Episode]
    let current: Episode?
    let progress: ProgressRecord?
    let select: (Episode) -> Void
    @ViewState private var presented = false
    @ViewState private var copied = false
    @FocusState private var retryFocused: Bool

    static func message(for error: Error) -> String {
        if let error = error as? PlayerError { return error.localizedDescription }
        if let sdk = error as? OpenhongguoError {
            switch sdk.code {
            case .transport: return "暂时无法连接红果，请检查网络后重试"
            case .rateLimited:
                if sdk.retryAfterMs > 0 { return "请求过于频繁，请在 \(Int(ceil(Double(sdk.retryAfterMs) / 1000))) 秒后重试" }
                return "请求过于频繁，请稍后重试"
            case .anonymousLimited, .authenticationRequired: return "当前访问权限受限，请尝试其他分集"
            case .contentUnavailable, .drmProtected: return "本集暂时无法播放，请尝试其他分集"
            default: return "红果暂时无法提供视频，请稍后重试"
            }
        }
        if let network = error as? URLError {
            return network.code == .timedOut ? "连接超时，请重试或切换清晰度" : "视频连接失败，请检查网络后重试"
        }
        if (error as? CocoaError)?.code == .fileWriteOutOfSpace { return "磁盘空间不足，请清理后重试" }
        return "视频加载中断，请重新播放或切换清晰度"
    }

    var body: some View {
        ZStack {
            RadialGradient(colors: [Color.coral.opacity(0.11), .clear], center: .center, startRadius: 5, endRadius: 275)
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.circle").font(.system(size: 33)).foregroundStyle(Color.coral)
                Text(current == nil ? "选集加载失败" : "播放失败").font(.title2.bold())
                Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack(spacing: 12) {
                    Button(action: retry) {
                        Label(current == nil ? "重新加载" : "重新播放", systemImage: "arrow.clockwise")
                            .padding(.horizontal, 18).frame(height: 38).background(Color.coral, in: Capsule())
                    }.keyboardShortcut(.defaultAction).focused($retryFocused)
                        .help("重新获取播放信息并尝试续播")
                    if let lowerQuality {
                        Button { switchQuality(lowerQuality) } label: {
                            Text("切换到 \(String(lowerQuality))p").padding(.horizontal, 16).frame(height: 38)
                                .background(.white.opacity(0.12), in: Capsule())
                        }.help("降低首选清晰度并重新播放")
                    }
                    if !episodes.isEmpty {
                        EpisodeMenu(episodes: episodes, current: current, progress: progress, select: select, presented: $presented)
                    }
                }.font(.headline).padding(.vertical, 7)
                HStack(spacing: 16) {
                    Button {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(attempt.uuidString, forType: .string)
                    } label: {
                        Label(copied ? "已复制编号" : "编号 \(attempt.uuidString.prefix(8))", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }.help("复制完整播放编号，在诊断日志中搜索")
                    Button("查看日志", action: Diagnostics.reveal).help("在访达中显示诊断日志")
                }.font(.caption).foregroundStyle(.secondary)
            }.buttonStyle(HoverStyle()).padding(24)
        }
        .onAppear { retryFocused = true }
    }
}
