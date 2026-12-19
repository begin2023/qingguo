import Foundation

@MainActor
final class LANPlaybackActivity {
    private let timeout: Duration
    private var sessions: [String: (mediaID: String, expiry: Task<Void, Never>)] = [:]
    private var assertion: NSObjectProtocol?

    var isActive: Bool { assertion != nil }

    init(timeout: Duration = .seconds(45)) {
        self.timeout = timeout
    }

    isolated deinit { stop() }

    func update(deviceID: String, mediaID: String, playing: Bool) {
        guard playing else {
            if sessions[deviceID]?.mediaID == mediaID { stop(deviceID: deviceID) }
            return
        }
        if assertion == nil {
            assertion = ProcessInfo.processInfo.beginActivity(
                options: .idleSystemSleepDisabled, reason: "手机正在播放轻果共享视频"
            )
        }
        sessions[deviceID]?.expiry.cancel()
        let deadline = ContinuousClock.now.advanced(by: timeout)
        let expiry = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.stop(deviceID: deviceID)
        }
        sessions[deviceID] = (mediaID, expiry)
    }

    func stop(deviceID: String) {
        sessions.removeValue(forKey: deviceID)?.expiry.cancel()
        if sessions.isEmpty, let assertion {
            ProcessInfo.processInfo.endActivity(assertion)
            self.assertion = nil
        }
    }

    func stop(mediaID: String) {
        for (id, session) in sessions where session.mediaID == mediaID {
            stop(deviceID: id)
        }
    }

    func stop(excluding valid: Set<String> = []) {
        for (id, session) in sessions where !valid.contains(session.mediaID) {
            stop(deviceID: id)
        }
    }
}
