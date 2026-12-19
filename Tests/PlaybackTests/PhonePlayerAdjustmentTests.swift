import CoreGraphics
import Testing

#if os(iOS)
struct PhonePlayerAdjustmentTests {
    @Test func leftAndRightSidesAreSelectedFromGestureStart() {
        let upward = CGPoint(x: 4, y: -120)
        #expect(PhonePlayerGesturePolicy.kind(
            startLocation: CGPoint(x: 80, y: 400), width: 440, translation: upward
        ) == .brightness)
        #expect(PhonePlayerGesturePolicy.kind(
            startLocation: CGPoint(x: 330, y: 400), width: 440, translation: upward
        ) == .volume)

        let crossedCenter = PhonePlayerGesturePolicy.startLocation(
            location: CGPoint(x: 300, y: 280), translation: CGPoint(x: 160, y: -120)
        )
        #expect(crossedCenter.x == 140)
        #expect(PhonePlayerGesturePolicy.kind(
            startLocation: crossedCenter, width: 440, translation: upward
        ) == .brightness)
    }

    @Test func horizontalAndEdgeGesturesAreNotAdjustments() {
        let vertical = CGPoint(x: 20, y: -80)
        #expect(PhonePlayerGesturePolicy.kind(
            startLocation: CGPoint(x: 20, y: 400), width: 440, translation: vertical
        ) == nil)
        #expect(PhonePlayerGesturePolicy.kind(
            startLocation: CGPoint(x: 440, y: 400), width: 440, translation: vertical
        ) == nil)
        #expect(PhonePlayerGesturePolicy.kind(
            startLocation: CGPoint(x: 100, y: 400), width: 440,
            translation: CGPoint(x: 100, y: -40)
        ) == nil)
        #expect(PhonePlayerGesturePolicy.kind(
            startLocation: CGPoint(x: 100, y: 400), width: 440,
            translation: .zero
        ) == nil)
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
