import CoreGraphics
import Testing

#if os(iOS)
struct PhonePlayerAdjustmentTests {
    @Test func leftAndRightSidesAreSelectedFromGestureStart() {
        let size = CGSize(width: 956, height: 440)
        let upward = CGPoint(x: 4, y: -120)
        #expect(PhonePlayerGesturePolicy.intent(
            startLocation: CGPoint(x: 160, y: 220), size: size,
            translation: upward, isLandscape: true, canSeek: true
        ) == .adjust(.brightness))
        #expect(PhonePlayerGesturePolicy.intent(
            startLocation: CGPoint(x: 800, y: 220), size: size,
            translation: upward, isLandscape: true, canSeek: true
        ) == .adjust(.volume))

        let crossedCenter = PhonePlayerGesturePolicy.startLocation(
            location: CGPoint(x: 500, y: 220), translation: CGPoint(x: 160, y: -120)
        )
        #expect(crossedCenter.x == 340)
        #expect(PhonePlayerGesturePolicy.intent(
            startLocation: crossedCenter, size: size,
            translation: upward, isLandscape: true, canSeek: true
        ) == .adjust(.brightness))
    }

    @Test func horizontalSwipesSeekInPortraitAndLandscape() {
        let size = CGSize(width: 956, height: 440)
        #expect(PhonePlayerGesturePolicy.intent(
            startLocation: CGPoint(x: 160, y: 220), size: size,
            translation: CGPoint(x: 100, y: 0), isLandscape: true, canSeek: true
        ) == .seek)
        #expect(PhonePlayerGesturePolicy.intent(
            startLocation: CGPoint(x: 220, y: 478), size: CGSize(width: 440, height: 956),
            translation: CGPoint(x: -100, y: 0), isLandscape: false, canSeek: true
        ) == .seek)
        #expect(PhonePlayerGesturePolicy.intent(
            startLocation: CGPoint(x: 160, y: 220), size: size,
            translation: CGPoint(x: 100, y: -40), isLandscape: true, canSeek: true
        ) == .seek)
    }

    @Test func diagonalGestureWithVerticalIntentIsAccepted() {
        let size = CGSize(width: 956, height: 440)
        #expect(PhonePlayerGesturePolicy.intent(
            startLocation: CGPoint(x: 160, y: 220), size: size,
            translation: CGPoint(x: 40, y: -100), isLandscape: true, canSeek: true
        ) == .adjust(.brightness))
    }

    @Test func disabledPortraitVerticalAndEdgeGesturesAreRejected() {
        let landscape = CGSize(width: 956, height: 440)
        let portrait = CGSize(width: 440, height: 956)
        let vertical = CGPoint(x: 20, y: -80)
        #expect(PhonePlayerGesturePolicy.intent(
            startLocation: CGPoint(x: 20, y: 220), size: landscape,
            translation: vertical, isLandscape: true, canSeek: true
        ) == nil)
        #expect(PhonePlayerGesturePolicy.intent(
            startLocation: CGPoint(x: 956, y: 220), size: landscape,
            translation: vertical, isLandscape: true, canSeek: true
        ) == nil)
        #expect(PhonePlayerGesturePolicy.intent(
            startLocation: CGPoint(x: 160, y: 220), size: landscape,
            translation: .zero, isLandscape: true, canSeek: true
        ) == nil)
        #expect(PhonePlayerGesturePolicy.intent(
            startLocation: CGPoint(x: 160, y: 220), size: landscape,
            translation: CGPoint(x: 120, y: 0), isLandscape: true, canSeek: false
        ) == nil)
        #expect(PhonePlayerGesturePolicy.intent(
            startLocation: CGPoint(x: 160, y: 478), size: portrait,
            translation: vertical, isLandscape: false, canSeek: true
        ) == nil)
        #expect(PhonePlayerGesturePolicy.intent(
            startLocation: CGPoint(x: 20, y: 478), size: portrait,
            translation: CGPoint(x: 100, y: 0), isLandscape: false, canSeek: true
        ) == nil)
    }

    @Test func seekTargetScalesWithWidthAndClampsToDuration() {
        let forward = PhonePlayerSeekPolicy.target(
            start: 10, translationX: 200, width: 400, duration: 60
        )
        let backward = PhonePlayerSeekPolicy.target(
            start: 10, translationX: -200, width: 400, duration: 60
        )
        #expect(forward == 40)
        #expect(backward == 0)
        #expect(PhonePlayerSeekPolicy.target(
            start: 55, translationX: 400, width: 400, duration: 60
        ) == 60)
        #expect(PhonePlayerSeekPolicy.target(
            start: 5, translationX: -400, width: 400, duration: 60
        ) == 0)
        #expect(PhonePlayerSeekPolicy.target(
            start: 30, translationX: 200, width: 400, duration: 600
        ) == 180)
        #expect(PhonePlayerSeekPolicy.target(
            start: 5, translationX: 200, width: 400, duration: 10
        ) == 10)
        #expect(PhonePlayerSeekPolicy.target(
            start: 5, translationX: 200, width: 0, duration: 10
        ) == 5)
    }

    @Test func upwardIncreasesAndDownwardDecreases() {
        let upward = PhonePlayerGesturePolicy.adjustedValue(initial: 0.5, translationY: -200, height: 800)
        let downward = PhonePlayerGesturePolicy.adjustedValue(initial: 0.5, translationY: 200, height: 800)
        #expect(abs(upward - 0.9032) < 0.0001)
        #expect(abs(downward - 0.0968) < 0.0001)
        #expect(PhonePlayerGesturePolicy.adjustedValue(initial: 0.5, translationY: 0, height: 800) == 0.5)
    }

    @Test func valuesAreClampedAndShortScreensUseMinimumSpan() {
        #expect(PhonePlayerGesturePolicy.adjustedValue(initial: 0.9, translationY: -1000, height: 800) == 1)
        #expect(PhonePlayerGesturePolicy.adjustedValue(initial: 0.1, translationY: 1000, height: 800) == 0)
        #expect(PhonePlayerGesturePolicy.adjustedValue(initial: 0.5, translationY: -240, height: 200) == 1)
        #expect(PhonePlayerGesturePolicy.adjustedValue(initial: 0.5, translationY: -240, height: 0) == 1)
    }

    @Test func pinchZoomScalesWithinBoundsAndSettlesNearFit() {
        #expect(PhonePlayerZoomPolicy.scale(startingAt: 1, magnification: 2) == 2)
        #expect(abs(PhonePlayerZoomPolicy.scale(startingAt: 1.5, magnification: 1.4) - 2.1) < 0.0001)
        #expect(PhonePlayerZoomPolicy.scale(startingAt: 2, magnification: 4) == 3)
        #expect(PhonePlayerZoomPolicy.scale(startingAt: 1.4, magnification: 0.2) == 1)
        #expect(PhonePlayerZoomPolicy.scale(startingAt: .nan, magnification: 2) == 1)
        #expect(PhonePlayerZoomPolicy.settledScale(1.08) == 1)
        #expect(PhonePlayerZoomPolicy.settledScale(1.2) == 1.2)
        #expect(PhonePlayerZoomPolicy.settledScale(8) == 3)
    }

    @Test func zoomKeepsThePinchFocusUnderMovingFingers() {
        let size = CGSize(width: 800, height: 400)
        let first = PhonePlayerZoom().pinched(
            by: 2, from: CGPoint(x: 600, y: 100), to: CGPoint(x: 620, y: 130),
            viewport: size, video: size
        )
        #expect(first.scale == 2)
        #expect(first.offset == CGSize(width: -180, height: 130))
        let second = first.pinched(
            by: 2, from: CGPoint(x: 620, y: 130), to: CGPoint(x: 620, y: 130),
            viewport: size, video: size
        )
        #expect(second.scale == 3)
        #expect(second.offset == CGSize(width: -380, height: 230))
        let reset = second.pinched(by: 0.35, from: .zero, to: .zero, viewport: size, video: size)
        #expect(reset.settled == PhonePlayerZoom())
    }

    @Test func panBoundsRespectVideoAspectAndLetterboxing() {
        let wide = CGSize(width: 800, height: 400)
        let tall = CGSize(width: 400, height: 800)
        let zoom = PhonePlayerZoom(scale: 2)
        let drag = CGPoint(x: 900, y: -900)
        #expect(zoom.moved(by: drag, viewport: wide, video: wide).offset == CGSize(width: 400, height: -200))
        #expect(zoom.moved(by: drag, viewport: tall, video: wide).offset == CGSize(width: 200, height: 0))
        #expect(zoom.moved(by: drag, viewport: wide, video: tall).offset == CGSize(width: 0, height: -200))
        let edge = zoom.moved(by: drag, viewport: wide, video: CGSize(width: 1200, height: 800))
        #expect(edge.offset == CGSize(width: 200, height: -200))
        let reversed = edge.moved(by: CGPoint(x: -5, y: 5), viewport: wide, video: CGSize(width: 1200, height: 800))
        #expect(reversed.offset == CGSize(width: 195, height: -195))
        #expect(edge.bounded(viewport: .zero, video: wide).offset == .zero)
        #expect(edge.bounded(viewport: wide, video: .zero).offset == .zero)
        #expect(PhonePlayerZoom().moved(by: drag, viewport: wide, video: wide) == PhonePlayerZoom())
    }

    @Test func zoomedPanTakesPriorityAcrossTheEntireSurface() {
        for x: CGFloat in [5, 160, 810] {
            for translation in [CGPoint(x: 120, y: 0), CGPoint(x: 0, y: -120), CGPoint(x: -38, y: 50)] {
                #expect(PhonePlayerGesturePolicy.intent(
                    startLocation: CGPoint(x: x, y: 200), size: CGSize(width: 956, height: 440),
                    translation: translation, isLandscape: true, canSeek: true, zoomed: true
                ) == .moveVideo)
            }
        }
        #expect(PhonePlayerGesturePolicy.intent(
            startLocation: CGPoint(x: 200, y: 450), size: CGSize(width: 440, height: 956),
            translation: CGPoint(x: 0, y: 120), isLandscape: false, canSeek: false, zoomed: true
        ) == .moveVideo)
    }

    @Test func playbackResumesAfterSystemInterruptionOrBackground() {
        var interruption = PhonePlaybackInterruption()
        interruption.observePlayback(true, whileActive: true)
        let enteringInactive = interruption.sceneChanged(to: .inactive)
        let returningActive = interruption.sceneChanged(to: .active)
        let alreadyActive = interruption.sceneChanged(to: .active)
        #expect(!enteringInactive)
        #expect(returningActive)
        #expect(!alreadyActive)

        interruption.observePlayback(true, whileActive: true)
        let inactiveBeforeBackground = interruption.sceneChanged(to: .inactive)
        let enteringBackground = interruption.sceneChanged(to: .background)
        let returningFromBackground = interruption.sceneChanged(to: .active)
        #expect(!inactiveBeforeBackground)
        #expect(!enteringBackground)
        #expect(returningFromBackground)
    }

    @Test func manuallyPausedOrUnstartedPlaybackDoesNotAutoResume() {
        var interruption = PhonePlaybackInterruption()
        interruption.observePlayback(true, whileActive: true)
        interruption.observePlayback(false, whileActive: true)
        let inactiveAfterManualPause = interruption.sceneChanged(to: .inactive)
        let activeAfterManualPause = interruption.sceneChanged(to: .active)
        #expect(!inactiveAfterManualPause)
        #expect(!activeAfterManualPause)

        interruption.reset()
        interruption.observePlayback(false, whileActive: false)
        let inactiveAfterIgnoredPause = interruption.sceneChanged(to: .inactive)
        let activeAfterIgnoredPause = interruption.sceneChanged(to: .active)
        #expect(!inactiveAfterIgnoredPause)
        #expect(!activeAfterIgnoredPause)
    }
}
#endif
