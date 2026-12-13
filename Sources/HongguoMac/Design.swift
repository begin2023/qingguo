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
