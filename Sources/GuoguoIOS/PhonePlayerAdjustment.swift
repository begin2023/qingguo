import CoreGraphics

enum PhonePlayerAdjustmentKind: Equatable, Sendable {
    case brightness
    case volume
}

enum PhonePlayerAdjustmentPhase: Equatable, Sendable {
    case began
    case changed
    case ended
    case cancelled
}

struct PhonePlayerAdjustment: Equatable, Sendable {
    let kind: PhonePlayerAdjustmentKind
    var value: Double
    var isActive: Bool
}

enum PhonePlayerGesturePolicy {
    static let minimumLeadingInset: CGFloat = 28
    static let minimumVerticalTravel: CGFloat = 1
    static let adjustmentHeightFraction: CGFloat = 0.62
    static let minimumAdjustmentSpan: CGFloat = 240

    static func startLocation(location: CGPoint, translation: CGPoint) -> CGPoint {
        CGPoint(x: location.x - translation.x, y: location.y - translation.y)
    }

    static func kind(
        startLocation: CGPoint,
        size: CGSize,
        translation: CGPoint,
        isLandscape: Bool
    ) -> PhonePlayerAdjustmentKind? {
        guard isLandscape,
              size.width > size.height,
              size.width > 0,
              startLocation.x > minimumLeadingInset,
              startLocation.x < size.width,
              abs(translation.y) >= minimumVerticalTravel,
              abs(translation.y) >= abs(translation.x) * 0.75 else { return nil }
        return startLocation.x < size.width / 2 ? .brightness : .volume
    }

    static func adjustedValue(initial: Double, translationY: CGFloat, height: CGFloat) -> Double {
        let span = max(minimumAdjustmentSpan, max(0, height) * adjustmentHeightFraction)
        let value = initial - Double(translationY / span)
        return min(1, max(0, value))
    }
}
