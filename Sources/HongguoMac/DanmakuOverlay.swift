import AVFoundation
import Openhongguo
import SwiftUI

struct DanmakuOverlay: View {
    let item: AVPlayerItem
    let seriesID: String
    let episodeID: String
    let attempt: UUID
    let seconds: Double
    @Environment(Library.self) private var library
    @AppStorage("danmakuSize") private var fontSize = 19
    @AppStorage("danmakuArea") private var area = 25
    @AppStorage("danmakuOpacity") private var opacity = 0.9
    @ViewState private var pages: [DanmakuPage] = []
    @ViewState private var failure = false
    @ViewState private var retry = 0
    @ViewState private var empty = false
    @ViewState private var notifiedEmpty = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            DanmakuCanvas(item: item, pages: pages, second: Int(seconds), fontSize: fontSize, area: area)
                .opacity(opacity).clipped().allowsHitTesting(false).accessibilityHidden(true)
            if failure || empty {
                HStack(spacing: 12) {
                    Text(failure ? "弹幕加载失败" : "这段暂无弹幕")
                    if failure {
                        Button("重试") { retry += 1 }.foregroundStyle(.white).underline().help("重新加载弹幕")
                    }
                }.font(.callout).padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.black.opacity(0.82), in: Capsule()).padding(16)
            }
        }
        .task(id: [Int(seconds) / 10, retry]) { await load() }
    }

    // Each page covers a time interval, even if its list is empty. Keep only nearby pages.
    private func load() async {
        guard !Task.isCancelled else { return }
        let position = Int(seconds / 10) * 10_000
        let start = max(0, position - 15_000)
        let end = position + 20_000
        failure = false
        empty = false
        if let first = pages.first, let last = pages.last,
           start + 1 < first.startMs || start > last.endMs + 1 {
            pages.removeAll()
        }
        pages.removeAll { $0.endMs < start - 30_000 }
        do {
            while !Task.isCancelled {
                var options = DanmakuOptions(startMs: start)
                if let last = pages.last {
                    guard last.endMs < end, last.hasMore, !last.cursor.isEmpty else { break }
                    options = DanmakuOptions(cursor: last.cursor)
                }
                var page = try await library.client.listDanmaku(seriesID, episodeId: episodeID, options: options)
                try Task.checkCancellation()
                Diagnostics.record("danmaku.page", attempt: attempt, ["episode": episodeID,
                    "startMs": String(page.startMs), "endMs": String(page.endMs), "count": String(page.items.count),
                    "total": String(page.total), "hasMore": String(page.hasMore)])
                if let last = pages.last, page.endMs <= last.endMs || page.cursor == last.cursor { break }
                for index in page.items.indices {
                    let text = DanmakuText.expand(page.items[index].text)
                    page.items[index].text = String(text.prefix(80))
                }
                pages.append(page)
            }
            if !notifiedEmpty && pages.allSatisfy({ $0.items.isEmpty }) {
                notifiedEmpty = true
                empty = true
                try await Task.sleep(for: .seconds(2))
                empty = false
            }
        } catch {
            guard !Task.isCancelled else { return }
            Diagnostics.record("danmaku.failed", attempt: attempt, ["episode": episodeID, "seconds": String(seconds)], error: error)
            failure = true
        }
    }
}

private struct DanmakuCanvas: NSViewRepresentable {
    let item: AVPlayerItem
    let pages: [DanmakuPage]
    let second: Int
    let fontSize: Int
    let area: Int

    func makeNSView(context: Context) -> CommentView {
        let view = CommentView()
        view.wantsLayer = true
        view.timeline.playerItem = item
        view.layer?.addSublayer(view.timeline)
        return view
    }

    func updateNSView(_ view: CommentView, context: Context) {
        if view.pages != pages || view.fontSize != fontSize || view.area != area {
            view.pages = pages
            view.fontSize = fontSize
            view.area = area
            view.needsLayout = true
        }
        if view.second != second {
            view.second = second
            view.updateVisibleLayers()
        }
    }

    static func dismantleNSView(_ view: CommentView, coordinator: ()) {
        view.timeline.playerItem = nil
        view.timeline.removeFromSuperlayer()
    }
}

// Core Animation follows the AVPlayerItem clock through pause, buffering, seeks and replay.
private final class CommentView: NSView {
    let timeline = AVSynchronizedLayer()
    var pages: [DanmakuPage] = []
    var second = 0
    var fontSize = 19
    var area = 25
    private struct Cue {
        let text: NSAttributedString
        let frame: CGRect
        let start: Double
        let duration: Double
    }
    private var cues: [Cue] = []
    private var visible: [Int: CATextLayer] = [:]
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let font = NSFont.systemFont(ofSize: CGFloat(fontSize), weight: .semibold)
        let rowHeight = CGFloat(fontSize) + 12
        let rows = max(1, Int((bounds.height * CGFloat(area) / 100 - 14) / rowHeight))
        let speed = max(100, bounds.width / 7)
        var available = Array(repeating: 0.0, count: rows)
        var ids = Set<String>()
        cues.removeAll(keepingCapacity: true)
        for page in pages {
            for comment in page.items {
                guard comment.id.isEmpty || ids.insert(comment.id).inserted else { continue }
                let start = Double(comment.offsetMs) / 1000
                guard let row = available.indices.min(by: { available[$0] < available[$1] }), available[row] <= start else { continue }
                let text = NSAttributedString(string: comment.text, attributes: [.font: font, .foregroundColor: NSColor.white])
                let width = ceil(text.size().width) + 6
                let y = 14 + rowHeight * CGFloat(row)
                let frame = CGRect(x: bounds.width, y: y, width: width, height: rowHeight)
                cues.append(Cue(text: text, frame: frame, start: start, duration: (bounds.width + width) / speed))
                // Equal velocity keeps a fixed gap between comments sharing a row.
                available[row] = start + (width + 38) / speed
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        timeline.frame = bounds
        timeline.sublayers = nil
        visible.removeAll()
        updateVisibleLayers()
        CATransaction.commit()
    }

    func updateVisibleLayers() {
        let time = Double(second)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (index, cue) in cues.enumerated() {
            guard cue.start <= time + 3, cue.start + cue.duration >= time - 1 else {
                visible.removeValue(forKey: index)?.removeFromSuperlayer()
                continue
            }
            guard visible[index] == nil else { continue }
            let label = CATextLayer()
            label.contentsScale = window?.backingScaleFactor ?? 2
            label.string = cue.text
            label.frame = cue.frame
            label.shadowColor = NSColor.black.cgColor
            label.shadowOffset = CGSize(width: 0, height: 1)
            label.shadowRadius = 1.5
            label.shadowOpacity = 1
            let movement = CABasicAnimation(keyPath: "position.x")
            movement.fromValue = cue.frame.midX
            movement.toValue = -cue.frame.width / 2
            movement.beginTime = max(AVCoreAnimationBeginTimeAtZero, cue.start)
            movement.duration = cue.duration
            movement.timingFunction = CAMediaTimingFunction(name: .linear)
            movement.isRemovedOnCompletion = false
            timeline.addSublayer(label)
            label.add(movement, forKey: "scroll")
            visible[index] = label
        }
    }
}
