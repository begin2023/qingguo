import Foundation
import Observation

struct LANSharePairing: Equatable, Sendable {
    let code: String
    let expiresAt: Date
}

struct LANShareDevice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let pairedAt: Date
}

struct LANSharePendingDevice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let requestedAt: Date
}

struct LANShareSnapshot: Equatable, Sendable {
    var isRunning = false
    var pairing: LANSharePairing?
    var devices: [LANShareDevice] = []
    var pending: [LANSharePendingDevice] = []
    var sharedMediaCount = 0
    var errorMessage: String?

    static let stopped = LANShareSnapshot()
}

/// A small adapter between the UI state and the Mac LAN listener. Keeping the
/// transport behind closures lets the listener own sockets and credentials
/// without making the view layer depend on Network.framework.
struct LANShareBackend {
    var start: ([URL]) async throws -> LANShareSnapshot
    var stop: () async -> Void
    var snapshot: () async -> LANShareSnapshot
    var rotatePairing: () async throws -> LANShareSnapshot
    var revoke: (String) async throws -> LANShareSnapshot
    var approve: ((String) async throws -> LANShareSnapshot)?
    var reject: ((String) async throws -> LANShareSnapshot)?
    var updateRoots: (([URL]) -> Void)? = nil

    static var unavailable: LANShareBackend {
        LANShareBackend(
            start: { _ in throw LANShareModel.BackendError.unavailable },
            stop: {},
            snapshot: { .stopped },
            rotatePairing: { throw LANShareModel.BackendError.unavailable },
            revoke: { _ in throw LANShareModel.BackendError.unavailable }
        )
    }
}

@MainActor
@Observable
final class LANShareModel {
    enum BackendError: LocalizedError {
        case unavailable

        var errorDescription: String? {
            "局域网服务尚未接入，请稍后重试。"
        }
    }

    enum Phase: Equatable {
        case off
        case starting
        case running
        case stopping
        case failed(String)
    }

    private(set) var phase: Phase = .off
    private(set) var sharedRoots: [URL]
    private(set) var pairing: LANSharePairing?
    private(set) var devices: [LANShareDevice] = []
    private(set) var pendingDevices: [LANSharePendingDevice] = []
    private(set) var sharedMediaCount = 0
    private(set) var errorMessage: String?
    private(set) var busy = false

    var backend: LANShareBackend
    private let defaults: UserDefaults
    private let rootsKey = "lanShareRoots"
    private var monitorTask: Task<Void, Never>?
    private var operationID = UUID()

    var isEnabled: Bool {
        phase == .starting || phase == .running
    }

    var statusText: String {
        switch phase {
        case .off:
            "已关闭"
        case .starting:
            "正在启动…"
        case .running:
            "正在局域网共享"
        case .stopping:
            "正在关闭…"
        case let .failed(message):
            message
        }
    }

    init(defaults: UserDefaults = .standard, backend: LANShareBackend = .unavailable) {
        self.defaults = defaults
        self.backend = backend
        let saved = defaults.stringArray(forKey: rootsKey) ?? []
        sharedRoots = saved.compactMap { path in
            let url = URL(filePath: path)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
    }

    func setBackend(_ backend: LANShareBackend) {
        self.backend = backend
        backend.updateRoots?(sharedRoots)
        if isEnabled {
            Task { await refreshSnapshot() }
        }
    }

    func addRoots(_ urls: [URL]) {
        var paths = Set(sharedRoots.map(\.standardizedFileURL.path))
        for raw in urls {
            let url = raw.standardizedFileURL.resolvingSymlinksInPath()
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            guard paths.insert(url.path).inserted else { continue }
            sharedRoots.append(url)
        }
        sharedRoots.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        persistRoots()
        if isEnabled { restartForRootChanges() }
    }

    func removeRoot(_ url: URL) {
        let path = url.standardizedFileURL.path
        sharedRoots.removeAll { $0.standardizedFileURL.path == path }
        persistRoots()
        if isEnabled { restartForRootChanges() }
    }

    func clearRoots() {
        guard !sharedRoots.isEmpty else { return }
        sharedRoots.removeAll()
        persistRoots()
        if isEnabled { restartForRootChanges() }
    }

    func setEnabled(_ enabled: Bool) {
        guard !busy, enabled != isEnabled else { return }
        guard !enabled || !sharedRoots.isEmpty else {
            phase = .failed("请先添加允许访问的文件夹或视频。")
            return
        }
        busy = true
        let operation = UUID()
        operationID = operation
        if enabled {
            phase = .starting
            errorMessage = nil
            Task { [weak self] in
                guard let self else { return }
                do {
                    let snapshot = try await self.backend.start(self.sharedRoots)
                    guard self.operationID == operation else { return }
                    self.apply(snapshot)
                    self.phase = .running
                    self.busy = false
                    self.startMonitoring(operation: operation)
                } catch {
                    guard self.operationID == operation else { return }
                    self.busy = false
                    self.phase = .failed(error.localizedDescription)
                    self.errorMessage = error.localizedDescription
                    self.monitorTask?.cancel()
                }
            }
        } else {
            phase = .stopping
            monitorTask?.cancel()
            monitorTask = nil
            Task { [weak self] in
                guard let self else { return }
                await self.backend.stop()
                guard self.operationID == operation else { return }
                self.phase = .off
                self.pairing = nil
                self.devices = []
                self.pendingDevices = []
                self.sharedMediaCount = 0
                self.errorMessage = nil
                self.busy = false
            }
        }
    }

    func refreshPairing() {
        guard isEnabled, !busy else { return }
        busy = true
        Task { [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await self.backend.rotatePairing()
                self.apply(snapshot)
            } catch {
                self.errorMessage = error.localizedDescription
            }
            self.busy = false
        }
    }

    func revoke(_ device: LANShareDevice) {
        guard isEnabled, !busy else { return }
        busy = true
        Task { [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await self.backend.revoke(device.id)
                self.apply(snapshot)
            } catch {
                self.errorMessage = error.localizedDescription
            }
            self.busy = false
        }
    }

    func approve(_ device: LANSharePendingDevice) {
        guard isEnabled, !busy, let approve = backend.approve else { return }
        busy = true
        Task { [weak self] in
            guard let self else { return }
            do {
                self.apply(try await approve(device.id))
            } catch {
                self.errorMessage = error.localizedDescription
            }
            self.busy = false
        }
    }

    func reject(_ device: LANSharePendingDevice) {
        guard isEnabled, !busy, let reject = backend.reject else { return }
        busy = true
        Task { [weak self] in
            guard let self else { return }
            do {
                self.apply(try await reject(device.id))
            } catch {
                self.errorMessage = error.localizedDescription
            }
            self.busy = false
        }
    }

    func stopIfNeeded() {
        guard isEnabled || phase == .starting else { return }
        setEnabled(false)
    }

    private func restartForRootChanges() {
        guard !busy else { return }
        busy = true
        let operation = UUID()
        operationID = operation
        Task { [weak self] in
            guard let self else { return }
            await self.backend.stop()
            guard self.operationID == operation else { return }
            do {
                let snapshot = try await self.backend.start(self.sharedRoots)
                guard self.operationID == operation else { return }
                self.apply(snapshot)
                self.phase = .running
                self.busy = false
                self.startMonitoring(operation: operation)
            } catch {
                guard self.operationID == operation else { return }
                self.phase = .failed(error.localizedDescription)
                self.errorMessage = error.localizedDescription
                self.busy = false
            }
        }
    }

    private func startMonitoring(operation: UUID) {
        monitorTask?.cancel()
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.operationID == operation,
                      self.isEnabled, !self.busy else { continue }
                let snapshot = await self.backend.snapshot()
                guard !Task.isCancelled, self.operationID == operation else { return }
                self.apply(snapshot)
            }
        }
    }

    private func refreshSnapshot() async {
        guard isEnabled, !busy else { return }
        let snapshot = await backend.snapshot()
        guard isEnabled else { return }
        apply(snapshot)
    }

    private func apply(_ snapshot: LANShareSnapshot) {
        if snapshot.isRunning {
            pruneMissingRoots()
        }
        pairing = snapshot.pairing
        devices = snapshot.devices
        pendingDevices = snapshot.pending
        sharedMediaCount = snapshot.sharedMediaCount
        errorMessage = snapshot.errorMessage
        if snapshot.isRunning, phase != .starting {
            phase = .running
        }
        if snapshot.isRunning, phase == .running, !busy, sharedRoots.isEmpty {
            setEnabled(false)
        }
    }

    private func pruneMissingRoots() {
        let existing = sharedRoots.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard existing.count != sharedRoots.count else { return }
        sharedRoots = existing
        persistRoots()
    }

    private func persistRoots() {
        defaults.set(sharedRoots.map(\.path), forKey: rootsKey)
        backend.updateRoots?(sharedRoots)
    }
}
