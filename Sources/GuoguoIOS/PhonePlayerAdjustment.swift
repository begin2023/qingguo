import CoreGraphics

enum PhonePlayerAdjustmentKind: Equatable, Sendable {
    case brightness
    case volume
}

enum PhonePlayerGesturePhase: Equatable, Sendable {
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

enum PhonePlayerGestureIntent: Equatable, Sendable {
    case adjust(PhonePlayerAdjustmentKind)
    case seek
}

struct PhonePlayerSeek: Equatable, Sendable {
    let start: Double
    var target: Double
    let duration: Double
    var isActive: Bool

    var delta: Double { target - start }
}

enum PhonePlayerSeekPolicy {
    static let minimumHorizontalTravel: CGFloat = 8
    static let maximumSpan: Double = 300

    static func target(
        start: Double,
        translationX: CGFloat,
        width: CGFloat,
        duration: Double
    ) -> Double {
        guard width > 0, duration > 0 else { return min(max(0, start), max(0, duration)) }
        let span = min(maximumSpan, duration)
        let delta = Double(translationX / width) * span
        return min(duration, max(0, start + delta))
    }
}

enum PhonePlayerZoomPolicy {
    static let minimumScale: CGFloat = 1
    static let maximumScale: CGFloat = 3
    static let resetThreshold: CGFloat = 1.08
    static let fullHUDDuration: Duration = .milliseconds(1_600)

    static func scale(startingAt start: CGFloat, magnification: CGFloat) -> CGFloat {
        guard start.isFinite else { return minimumScale }
        let base = clamped(start)
        guard magnification.isFinite else { return base }
        return clamped(base * magnification)
    }

    static func settledScale(_ scale: CGFloat) -> CGFloat {
        let value = clamped(scale)
        return value <= resetThreshold ? minimumScale : value
    }

    private static func clamped(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return minimumScale }
        return min(maximumScale, max(minimumScale, value))
    }
}

enum PhonePlayerGesturePolicy {
    static let minimumLeadingInset: CGFloat = 28
    static let minimumVerticalTravel: CGFloat = 1
    static let adjustmentHeightFraction: CGFloat = 0.62
    static let minimumAdjustmentSpan: CGFloat = 240

    static func startLocation(location: CGPoint, translation: CGPoint) -> CGPoint {
        CGPoint(x: location.x - translation.x, y: location.y - translation.y)
    }

    static func intent(
        startLocation: CGPoint,
        size: CGSize,
        translation: CGPoint,
        isLandscape: Bool,
        canSeek: Bool
    ) -> PhonePlayerGestureIntent? {
        guard size.width > 0,
              startLocation.x > minimumLeadingInset,
              startLocation.x < size.width else { return nil }
        let horizontal = abs(translation.x)
        let vertical = abs(translation.y)
        if canSeek, horizontal >= PhonePlayerSeekPolicy.minimumHorizontalTravel,
           horizontal > vertical * 1.1 {
            return .seek
        }
        if isLandscape, size.width > size.height,
           vertical >= minimumVerticalTravel, vertical >= horizontal * 0.75 {
            return .adjust(startLocation.x < size.width / 2 ? .brightness : .volume)
        }
        return nil
    }

    static func adjustedValue(initial: Double, translationY: CGFloat, height: CGFloat) -> Double {
        let span = max(minimumAdjustmentSpan, max(0, height) * adjustmentHeightFraction)
        let value = initial - Double(translationY / span)
        return min(1, max(0, value))
    }
}
