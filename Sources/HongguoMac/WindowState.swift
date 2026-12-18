import SwiftUI

@MainActor @Observable
final class WindowState {
    weak var window: NSWindow?
    private var original: NSRect?
    var fullscreen = false
    var maximized = false

    func update() {
        guard let window else { return }
        fullscreen = window.styleMask.contains(.fullScreen)
        maximized = window.frame == window.screen?.visibleFrame
    }

    func maximize() {
        // A button or drag gesture may still be updating SwiftUI hit regions.
        // Resize between display passes, not while AppKit is walking that graph.
        DispatchQueue.main.async { [weak self] in self?.resizeWindow() }
    }

    private func resizeWindow() {
        guard let window, let area = window.screen?.visibleFrame, !fullscreen else { return }
        if window.frame == area {
            window.setFrame(original ?? area.insetBy(dx: area.width * 0.1, dy: area.height * 0.1), display: false)
        } else {
            original = window.frame
            window.setFrame(area, display: false)
        }
        update()
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }

    func toggleFullscreen() { window?.toggleFullScreen(nil) }
}

struct WindowReader: NSViewRepresentable {
    let state: WindowState

    final class Reader: NSView {
        weak var state: WindowState?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            state?.window = window
            for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
                         NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(resized), name: name, object: window)
            }
            resized()
        }
        @objc func resized() {
            DispatchQueue.main.async { [weak self] in self?.state?.update() }
        }
    }

    func makeNSView(context: Context) -> Reader {
        let view = Reader()
        view.state = state
        return view
    }
    func updateNSView(_ nsView: Reader, context: Context) {}
}
