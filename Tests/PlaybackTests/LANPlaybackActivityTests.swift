#if os(macOS)
import Foundation
import Testing
@testable import HongguoMac

@MainActor
struct LANPlaybackActivityTests {
    @Test func onlyAuthorizedSharedPlaybackPreventsSleep() async throws {
        let clip = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
        try Data("sample".utf8).write(to: clip)
        defer { try? FileManager.default.removeItem(at: clip) }
        let handler = LANServerRequestHandler(requiresApproval: true, store: .memory)
        let phone = handler.addDevice(name: "Test phone")
        let activity = LANPlaybackActivity()
        let coordinator = LANShareCoordinator(handler: handler, playbackActivity: activity)
        let backend = coordinator.backend()
        _ = try await backend.start([clip])
        defer { coordinator.stop() }
        let id = try #require(handler.mediaID(for: clip))
        func report(_ playing: Bool, mediaID: String, token: String) throws -> Int {
            let body = try JSONSerialization.data(withJSONObject: ["mediaID": mediaID, "playing": playing])
            let request = LANServerRequest(method: "POST", target: "/v1/playback",
                                           headers: ["Authorization": "Bearer \(token)"], body: body)
            return handler.handle(request).status
        }
        func waitForActivity(_ active: Bool) async throws {
            for _ in 0..<50 where activity.isActive != active {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(activity.isActive == active)
        }
        #expect(!activity.isActive)
        #expect(try report(true, mediaID: id, token: "invalid") == 401)
        #expect(try report(true, mediaID: "missing", token: phone.token) == 404)
        await Task.yield()
        #expect(!activity.isActive)
        #expect(try report(true, mediaID: id, token: phone.token) == 204)
        try await waitForActivity(true)
        #expect(try report(false, mediaID: id, token: phone.token) == 204)
        try await waitForActivity(false)
        #expect(try report(true, mediaID: id, token: phone.token) == 204)
        try await waitForActivity(true)
        backend.updateRoots?([])
        #expect(!activity.isActive)
        #expect(try report(true, mediaID: id, token: phone.token) == 404)
        backend.updateRoots?([clip])
        #expect(try report(true, mediaID: id, token: phone.token) == 204)
        try await waitForActivity(true)
        _ = try await backend.revoke(phone.device.id)
        #expect(!activity.isActive)
        #expect(try report(true, mediaID: id, token: phone.token) == 401)
    }

    @Test func releasedOnlyAfterLastPlayerStops() {
        let activity = LANPlaybackActivity()
        #expect(!activity.isActive)
        activity.update(deviceID: "one", mediaID: "a", playing: true)
        activity.update(deviceID: "two", mediaID: "b", playing: true)
        activity.update(deviceID: "one", mediaID: "a", playing: false)
        #expect(activity.isActive)
        activity.update(deviceID: "two", mediaID: "c", playing: true)
        activity.update(deviceID: "two", mediaID: "b", playing: false)
        #expect(activity.isActive)
        activity.update(deviceID: "two", mediaID: "c", playing: false)
        #expect(!activity.isActive)
    }

    @Test func cleanupOnRevokeDeleteRootRemovalAndShutdown() {
        let activity = LANPlaybackActivity()
        activity.update(deviceID: "one", mediaID: "a", playing: true)
        activity.stop(deviceID: "one")
        #expect(!activity.isActive)
        activity.update(deviceID: "one", mediaID: "a", playing: true)
        activity.update(deviceID: "two", mediaID: "a", playing: true)
        activity.stop(mediaID: "a")
        #expect(!activity.isActive)
        activity.update(deviceID: "one", mediaID: "a", playing: true)
        activity.update(deviceID: "two", mediaID: "b", playing: true)
        activity.stop(excluding: ["b"])
        #expect(activity.isActive)
        activity.stop(deviceID: "two")
        #expect(!activity.isActive)
        activity.update(deviceID: "one", mediaID: "a", playing: true)
        activity.stop()
        #expect(!activity.isActive)
    }

    @Test func heartbeatRenewsAndDisconnectTimesOut() async throws {
        let activity = LANPlaybackActivity(timeout: .milliseconds(400))
        activity.update(deviceID: "one", mediaID: "a", playing: true)
        try await Task.sleep(for: .milliseconds(250))
        activity.update(deviceID: "one", mediaID: "a", playing: true)
        try await Task.sleep(for: .milliseconds(250))
        #expect(activity.isActive)
        for _ in 0..<50 where activity.isActive {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!activity.isActive)
    }
}
#endif
