import SwiftUI

struct PlaybackTimeline: View {
    let position: Double
    let duration: Double
    let buffered: [Range<Double>]
    let seek: (Double) -> Void
    @ViewState private var preview: Double?
    @ViewState private var dragging = false

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let span = max(0.001, duration)
            let x = min(width, max(0, (dragging ? preview ?? position : position) / span * width))
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2))
                ForEach(buffered, id: \.self) { range in
                    Capsule().fill(.white.opacity(0.48))
                        .frame(width: (range.upperBound - range.lowerBound) / span * width)
                        .offset(x: range.lowerBound / span * width)
                }
                Capsule().fill(Color.coral).frame(width: x)
            }
            .frame(height: preview == nil ? 4 : 6)
            .overlay(alignment: .leading) {
                Circle().fill(Color.coral).frame(width: 12, height: 12).offset(x: x - 6)
                if let preview {
                    Text(String(format: "%02d:%02d", Int(preview) / 60, Int(preview) % 60))
                        .font(.caption.bold().monospacedDigit()).padding(6).background(.black.opacity(0.82), in: Capsule())
                        .offset(x: min(width - 54, max(0, preview / span * width - 27)), y: -24)
                }
            }
            .frame(height: 20).contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): preview = min(span, max(0, point.x / width * span))
                case .ended: if !dragging { preview = nil }
                }
            }
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                dragging = true
                preview = min(duration, max(0, drag.location.x / width * duration))
            }.onEnded { drag in
                dragging = false
                seek(min(duration, max(0, drag.location.x / width * duration)))
                preview = nil
            })
        }
        .frame(height: 20).disabled(duration <= 0)
        .accessibilityElement().accessibilityLabel("播放进度")
        .accessibilityValue("\(Int(position)) 秒，共 \(Int(duration)) 秒")
        .accessibilityAdjustableAction { direction in
            seek(max(0, min(duration, position + (direction == .increment ? 5 : -5))))
        }
        .help("点击或拖动跳转，灰色为已缓存区间。← / → 跳转 5 秒，按住 ⇧ 跳转 15 秒")
    }
}
