#if os(macOS)
import Foundation
import Testing
@testable import HongguoMac

@MainActor
struct LANSharingPolicyTests {
    private func waitForChange(_ model: LANShareModel) async throws {
        for _ in 0..<100 where model.busy {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(!model.busy)
    }

    @Test func autoStartsWithoutVideosAndRemembersManualSwitch() async throws {
        let suite = "LANSharingPolicy-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appending(path: suite).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        var starts = [[URL]]()
        var stops = 0
        var roots = [URL]()
        var backend = LANShareBackend.unavailable
        backend.start = { urls in
            starts.append(urls)
            return LANShareSnapshot(isRunning: true)
        }
        backend.stop = { stops += 1 }
        backend.updateRoots = { roots = $0 }

        let first = LANShareModel(defaults: defaults)
        first.setBackend(backend)
        try await waitForChange(first)
        #expect(first.phase == .running)
        #expect(starts == [[]])
        first.addRoots([folder, folder])
        #expect(roots.map(\.path) == [folder.path])
        first.removeRoot(folder)
        #expect(roots.isEmpty)
        #expect(first.phase == .running)
        #expect(stops == 0)
        first.addRoots([folder])
        first.setEnabled(false)
        try await waitForChange(first)
        #expect(stops == 1)

        let second = LANShareModel(defaults: defaults)
        second.setBackend(backend)
        #expect(second.phase == .off)
        #expect(starts.count == 1)
        #expect(second.sharedRoots.map(\.path) == [folder.path])
        second.setEnabled(true)
        try await waitForChange(second)
        #expect(starts.count == 2)
        #expect(starts.last?.map(\.path) == [folder.path])
        #expect(second.phase == .running)
    }

    @Test func trustRequestRequiresExplicitApprovalAndCanBeRemovedWhileOff() async throws {
        let suite = "LANSharingPolicy-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let own = LANSharePendingDevice(id: "one", name: "iPhone", requestedAt: .now, confirmation: "1234")
        let other = LANSharePendingDevice(id: "other", name: "iPhone", requestedAt: .now, confirmation: "4321")
        var snapshot = LANShareSnapshot(isRunning: true, pending: [own, other])
        var backend = LANShareBackend.unavailable
        backend.start = { _ in snapshot }
        backend.stop = { snapshot.isRunning = false }
        backend.snapshot = { snapshot }
        backend.reject = { id in
            snapshot.pending.removeAll { $0.id == id }
            return snapshot
        }
        backend.approve = { id in
            let device = try #require(snapshot.pending.first { $0.id == id })
            snapshot.pending.removeAll { $0.id == id }
            snapshot.devices.append(LANShareDevice(id: id, name: device.name, pairedAt: .now))
            return snapshot
        }
        backend.revoke = { id in
            snapshot.devices.removeAll { $0.id == id }
            return snapshot
        }

        let model = LANShareModel(defaults: defaults)
        model.setBackend(backend)
        try await waitForChange(model)
        #expect(model.devices.isEmpty)
        #expect(model.pendingDevices == [own, other])
        model.reject(other)
        try await waitForChange(model)
        #expect(model.pendingDevices == [own])
        model.approve(own)
        try await waitForChange(model)
        #expect(model.pendingDevices.isEmpty)
        #expect(model.devices.map(\.id) == [own.id])
        model.setEnabled(false)
        try await waitForChange(model)
        let trusted = try #require(model.devices.first)
        model.revoke(trusted)
        try await waitForChange(model)
        #expect(model.devices.isEmpty)
        #expect(model.phase == .off)
    }
}
#endif
