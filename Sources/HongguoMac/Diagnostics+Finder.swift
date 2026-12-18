import AppKit

extension Diagnostics {
    @MainActor static func reveal() {
        flush()
        NSWorkspace.shared.activateFileViewerSelecting([file(0)])
    }
}
