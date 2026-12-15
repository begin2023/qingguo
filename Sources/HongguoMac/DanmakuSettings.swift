import SwiftUI

struct DanmakuSettings: View {
    let close: () -> Void
    @AppStorage("danmakuEnabled") private var enabled = true
    @AppStorage("danmakuSize") private var fontSize = 19
    @AppStorage("danmakuArea") private var area = 25
    @AppStorage("danmakuOpacity") private var opacity = 0.9

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack {
                Text("弹幕设置").font(.system(size: 16, weight: .bold))
                Spacer()
                AppSwitch(isOn: $enabled, label: "显示弹幕")
                PlayerPanelCloseButton(action: close)
            }
            Divider()
            HStack {
                Text("字号")
                Spacer()
                AppSegmentedControl(
                    options: [15, 19, 24],
                    selection: fontSize,
                    title: { size in
                        switch size {
                        case 15: "小"
                        case 19: "中"
                        default: "大"
                        }
                    },
                    itemWidth: 52,
                    height: 29
                ) { fontSize = $0 }
            }
            HStack {
                Text("显示区域")
                Spacer()
                AppSegmentedControl(
                    options: [25, 50, 100],
                    selection: area,
                    title: { value in
                        switch value {
                        case 25: "顶部"
                        case 50: "半屏"
                        default: "全屏"
                        }
                    },
                    itemWidth: 52,
                    height: 29
                ) { area = $0 }
            }
            HStack {
                Text("不透明度")
                Spacer()
                AppSlider(label: "弹幕不透明度", value: $opacity, in: 0.2...1, step: 0.05).frame(width: 115)
                Text(opacity, format: .percent.precision(.fractionLength(0))).monospacedDigit().frame(width: 43, alignment: .trailing)
            }
        }
        .frame(width: 258).padding(18).tint(.coral)
        .foregroundStyle(.white)
        .playerPanelSurface(cornerRadius: 16)
        .preferredColorScheme(.dark)
    }
}
