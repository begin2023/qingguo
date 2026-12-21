import SwiftUI

extension View {
    func phonePlayerCover<Item: Identifiable, Player: View>(
        item: Binding<Item?>,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder player: @escaping (Item) -> Player
    ) -> some View {
        fullScreenCover(item: item, onDismiss: {
            // A season change can replace the current player without leaving playback.
            if item.wrappedValue == nil { PhoneOrientationController.shared.playerDismissed() }
            onDismiss?()
        }) { selection in
            PhonePlayerCover(player: player(selection))
                .presentationBackground(.clear)
        }
    }
}

extension EnvironmentValues {
    @Entry var playerCloseRequested: Binding<Bool> = .constant(false)
}

struct PlayerSwipeBlocked: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

private struct PhonePlayerCover<Player: View>: View {
    let player: Player
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState(resetTransaction: Transaction(animation: .smooth(duration: 0.23)))
    private var drag: CGFloat = 0
    @State private var closeRequested = false
    @State private var closing = false
    @State private var swipeBlocked = false

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width + geometry.safeAreaInsets.leading + geometry.safeAreaInsets.trailing
            let progress = closing ? 1 : min(1, drag / max(1, width))
            player
                .environment(\.playerCloseRequested, $closeRequested)
                .onPreferenceChange(PlayerSwipeBlocked.self) { swipeBlocked = $0 }
                .offset(x: reduceMotion ? 0 : width * progress)
                .opacity(reduceMotion ? 1 - progress : 1)
                .allowsHitTesting(!closing)
        }
        .onChange(of: closeRequested) { if closeRequested { close() } }
        .simultaneousGesture(edgeSwipe, isEnabled: !swipeBlocked && !closing)
        .accessibilityAction(.escape, close)
    }

    private var edgeSwipe: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .updating($drag) { value, distance, _ in
                guard (0...PhonePlayerGesturePolicy.minimumLeadingInset).contains(value.startLocation.x),
                      distance > 0 || value.translation.width > abs(value.translation.height) else { return }
                distance = max(0, value.translation.width)
            }
            .onEnded { value in
                guard (0...PhonePlayerGesturePolicy.minimumLeadingInset).contains(value.startLocation.x),
                      value.translation.width >= 72,
                      abs(value.translation.height) <= value.translation.width * 0.45 else { return }
                close()
            }
    }

    private func close() {
        guard !closing else { return }
        withAnimation(.easeOut(duration: reduceMotion ? 0.15 : 0.24)) {
            closing = true
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { dismiss() }
        }
    }
}
