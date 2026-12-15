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
                Toggle("显示弹幕", isOn: $enabled).toggleStyle(.switch).labelsHidden().controlSize(.small)
                PlayerPanelCloseButton(action: close)
            }
            Divider()
            HStack {
                Text("字号")
                Spacer()
                Picker("弹幕字号", selection: $fontSize) {
                    Text("小").tag(15)
                    Text("中").tag(19)
                    Text("大").tag(24)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 168)
            }
            HStack {
                Text("显示区域")
                Spacer()
                Picker("弹幕显示区域", selection: $area) {
                    Text("顶部").tag(25)
                    Text("半屏").tag(50)
                    Text("全屏").tag(100)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 168)
            }
            HStack {
                Text("不透明度")
                Spacer()
                Slider(value: $opacity, in: 0.2...1, step: 0.05).controlSize(.small).frame(width: 115)
                Text(opacity, format: .percent.precision(.fractionLength(0))).monospacedDigit().frame(width: 43, alignment: .trailing)
            }
        }
        .frame(width: 258).padding(18).tint(.coral)
        .foregroundStyle(.white)
        .playerPanelSurface(cornerRadius: 16)
        .preferredColorScheme(.dark)
    }
}
