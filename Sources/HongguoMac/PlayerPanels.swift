import SwiftUI

enum PlayerPanel: Hashable {
    case speed
    case quality
    case episodes
    case danmaku

    var width: CGFloat {
        switch self {
        case .speed, .quality: 100
        case .episodes: 332
        case .danmaku: 294
        }
    }
}

extension View {
    func playerPanelSurface(cornerRadius: CGFloat = 14) -> some View {
        background(Color(red: 0.075, green: 0.08, blue: 0.1), in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(.white.opacity(0.08), lineWidth: 1))
            .shadow(color: .black.opacity(0.4), radius: 16, y: 7)
    }

    func appPanelSurface(scheme: ColorScheme, cornerRadius: CGFloat = 14) -> some View {
        let dark = scheme == .dark
        return background(dark ? Color(red: 0.075, green: 0.08, blue: 0.1) : Color.white,
                          in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08), lineWidth: 1))
            .shadow(color: .black.opacity(dark ? 0.4 : 0.16), radius: 16, y: 7)
    }
}

struct PlayerOptionPanel<Option: Hashable>: View {
    let options: [Option]
    let selection: Option
    let title: (Option) -> String
    let help: (Option) -> String
    let select: (Option) -> Void

    var body: some View {
        VStack(spacing: 3) {
            ForEach(options, id: \.self) { option in
                Button { select(option) } label: {
                    Text(title(option))
                        .font(.system(size: 14, weight: .semibold).monospacedDigit())
                        .frame(width: 88, height: 31)
                        .foregroundStyle(.white)
                        .background(option == selection ? Color.coral : .clear, in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(help(option))
                .accessibilityAddTraits(option == selection ? .isSelected : [])
            }
        }
        .padding(6)
        .playerPanelSurface(cornerRadius: 11)
    }
}

struct PlayerPanelCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
                .frame(width: 26, height: 26).background(.white.opacity(0.12), in: Circle())
        }
        .buttonStyle(.plain)
        .help("关闭面板")
        .accessibilityLabel("关闭面板")
    }
}
