import AVFoundation
import Openhongguo
import SwiftUI
import UIKit

struct PhoneDanmaku: View {
    let player: AVPlayer
    let seriesID: String
    let episodeID: String
    @Environment(Library.self) private var library
    @AppStorage("danmakuEnabled", store: PhoneTestEnvironment.store) private var enabled = true
    @AppStorage("danmakuSize", store: PhoneTestEnvironment.store) private var fontSize = 19
    @AppStorage("danmakuArea", store: PhoneTestEnvironment.store) private var area = 25
    @AppStorage("danmakuOpacity", store: PhoneTestEnvironment.store) private var opacity = 0.9

    var body: some View {
        if enabled && !episodeID.isEmpty {
            PhoneCommentCanvas(player: player, client: library.client, seriesID: seriesID,
                               episodeID: episodeID, fontSize: fontSize, area: area)
                .opacity(opacity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct PhoneCommentCanvas: UIViewRepresentable {
    let player: AVPlayer
    let client: OpenhongguoClient
    let seriesID: String
    let episodeID: String
    let fontSize: Int
    let area: Int

    func makeUIView(context: Context) -> PhoneCommentView {
        let view = PhoneCommentView()
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: PhoneCommentView, context: Context) { view.configure(self) }

    static func dismantleUIView(_ view: PhoneCommentView, coordinator: ()) { view.disconnect() }
}

// The player clock drives every animation, including pauses, seeks and speed
// changes. The periodic observer only adds/removes labels and requests pages.
private final class PhoneCommentView: UIView {
    private struct Cue {
        let text: NSAttributedString
        let frame: CGRect
        let start: Double
        let duration: Double
    }

    private let timeline = AVSynchronizedLayer()
    private var source: PhoneCommentCanvas?
    private var observer: Any?
    private var loading: Task<Void, Never>?
    private var windowIndex = -1
    private var pages: [DanmakuPage] = []
    private var cues: [Cue] = []
    private var visible: [Int: CATextLayer] = [:]

    func configure(_ new: PhoneCommentCanvas) {
        if let source, source.player === new.player, source.seriesID == new.seriesID,
           source.episodeID == new.episodeID {
            self.source = new
            if source.fontSize != new.fontSize || source.area != new.area { setNeedsLayout() }
            if timeline.playerItem !== new.player.currentItem { tick() }
            return
        }
        disconnect()
        source = new
        layer.addSublayer(timeline)
        observer = new.player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 1),
                                                      queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        tick()
    }

    func disconnect() {
        if let observer { source?.player.removeTimeObserver(observer) }
        observer = nil
        loading?.cancel()
        loading = nil
        source = nil
        windowIndex = -1
        pages.removeAll()
        cues.removeAll()
        visible.removeAll()
        timeline.sublayers = nil
        timeline.playerItem = nil
        timeline.removeFromSuperlayer()
    }

    private func tick() {
        guard let source else { return }
        let item = source.player.currentItem
        if timeline.playerItem !== item {
            timeline.playerItem = item
            timeline.sublayers = nil
            visible.removeAll()
        }
        guard let item else { return }
        let seconds = item.currentTime().seconds
        guard seconds.isFinite, seconds >= 0 else { return }
        updateVisible(at: seconds)
        let index = Int(seconds / 10)
        guard windowIndex != index else { return }
        windowIndex = index
        loading?.cancel()
        loading = Task { [weak self] in
            await self?.load(source, position: index * 10_000)
        }
    }

    private func load(_ source: PhoneCommentCanvas, position: Int) async {
        guard !Task.isCancelled else { return }
        let start = max(0, position - 30_000)
        let end = position + 20_000
        if let first = pages.first, let last = pages.last,
           start + 1 < first.startMs || start > last.endMs + 1 {
            pages.removeAll()
            setNeedsLayout()
        }
        if let first = pages.first, first.endMs < start - 30_000 {
            pages.removeAll { $0.endMs < start - 30_000 }
            setNeedsLayout()
        }
        do {
            while !Task.isCancelled {
                var options = DanmakuOptions(startMs: start)
                if let last = pages.last {
                    guard last.endMs < end, last.hasMore, !last.cursor.isEmpty else { break }
                    options = DanmakuOptions(cursor: last.cursor)
                }
                var page = try await source.client.listDanmaku(source.seriesID, episodeId: source.episodeID,
                                                               options: options)
                try Task.checkCancellation()
                if let last = pages.last, page.endMs <= last.endMs || page.cursor == last.cursor { break }
                // An empty time range can still have a continuation cursor.
                for i in page.items.indices {
                    let text = DanmakuText.expand(page.items[i].text).trimmingCharacters(in: .whitespacesAndNewlines)
                    page.items[i].text = String(text.prefix(80))
                }
                pages.append(page)
                setNeedsLayout()
            }
        } catch {
            if !Task.isCancelled { Diagnostics.record("phone.danmaku.failed", error: error) }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let source, bounds.width > 0, bounds.height > 0 else { return }
        let font = UIFont.systemFont(ofSize: CGFloat(source.fontSize), weight: .semibold)
        let rowHeight = ceil(font.lineHeight) + 8
        let top = safeAreaInsets.top + 8
        let height = max(0, bounds.height - top - safeAreaInsets.bottom)
        let rows = max(1, Int(height * CGFloat(source.area) / 100 / rowHeight))
        let speed = max(84, bounds.width / 7)
        var available = Array(repeating: 0.0, count: rows)
        var ids = Set<String>()
        cues.removeAll(keepingCapacity: true)
        for page in pages {
            for comment in page.items {
                guard !comment.text.isEmpty, comment.offsetMs >= 0,
                      comment.id.isEmpty || ids.insert(comment.id).inserted else { continue }
                let start = Double(comment.offsetMs) / 1000
                guard let row = available.indices.min(by: { available[$0] < available[$1] }),
                      available[row] <= start else { continue }
                let text = NSAttributedString(string: comment.text, attributes: [.font: font, .foregroundColor: UIColor.white])
                let width = ceil(text.size().width) + 6
                let frame = CGRect(x: bounds.width, y: top + rowHeight * CGFloat(row), width: width, height: rowHeight)
                cues.append(Cue(text: text, frame: frame, start: start, duration: (bounds.width + width) / speed))
                available[row] = start + (width + 32) / speed
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        timeline.frame = bounds
        timeline.sublayers = nil
        visible.removeAll()
        if let seconds = timeline.playerItem?.currentTime().seconds, seconds.isFinite {
            updateVisible(at: seconds)
        }
        CATransaction.commit()
    }

    private func updateVisible(at seconds: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (index, cue) in cues.enumerated() {
            guard cue.start <= seconds + 3, cue.start + cue.duration >= seconds - 1 else {
                visible.removeValue(forKey: index)?.removeFromSuperlayer()
                continue
            }
            guard visible[index] == nil else { continue }
            let label = CATextLayer()
            label.contentsScale = traitCollection.displayScale
            label.string = cue.text
            label.frame = cue.frame
            label.shadowColor = UIColor.black.cgColor
            label.shadowOffset = CGSize(width: 0, height: 1)
            label.shadowOpacity = 1
            label.shadowRadius = 1.5
            let scroll = CABasicAnimation(keyPath: "position.x")
            scroll.fromValue = cue.frame.midX
            scroll.toValue = -cue.frame.width / 2
            scroll.beginTime = max(AVCoreAnimationBeginTimeAtZero, cue.start)
            scroll.duration = cue.duration
            scroll.timingFunction = CAMediaTimingFunction(name: .linear)
            scroll.isRemovedOnCompletion = false
            timeline.addSublayer(label)
            label.add(scroll, forKey: "scroll")
            visible[index] = label
        }
    }
}
