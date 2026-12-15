import SwiftUI

struct PlaybackActions: FocusedValueKey {
    typealias Value = PlaybackActions
    let playPause: () -> Void
    let skip: (Double) -> Void
    let adjustVolume: (Int) -> Void
    let mute: () -> Void
    let previous: (() -> Void)?
    let next: (() -> Void)?
    let danmaku: (() -> Void)?
    let fullscreen: () -> Void
    let playbackRate: PlaybackRate
    let setPlaybackRate: (PlaybackRate) -> Void
}

extension FocusedValues {
    var playback: PlaybackActions? {
        get { self[PlaybackActions.self] }
        set { self[PlaybackActions.self] = newValue }
    }
}

struct PlaybackCommands: Commands {
    @FocusedValue(\.playback) private var actions

    var body: some Commands {
        CommandMenu("播放") {
            Group {
                Button("播放或暂停") { actions?.playPause() }.keyboardShortcut(.space, modifiers: [])
                Divider()
                Button("快退 5 秒") { actions?.skip(-5) }.keyboardShortcut(.leftArrow, modifiers: [])
                Button("快进 5 秒") { actions?.skip(5) }.keyboardShortcut(.rightArrow, modifiers: [])
                Button("快退 15 秒") { actions?.skip(-15) }.keyboardShortcut(.leftArrow, modifiers: .shift)
                Button("快进 15 秒") { actions?.skip(15) }.keyboardShortcut(.rightArrow, modifiers: .shift)
                Divider()
                Button("上一集") { actions?.previous?() }.keyboardShortcut(.leftArrow).disabled(actions?.previous == nil)
                Button("下一集") { actions?.next?() }.keyboardShortcut(.rightArrow).disabled(actions?.next == nil)
                Divider()
                Button("调高音量") { actions?.adjustVolume(5) }.keyboardShortcut(.upArrow, modifiers: [])
                Button("调低音量") { actions?.adjustVolume(-5) }.keyboardShortcut(.downArrow, modifiers: [])
                Button("切换静音") { actions?.mute() }.keyboardShortcut("m", modifiers: [])
                Divider()
                Menu("播放速度") {
                    ForEach(PlaybackRate.allCases, id: \.rawValue) { rate in
                        Button {
                            actions?.setPlaybackRate(rate)
                        } label: {
                            if actions?.playbackRate == rate {
                                Label(rate.label, systemImage: "checkmark")
                            } else {
                                Text(rate.label)
                            }
                        }
                    }
                }
                Divider()
                Button("显示或隐藏弹幕") { actions?.danmaku?() }.keyboardShortcut("d", modifiers: [])
                    .disabled(actions?.danmaku == nil)
                Button("进入或退出全屏") { actions?.fullscreen() }.keyboardShortcut("f", modifiers: [])
            }.disabled(actions == nil)
        }
    }
}

// Keep the repeat rate predictable across macOS keyboard repeat settings.
struct SeekKeys: NSViewRepresentable {
    let skip: (Double) -> Void
    let canSeek: Bool
    let dismissPanel: () -> Bool

    @MainActor final class Reader: NSView {
        var skip: ((Double) -> Void)?
        var canSeek = true
        var dismissPanel: (() -> Bool)?
        private var monitor: Any?
        private var repeatedSeek: Task<Void, Never>?
        private var held: UInt16?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(stop), name: NSWindow.didResignKeyNotification, object: window)
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) == true } ? nil : event
            }
        }

        private func handle(_ event: NSEvent) -> Bool {
            if event.type == .keyUp {
                if event.keyCode == held { stop() }
                return false
            }
            if window?.isKeyWindow == true, event.window === window, event.keyCode == 53,
               event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
               dismissPanel?() == true {
                stop()
                return true
            }
            guard window?.isKeyWindow == true, event.window === window, !(window?.firstResponder is NSTextView),
                  canSeek,
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  let arrow = event.specialKey, arrow == .leftArrow || arrow == .rightArrow else { return false }
            if event.isARepeat { return held == event.keyCode }
            stop()
            held = event.keyCode
            let step = event.modifierFlags.contains(.shift) ? 15.0 : 5.0
            let delta = arrow == .leftArrow ? -step : step
            skip?(delta)
            repeatedSeek = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(420))
                while !Task.isCancelled, self?.window?.isKeyWindow == true, self?.canSeek == true {
                    self?.skip?(delta)
                    try? await Task.sleep(for: .milliseconds(220))
                }
            }
            return true
        }

        @objc private func stop() {
            repeatedSeek?.cancel()
            repeatedSeek = nil
            held = nil
        }

        func detach() {
            stop()
            NotificationCenter.default.removeObserver(self)
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        func cancelSeeking() {
            stop()
        }
    }

    func makeNSView(context: Context) -> Reader { Reader() }
    func updateNSView(_ view: Reader, context: Context) {
        view.skip = skip
        view.canSeek = canSeek
        view.dismissPanel = dismissPanel
        if !canSeek { view.cancelSeeking() }
    }
    static func dismantleNSView(_ view: Reader, coordinator: ()) { view.detach() }
}
