import CoreGraphics
import Testing

#if os(iOS)
struct PhonePlayerAdjustmentTests {
    @Test func leftAndRightSidesAreSelectedFromGestureStart() {
        let size = CGSize(width: 956, height: 440)
        let upward = CGPoint(x: 4, y: -120)
        #expect(PhonePlayerGesturePolicy.kind(
            startLocation: CGPoint(x: 160, y: 220), size: size,
            translation: upward, isLandscape: true
        ) == .brightness)
        #expect(PhonePlayerGesturePolicy.kind(
            startLocation: CGPoint(x: 800, y: 220), size: size,
            translation: upward, isLandscape: true
        ) == .volume)

        let crossedCenter = PhonePlayerGesturePolicy.startLocation(
            location: CGPoint(x: 500, y: 220), translation: CGPoint(x: 160, y: -120)
        )
        #expect(crossedCenter.x == 340)
        #expect(PhonePlayerGesturePolicy.kind(
            startLocation: crossedCenter, size: size,
            translation: upward, isLandscape: true
        ) == .brightness)
    }

    @Test func horizontalAndEdgeGesturesAreNotAdjustments() {
        let size = CGSize(width: 956, height: 440)
        let vertical = CGPoint(x: 20, y: -80)
        #expect(PhonePlayerGesturePolicy.kind(
            startLocation: CGPoint(x: 20, y: 220), size: size,
            translation: vertical, isLandscape: true
        ) == nil)
        #expect(PhonePlayerGesturePolicy.kind(
            startLocation: CGPoint(x: 956, y: 220), size: size,
            translation: vertical, isLandscape: true
        ) == nil)
        #expect(PhonePlayerGesturePolicy.kind(
            startLocation: CGPoint(x: 160, y: 220), size: size,
            translation: CGPoint(x: 100, y: -40), isLandscape: true
        ) == nil)
        #expect(PhonePlayerGesturePolicy.kind(
            startLocation: CGPoint(x: 160, y: 220), size: size,
            translation: .zero, isLandscape: true
        ) == nil)
        #expect(PhonePlayerGesturePolicy.kind(
            startLocation: CGPoint(x: 160, y: 220),
            size: CGSize(width: 440, height: 956),
            translation: vertical, isLandscape: false
        ) == nil)
    }

    @Test func diagonalGestureWithVerticalIntentIsAccepted() {
        let size = CGSize(width: 956, height: 440)
        #expect(PhonePlayerGesturePolicy.kind(
            startLocation: CGPoint(x: 160, y: 220), size: size,
            translation: CGPoint(x: 40, y: -100), isLandscape: true
        ) == .brightness)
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
}
#endif
