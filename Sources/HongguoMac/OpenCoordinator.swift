import AppKit
import Observation
import SwiftUI

@MainActor @Observable
final class OpenCoordinator {
    static let shared = OpenCoordinator()
    private(set) var requestID: UUID?
    private var urls: [URL] = []

    func open(_ urls: [URL]) {
        let incoming = urls.map(\.standardizedFileURL).filter { !self.urls.contains($0) }
        guard !incoming.isEmpty else { return }
        self.urls.append(contentsOf: incoming)
        requestID = UUID()
    }

    func take() -> [URL]? {
        guard requestID != nil else { return nil }
        let result = urls
        urls = []
        requestID = nil
        return result.isEmpty ? nil : result
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        OpenCoordinator.shared.open(urls)
        application.activate(ignoringOtherApps: true)
        application.windows.first { $0.canBecomeMain && !($0 is NSPanel) }?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            sender.windows.first { $0.canBecomeMain && !($0 is NSPanel) }?.makeKeyAndOrderFront(nil)
        }
        return true
    }
}

extension Notification.Name {
    static let chooseLocalFiles = Notification.Name("Guoguo.chooseLocalFiles")
    static let chooseLocalFolder = Notification.Name("Guoguo.chooseLocalFolder")
}

struct OpenCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("打开视频…") {
                NotificationCenter.default.post(name: .chooseLocalFiles, object: nil)
            }.keyboardShortcut("o")
            Button("打开文件夹…") {
                NotificationCenter.default.post(name: .chooseLocalFolder, object: nil)
            }.keyboardShortcut("o", modifiers: [.command, .shift])
        }
    }
}
