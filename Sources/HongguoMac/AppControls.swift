import SwiftUI

struct AppSwitch: View {
    @Binding var isOn: Bool
    let label: String

    var body: some View {
        Button {
            withAnimation(.easeOut(duration: 0.16)) { isOn.toggle() }
        } label: {
            Capsule()
                .fill(isOn ? Color.coral : Color.primary.opacity(0.16))
                .frame(width: 36, height: 20)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle().fill(.white).frame(width: 16, height: 16).padding(2)
                        .shadow(color: .black.opacity(0.22), radius: 1, y: 1)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "开启" : "关闭")
        .accessibilityRepresentation {
            Toggle(label, isOn: $isOn).labelsHidden()
        }
    }
}

struct AppSegmentedControl<Option: Hashable>: View {
    let options: [Option]
    let selection: Option
    let title: (Option) -> String
    var itemWidth: CGFloat = 52
    var height: CGFloat = 29
    let select: (Option) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                Button { select(option) } label: {
                    Text(title(option))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .frame(width: itemWidth, height: height)
                        .foregroundStyle(option == selection ? Color.white : .primary)
                        .background(option == selection ? Color.coral : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(option == selection ? .isSelected : [])
            }
        }
        .padding(3)
        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct AppSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double?

    init(label: String, value: Binding<Double>, in range: ClosedRange<Double>, step: Double? = nil) {
        self.label = label
        self._value = value
        self.range = range
        self.step = step
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let usable = max(1, width - 14)
            let fraction = min(1, max(0, (value - range.lowerBound) / (range.upperBound - range.lowerBound)))
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.14)).frame(width: usable, height: 4).offset(x: 7)
                Capsule().fill(Color.coral).frame(width: usable * fraction, height: 4).offset(x: 7)
                Circle().fill(.white).frame(width: 14, height: 14)
                    .shadow(color: .black.opacity(0.24), radius: 2, y: 1)
                    .offset(x: usable * fraction)
            }
            .frame(width: width, height: proxy.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                update(at: gesture.location.x, width: width)
            })
        }
        .frame(height: 18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(String(format: "%.0f%%", fraction * 100))
        .accessibilityAdjustableAction { direction in
            let increment = step ?? (range.upperBound - range.lowerBound) / 10
            switch direction {
            case .increment: value = min(range.upperBound, value + increment)
            case .decrement: value = max(range.lowerBound, value - increment)
            @unknown default: break
            }
        }
    }

    private var fraction: Double {
        min(1, max(0, (value - range.lowerBound) / (range.upperBound - range.lowerBound)))
    }

    private func update(at x: CGFloat, width: CGFloat) {
        let usable = max(1, width - 14)
        let fraction = min(1, max(0, (x - 7) / usable))
        var next = range.lowerBound + Double(fraction) * (range.upperBound - range.lowerBound)
        if let step, step > 0 { next = (next / step).rounded() * step }
        value = min(range.upperBound, max(range.lowerBound, next))
    }
}
