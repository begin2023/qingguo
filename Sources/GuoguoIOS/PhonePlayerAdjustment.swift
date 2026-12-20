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
    case moveVideo
}

struct PhonePlayerSeek: Equatable, Sendable {
    let start: Double
    var target: Double
    let duration: Double
    var isActive: Bool

    var delta: Double { target - start }
}

enum PhonePlaybackScenePhase: Equatable, Sendable {
    case active
    case inactive
    case background
}

struct PhonePlaybackInterruption: Equatable, Sendable {
    private var wantsPlayback = false
    private var resumesAfterInterruption = false

    mutating func observePlayback(_ wantsPlayback: Bool, whileActive: Bool) {
        guard whileActive else { return }
        self.wantsPlayback = wantsPlayback
        if wantsPlayback { resumesAfterInterruption = false }
    }

    mutating func sceneChanged(to phase: PhonePlaybackScenePhase) -> Bool {
        switch phase {
        case .inactive:
            resumesAfterInterruption = wantsPlayback
            return false
        case .background:
            resumesAfterInterruption = wantsPlayback
            return false
        case .active:
            defer { resumesAfterInterruption = false }
            return resumesAfterInterruption
        }
    }

    mutating func reset() {
        wantsPlayback = false
        resumesAfterInterruption = false
    }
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

struct PhonePlayerZoom: Equatable, Sendable {
    var scale: CGFloat = PhonePlayerZoomPolicy.minimumScale
    var offset: CGSize = .zero

    var isZoomed: Bool { scale > PhonePlayerZoomPolicy.minimumScale }

    var settled: Self {
        PhonePlayerZoomPolicy.settledScale(scale) == 1 ? Self() : self
    }

    func pinched(
        by magnification: CGFloat, from start: CGPoint, to current: CGPoint,
        viewport: CGSize, video: CGSize
    ) -> Self {
        let next = PhonePlayerZoomPolicy.scale(startingAt: scale, magnification: magnification)
        let ratio = next / scale
        let center = CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        let position = CGSize(
            width: current.x - center.x - (start.x - center.x - offset.width) * ratio,
            height: current.y - center.y - (start.y - center.y - offset.height) * ratio
        )
        return Self(scale: next, offset: position).bounded(viewport: viewport, video: video)
    }

    func moved(by translation: CGPoint, viewport: CGSize, video: CGSize) -> Self {
        let position = CGSize(width: offset.width + translation.x, height: offset.height + translation.y)
        return Self(scale: scale, offset: position).bounded(viewport: viewport, video: video)
    }

    func bounded(viewport: CGSize, video: CGSize) -> Self {
        guard isZoomed, viewport.width > 0, viewport.height > 0,
              video.width > 0, video.height > 0, video.width.isFinite, video.height.isFinite else {
            return Self(scale: scale)
        }
        let fit = min(viewport.width / video.width, viewport.height / video.height)
        func clamp(_ position: CGFloat, content: CGFloat, available: CGFloat) -> CGFloat {
            let limit = max(0, (content * fit * scale - available) / 2)
            return position.isFinite ? min(limit, max(-limit, position)) : 0
        }
        return Self(scale: scale, offset: CGSize(
            width: clamp(offset.width, content: video.width, available: viewport.width),
            height: clamp(offset.height, content: video.height, available: viewport.height)
        ))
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
        canSeek: Bool,
        zoomed: Bool = false
    ) -> PhonePlayerGestureIntent? {
        if zoomed { return .moveVideo }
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
