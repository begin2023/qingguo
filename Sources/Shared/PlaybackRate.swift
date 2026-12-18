import AVFoundation

enum PlaybackRate: Double, CaseIterable {
    case half = 0.5
    case threeQuarters = 0.75
    case normal = 1
    case oneAndQuarter = 1.25
    case oneAndHalf = 1.5
    case double = 2
    case triple = 3
    case quadruple = 4

    var label: String {
        switch self {
        case .half: "0.5×"
        case .threeQuarters: "0.75×"
        case .normal: "1×"
        case .oneAndQuarter: "1.25×"
        case .oneAndHalf: "1.5×"
        case .double: "2×"
        case .triple: "3×"
        case .quadruple: "4×"
        }
    }

    static func resolve(_ value: Double) -> PlaybackRate {
        allCases.min { abs($0.rawValue - value) < abs($1.rawValue - value) } ?? .normal
    }
}

extension AVPlayer {
    func applyPlaybackRate(_ rate: PlaybackRate) {
        let value = Float(rate.rawValue)
        defaultRate = value
        if timeControlStatus != .paused { self.rate = value }
    }
}
