import SwiftUI

struct BrandIcon: View {
    static let image = Bundle.main.url(forResource: "Guoguo", withExtension: "icns").flatMap { NSImage(contentsOf: $0) }
    var body: some View {
        if let icon = Self.image {
            Image(nsImage: icon).resizable().scaledToFit()
        } else {
            Image(systemName: "play.square.fill").resizable().foregroundStyle(Color.coral)
        }
    }
}

extension SectionID {
    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .charts: "chart.bar.fill"
        case .saved: "bookmark.fill"
        case .collections: "rectangle.stack.fill"
        case .recent: "clock.arrow.circlepath"
        case .local: "play.rectangle.fill"
        }
    }
}

struct HoverStyle: ButtonStyle {
    @ViewState private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(hover ? 0.065 : 0), in: RoundedRectangle(cornerRadius: 11))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .onHover { hover = $0 }
            .animation(.easeOut(duration: 0.12), value: hover)
    }
}

struct AppSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 14).frame(height: 34)
            .background(.primary.opacity(configuration.isPressed ? 0.13 : 0.07), in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

extension ButtonStyle where Self == AppSecondaryButtonStyle {
    static var appSecondary: AppSecondaryButtonStyle { AppSecondaryButtonStyle() }
}

struct DestructiveActionButtonStyle: ButtonStyle {
    @ViewState private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 16).frame(height: 36)
            .foregroundStyle(.white)
            .background(
                LinearGradient(
                    colors: [
                        Color(red: 1, green: 0.30, blue: 0.34),
                        Color(red: 0.86, green: 0.11, blue: 0.18)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: Capsule()
            )
            .overlay {
                Capsule().strokeBorder(.white.opacity(hover ? 0.28 : 0.12), lineWidth: 1)
            }
            .shadow(
                color: Color(red: 0.78, green: 0.08, blue: 0.15).opacity(hover ? 0.34 : 0.20),
                radius: hover ? 10 : 6,
                y: hover ? 4 : 2
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .onHover { hover = $0 }
            .animation(.easeOut(duration: 0.12), value: hover)
            .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == DestructiveActionButtonStyle {
    static var destructiveAction: DestructiveActionButtonStyle { DestructiveActionButtonStyle() }
}
