import SwiftUI

enum Limits {
    static let mb = 1_000_000
    static let memory = 32
    static let disk = 512
    static let quality = 0
}

enum CoverMemoryBudget {
    static func split(totalMB: Int) -> (poster: Int, local: Int) {
        let total = max(0, min(128, totalMB))
        let local = min(16, total / 4)
        return (total - local, local)
    }
}

enum Appearance: String, CaseIterable {
    case system = "跟随系统", light = "浅色", dark = "深色"

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
