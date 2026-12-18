import Foundation

@MainActor
final class LANShareCoordinator {
    private let handler: LANServerRequestHandler
    private let server: LANServer
    private weak var playlist: LocalPlaylist?
    private var isApplyingRemoteProgress = false
    private var sharingActivity: NSObjectProtocol?
    private(set) var isRunning = false

    init(deviceName: String = Host.current().localizedName ?? "果果 Mac") {
        handler = LANServerRequestHandler(deviceName: deviceName, requiresApproval: true)
        server = LANServer(handler: handler)
    }

    func backend() -> LANShareBackend {
        LANShareBackend(
            start: { [weak self] roots in
                guard let self else { throw CancellationError() }
                self.handler.replaceRoots(roots)
                if !self.isRunning {
                    try self.server.start()
                    self.isRunning = true
                    self.sharingActivity = ProcessInfo.processInfo.beginActivity(
                        options: [.userInitiated, .idleSystemSleepDisabled],
                        reason: "果果正在局域网共享视频"
                    )
                }
                self.handler.issuePairingCode()
                return self.snapshot()
            },
            stop: { [weak self] in
                guard let self else { return }
                self.server.stop()
                self.isRunning = false
                if let activity = self.sharingActivity {
                    ProcessInfo.processInfo.endActivity(activity)
                    self.sharingActivity = nil
                }
            },
            snapshot: { [weak self] in
                self?.snapshot() ?? .stopped
            },
            rotatePairing: { [weak self] in
                guard let self, self.isRunning else { throw CancellationError() }
                self.handler.issuePairingCode()
                return self.snapshot()
            },
            revoke: { [weak self] id in
                guard let self else { throw CancellationError() }
                self.handler.revokeDevice(id: id)
                return self.snapshot()
            },
            approve: { [weak self] id in
                guard let self else { throw CancellationError() }
                guard self.handler.approvePending(id: id) != nil else {
                    throw CancellationError()
                }
                return self.snapshot()
            },
            reject: { [weak self] id in
                guard let self else { throw CancellationError() }
                self.handler.rejectPending(id: id)
                return self.snapshot()
            },
            updateRoots: { [weak self] roots in
                self?.handler.replaceRoots(roots)
            }
        )
    }

    func bind(playlist: LocalPlaylist) {
        guard self.playlist !== playlist else { return }
        self.playlist = playlist
        handler.setProgressDidChange { [weak self] mediaID, progress in
            Task { @MainActor [weak self] in
                self?.applyRemoteProgress(mediaID: mediaID, progress: progress)
            }
        }
        playlist.progressDidChange = { [weak self] url, progress in
            self?.pushLocalProgress(url: url, progress: progress)
        }
        for remote in handler.progressRecords where remote.updatedBy != "mac" {
            applyRemoteProgress(mediaID: remote.mediaID, progress: remote)
        }
        for (url, progress) in playlist.progressEntries() {
            pushLocalProgress(url: url, progress: progress)
        }
    }

    func stop() {
        server.stop()
        isRunning = false
        if let activity = sharingActivity {
            ProcessInfo.processInfo.endActivity(activity)
            sharingActivity = nil
        }
    }

    private func snapshot() -> LANShareSnapshot {
        let pairing = handler.currentPairingCode.flatMap { code in
            handler.pairingExpiration.map { LANSharePairing(code: code, expiresAt: $0) }
        }
        let devices = handler.pairedDevices.map {
            LANShareDevice(id: $0.id, name: $0.name, pairedAt: $0.pairedAt)
        }
        let pending = handler.pendingDevices.map {
            LANSharePendingDevice(id: $0.id, name: $0.name, requestedAt: $0.requestedAt)
        }
        return LANShareSnapshot(
            isRunning: isRunning,
            pairing: pairing,
            devices: devices,
            pending: pending,
            sharedMediaCount: handler.sharedMediaCount
        )
    }

    private func pushLocalProgress(url: URL, progress: LocalVideoProgress) {
        guard !isApplyingRemoteProgress, let mediaID = handler.mediaID(for: url) else { return }
        if let current = handler.progressRecords.first(where: { $0.mediaID == mediaID }),
           current.updatedBy != "mac", current.updatedAt >= progress.updatedAt {
            return
        }
        _ = handler.upsertLocalProgress(
            mediaID: mediaID,
            seconds: progress.seconds,
            duration: progress.duration,
            completed: progress.completed,
            now: progress.updatedAt
        )
    }

    private func applyRemoteProgress(mediaID: String, progress: LANServerProgress) {
        guard let playlist, let url = handler.mediaURL(forMediaID: mediaID) else { return }
        guard progress.updatedBy != "mac" else { return }
        guard playlist.current == nil else { return }
        if let local = playlist.progress(for: url), local.updatedAt > progress.updatedAt { return }
        isApplyingRemoteProgress = true
        defer { isApplyingRemoteProgress = false }
        playlist.record(
            url,
            seconds: progress.seconds,
            duration: progress.duration,
            completed: progress.completed
        )
    }
}
