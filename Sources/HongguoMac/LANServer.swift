import CryptoKit
import Foundation
import Network

struct LANServerMedia: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let relativePath: String
    let size: Int64
    let modifiedAt: Date
}

struct LANServerDevice: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let pairedAt: Date
}

struct LANServerPendingDevice: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let requestedAt: Date
    let confirmation: String?
}

struct LANServerProgress: Codable, Equatable, Sendable {
    let mediaID: String
    var seconds: Double
    var duration: Double
    var completed: Bool
    var revision: Int
    var updatedAt: Date
    var updatedBy: String
}

struct LANServerRequest: Equatable, Sendable {
    let method: String
    let target: String
    let headers: [String: String]
    let body: Data

    init(method: String, target: String, headers: [String: String] = [:], body: Data = Data()) {
        self.method = method.uppercased()
        self.target = target
        self.headers = Dictionary(uniqueKeysWithValues: headers.map { ($0.key.lowercased(), $0.value) })
        self.body = body
    }

    var path: String {
        target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? target
    }
}

struct LANServerResponse: Equatable, Sendable {
    let status: Int
    var headers: [String: String]
    var body: Data
    var fileURL: URL?
    var fileOffset: Int64
    var fileLength: Int64
    var mediaID: String?
    var deviceID: String?

    init(status: Int, headers: [String: String] = [:], body: Data = Data(), fileURL: URL? = nil,
         fileOffset: Int64 = 0, fileLength: Int64 = 0, mediaID: String? = nil,
         deviceID: String? = nil) {
        self.status = status
        self.headers = headers
        self.body = body
        self.fileURL = fileURL
        self.fileOffset = fileOffset
        self.fileLength = fileLength
        self.mediaID = mediaID
        self.deviceID = deviceID
    }
}

enum LANServerError: Error, Equatable, Sendable {
    case invalidPairingCode
    case pairingExpired
    case pairingLocked
    case invalidRequest
    case notFound
    case forbidden
    case conflict
}

enum LANServerStartError: LocalizedError, Equatable, Sendable {
    case unavailable(String)
    case stopped

    var errorDescription: String? {
        switch self {
        case let .unavailable(message): message
        case .stopped: "局域网共享已停止。"
        }
    }
}

struct LANServerStore: Sendable {
    struct State: Codable, Sendable {
        var version = 1
        var roots: [String]
        var devices: [StoredDevice]
        var progress: [LANServerProgress]
        var librarySnapshot: LibrarySyncSnapshot?
        var libraryRevision: Int?
        var trustID: String?
    }

    struct StoredDevice: Codable, Sendable {
        let device: LANServerDevice
        let tokenHash: String
    }

    let url: URL?

    static let memory = LANServerStore(url: nil)

    static func standard(fileManager: FileManager = .default) -> LANServerStore {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL.homeDirectory.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        return LANServerStore(
            directory: base.appending(path: "果果", directoryHint: .isDirectory),
            fileManager: fileManager
        )
    }

    init(directory: URL, fileManager: FileManager = .default) {
        url = directory.appending(path: "lan-share.json")
    }

    private init(url: URL?) {
        self.url = url
    }

    func load() -> State? {
        guard let url else { return nil }
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(State.self, from: data),
              state.version == 1 else {
            return nil
        }
        return state
    }

    @discardableResult
    func save(_ state: State) -> Bool {
        guard let url else { return true }
        let manager = FileManager.default
        let directory = url.deletingLastPathComponent()
        let temporary = directory.appending(path: ".lan-share-\(UUID().uuidString).tmp")
        do {
            try manager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(state)
            guard manager.createFile(
                atPath: temporary.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            ) else { return false }
            let handle = try FileHandle(forWritingTo: temporary)
            do {
                try handle.write(contentsOf: data)
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
            guard rename(temporary.path, url.path) == 0 else {
                throw CocoaError(.fileWriteUnknown)
            }
            try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            try? manager.removeItem(at: temporary)
            return false
        }
    }
}

/// Pure request handling lives in this type so the HTTP/Network layer and the
/// file access policy can be tested without opening a socket.
final class LANServerRequestHandler: @unchecked Sendable {
    private let lock = NSLock()
    private var roots: [URL]
    private var indexedMedia: Set<String> = []
    private let trustID: String
    private var devices: [String: (device: LANServerDevice, tokenHash: String)] = [:]
    private var pending: [String: PendingPairing] = [:]
    private let approvalRequired: Bool
    private var progress: [String: LANServerProgress] = [:]
    private var librarySnapshot = LibrarySyncSnapshot.empty
    private var libraryRevision = 0
    private let mediaPreparer = LANMediaPreparer()
    private let store: LANServerStore
    private var progressDidChange: (@Sendable (String, LANServerProgress) -> Void)?
    private var libraryDidChange: (@Sendable (LibrarySyncSnapshot) -> Void)?
    private var mediaDidDelete: (@Sendable (String, URL) -> Void)?
    private var playbackDidChange: (@Sendable (String, String, Bool) -> Void)?
    private var pairingCode: String?
    private var pairingExpiresAt: Date?
    private var pairingFailures = 0
    private let pairingLifetime: TimeInterval = 5 * 60
    private let maximumPairingFailures = 5
    let deviceName: String

    init(
        roots: [URL] = [],
        deviceName: String = "轻果 Mac",
        requiresApproval: Bool = false,
        store: LANServerStore = .standard(),
        progressDidChange: (@Sendable (String, LANServerProgress) -> Void)? = nil
    ) {
        self.store = store
        let saved = store.load()
        trustID = saved?.trustID ?? UUID().uuidString
        self.roots = roots.isEmpty
            ? (saved?.roots.map { URL(filePath: $0, directoryHint: .notDirectory) } ?? [])
                .map(Self.canonicalRoot)
            : roots.map(Self.canonicalRoot)
        if let saved {
            if !requiresApproval || saved.trustID != nil {
                for entry in saved.devices {
                    devices[entry.device.id] = (entry.device, entry.tokenHash)
                }
            }
            progress = Dictionary(uniqueKeysWithValues: saved.progress.map {
                ($0.mediaID, $0)
            })
            librarySnapshot = saved.librarySnapshot ?? .empty
            libraryRevision = saved.libraryRevision ?? 0
        }
        self.deviceName = deviceName
        self.approvalRequired = requiresApproval
        self.progressDidChange = progressDidChange
        if !roots.isEmpty || (requiresApproval && saved?.trustID == nil) { persistLocked() }
    }

    @discardableResult
    func replaceRoots(_ roots: [URL]) -> Set<String> {
        let canonical = roots.map(Self.canonicalRoot)
        lock.withLock {
            self.roots = canonical
            persistLocked()
        }
        let valid = Set(mediaIndex().keys)
        lock.withLock {
            let filtered = progress.filter { valid.contains($0.key) }
            guard filtered.count != progress.count else { return }
            progress = filtered
            persistLocked()
        }
        return valid
    }

    /// Generates a new short-lived code and invalidates any previous code.
    @discardableResult
    func issuePairingCode(now: Date = .now) -> String {
        lock.withLock {
            var generator = SystemRandomNumberGenerator()
            let code = String(format: "%06d", Int.random(in: 0...999_999, using: &generator))
            pairingCode = code
            pairingExpiresAt = now.addingTimeInterval(pairingLifetime)
            pairingFailures = 0
            return code
        }
    }

    var currentPairingCode: String? {
        lock.withLock {
            guard let pairingCode, let pairingExpiresAt, pairingExpiresAt > .now else { return nil }
            return pairingCode
        }
    }

    var pairingExpiration: Date? {
        lock.withLock {
            guard pairingCode != nil, let pairingExpiresAt, pairingExpiresAt > .now else { return nil }
            return pairingExpiresAt
        }
    }

    var pairedDevices: [LANServerDevice] {
        lock.withLock { devices.values.map(\.device).sorted { $0.pairedAt < $1.pairedAt } }
    }

    var sharedMediaCount: Int {
        mediaIndex().count
    }

    var indexedMediaCount: Int {
        lock.withLock { indexedMedia.count }
    }

    func isSharedMedia(_ id: String) -> Bool {
        lock.withLock { indexedMedia.contains(id) }
    }

    var pendingDevices: [LANServerPendingDevice] {
        lock.withLock {
            prunePending(now: .now)
            return pending.values.filter { $0.state == .pending }
                .map { entry in
                    LANServerPendingDevice(id: entry.device.id, name: entry.device.name,
                                           requestedAt: entry.requestedAt, confirmation: entry.confirmation)
                }
                .sorted { $0.requestedAt < $1.requestedAt }
        }
    }

    @discardableResult
    func approvePending(id: String, now: Date = .now) -> (device: LANServerDevice, token: String)? {
        lock.withLock {
            prunePending(now: now)
            guard var entry = pending[id], entry.state == .pending else { return nil }
            let device = LANServerDevice(id: id, name: entry.device.name, pairedAt: now)
            if let hash = entry.requestKeyHash {
                devices[id] = (device, hash)
                guard persistLocked() else {
                    devices.removeValue(forKey: id)
                    return nil
                }
                pending.removeValue(forKey: id)
                return (device, "")
            }
            let token = LANServerRandom.token()
            devices[device.id] = (device, Self.tokenHash(token))
            entry.state = .approved
            entry.token = token
            entry.device = device
            pending[id] = entry
            persistLocked()
            return (device, token)
        }
    }

    func rejectPending(id: String, now: Date = .now) {
        lock.withLock {
            prunePending(now: now)
            guard var entry = pending[id], entry.state == .pending else { return }
            entry.state = .rejected
            pending[id] = entry
        }
    }

    @discardableResult
    func addDevice(name: String, now: Date = .now) -> (device: LANServerDevice, token: String) {
        let device = LANServerDevice(id: UUID().uuidString, name: name, pairedAt: now)
        let token = LANServerRandom.token()
        lock.withLock {
            devices[device.id] = (device, Self.tokenHash(token))
            persistLocked()
        }
        return (device, token)
    }

    func revokeDevice(id: String) {
        lock.withLock {
            pending.removeValue(forKey: id)
            _ = devices.removeValue(forKey: id)
            persistLocked()
        }
    }

    func revokeAllDevices() {
        lock.withLock {
            pending.removeAll()
            devices.removeAll()
            persistLocked()
        }
    }

    func setProgressDidChange(_ handler: (@Sendable (String, LANServerProgress) -> Void)?) {
        lock.withLock { progressDidChange = handler }
    }

    func setLibraryDidChange(_ handler: (@Sendable (LibrarySyncSnapshot) -> Void)?) {
        lock.withLock { libraryDidChange = handler }
    }

    func setMediaDidDelete(_ callback: (@Sendable (String, URL) -> Void)?) {
        lock.withLock { mediaDidDelete = callback }
    }

    func setPlaybackDidChange(_ callback: (@Sendable (String, String, Bool) -> Void)?) {
        lock.withLock { playbackDidChange = callback }
    }

    func clearPendingRequests() {
        lock.withLock { pending.removeAll() }
    }

    var currentLibrarySnapshot: LibrarySyncSnapshot {
        lock.withLock { librarySnapshot }
    }

    /// Merges a client snapshot item by item. Deletions are persisted as
    /// tombstones, so an offline device cannot resurrect an item merely by
    /// reconnecting with an older local copy.
    @discardableResult
    func mergeLibrary(_ incoming: LibrarySyncSnapshot, now: Date = .now) -> LibrarySyncSnapshot {
        let (merged, callback) = lock.withLock { () -> (LibrarySyncSnapshot, (@Sendable (LibrarySyncSnapshot) -> Void)?) in
            let next = librarySnapshot.merged(with: incoming)
            guard next != librarySnapshot else { return (librarySnapshot, nil) }
            librarySnapshot = next
            libraryRevision += 1
            persistLocked()
            return (next, libraryDidChange)
        }
        callback?(merged)
        return merged
    }

    var progressRecords: [LANServerProgress] {
        lock.withLock {
            progress.values.sorted { $0.mediaID < $1.mediaID }
        }
    }

    func mediaURL(forMediaID id: String) -> URL? {
        guard let media = mediaIndex()[id] else { return nil }
        return mediaURL(for: media)
    }

    func mediaID(for url: URL) -> String? {
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        return mediaIndex().first { entry in
            mediaURL(for: entry.value)?.path == canonical.path
        }?.key
    }

    func fileMediaID(for url: URL) -> String? {
        guard let file = canonicalFile(url),
              let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        return Self.mediaID(
            path: file.path,
            size: size.int64Value,
            modifiedAt: modified
        )
    }

    func didDeleteMediaLocally(mediaID: String, url: URL) {
        let file = url.resolvingSymlinksInPath().standardizedFileURL
        let callback = removeDeletedMediaState(mediaID: mediaID, file: file)
        LocalRemux.removeCache(mediaID: mediaID)
        callback?(mediaID, file)
    }

    /// Updates progress originating from playback on the Mac itself. Remote
    /// devices see the new revision on their next refresh.
    @discardableResult
    func upsertLocalProgress(
        mediaID: String,
        seconds: Double,
        duration: Double,
        completed: Bool,
        now: Date = .now
    ) -> LANServerProgress? {
        guard seconds.isFinite, duration.isFinite, seconds >= 0, duration >= 0,
              mediaIndex()[mediaID] != nil else { return nil }
        let clampedSeconds = duration > 0 ? min(seconds, duration) : seconds
        let isCompleted = completed || (duration > 0 && clampedSeconds >= duration - 2)
        return lock.withLock {
            if let current = progress[mediaID],
               current.completed == isCompleted,
               abs(current.seconds - clampedSeconds) < 0.01,
               abs(current.duration - duration) < 0.01 {
                return current
            }
            let nextRevision = (progress[mediaID]?.revision ?? 0) + 1
            let record = LANServerProgress(
                mediaID: mediaID,
                seconds: clampedSeconds,
                duration: duration,
                completed: isCompleted,
                revision: nextRevision,
                updatedAt: now,
                updatedBy: "mac"
            )
            progress[mediaID] = record
            persistLocked()
            return record
        }
    }

    func handle(_ request: LANServerRequest, now: Date = .now) -> LANServerResponse {
        guard let path = Self.decodedPath(request.path) else {
            return Self.error(400, "请求路径无效")
        }
        if path == "/v1/info", request.method == "GET" {
            return Self.json(200, InfoResponse(
                name: deviceName,
                protocolVersion: approvalRequired ? 3 : 2,
                requiresPairing: approvalRequired,
                directConnect: !approvalRequired,
                trustID: approvalRequired ? trustID : nil
            ))
        }
        if path == "/v1/connect" {
            return directConnect(request, now: now)
        }
        if path == "/v1/pair" {
            return pair(request, now: now)
        }
        if path == "/v1/pair/status", request.method == "POST" {
            return pollPairing(request, now: now)
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let isStream = components.count == 4 && components[0] == "v1" &&
            components[1] == "media" && components[3] == "stream"
        let device = authorizedDevice(request) ??
            (isStream ? streamQueryToken(request).flatMap(authorizedDevice(token:)) : nil)
        guard let device else {
            return Self.error(401, "需要配对凭据")
        }
        var response = authorizedResponse(
            request, path: path, components: components, device: device, now: now
        )
        response.deviceID = device.id
        return response
    }

    /// Streaming requests may need a cached, AVFoundation-compatible remux.
    /// Other endpoints stay synchronous and share the same handler used by
    /// the unit tests.
    func handleAsync(_ request: LANServerRequest, now: Date = .now) async -> LANServerResponse {
        if let mediaID = Self.deleteMediaID(from: request), request.method == "DELETE" {
            guard authorizedDevice(request) != nil else {
                return Self.error(401, "需要配对凭据")
            }
            await mediaPreparer.beginDeletion(mediaID: mediaID)
            guard let device = authorizedDevice(request) else {
                await mediaPreparer.endDeletion(mediaID: mediaID)
                return Self.error(401, "需要配对凭据")
            }
            var response = deleteMedia(mediaID: mediaID)
            await mediaPreparer.endDeletion(mediaID: mediaID)
            response.deviceID = device.id
            return response
        }
        guard let mediaID = Self.streamMediaID(from: request),
              request.method == "GET" || request.method == "HEAD" else {
            return handle(request, now: now)
        }
        let device = authorizedDevice(request) ?? streamQueryToken(request).flatMap(authorizedDevice(token:))
        guard let device else {
            return Self.error(401, "需要配对凭据")
        }
        var response = await streamPrepared(mediaID: mediaID, request: request)
        guard response.fileURL == nil || lock.withLock({ devices[device.id] != nil && indexedMedia.contains(mediaID) }) else {
            return Self.error(403, "已取消对该视频的访问权限")
        }
        response.deviceID = device.id
        return response
    }

    private func authorizedResponse(
        _ request: LANServerRequest,
        path: String,
        components: [String],
        device: LANServerDevice,
        now: Date
    ) -> LANServerResponse {
        if path == "/v1/media", request.method == "GET" {
            return mediaList()
        }
        if path == "/v1/playback", request.method == "POST" {
            guard request.body.count <= 1024,
                  let update = try? JSONDecoder().decode(PlaybackUpdate.self, from: request.body) else {
                return Self.error(400, "播放状态无效")
            }
            if update.playing && !lock.withLock({ indexedMedia.contains(update.mediaID) }) {
                return Self.error(404, "视频不存在或已取消共享")
            }
            let callback = lock.withLock { playbackDidChange }
            callback?(device.id, update.mediaID, update.playing)
            return LANServerResponse(status: 204)
        }
        if components.count == 3, components[0] == "v1", components[1] == "media" {
            switch request.method {
            case "GET":
                guard let media = mediaIndex()[components[2]] else { return Self.error(404, "视频不存在") }
                return Self.json(200, media)
            case "DELETE":
                return deleteMedia(mediaID: components[2])
            default:
                return Self.error(405, "不支持此请求")
            }
        }
        if components.count == 4, components[0] == "v1", components[1] == "media",
           components[3] == "stream" {
            return stream(mediaID: components[2], request: request)
        }
        if path == "/v1/progress" {
            switch request.method {
            case "GET": return progressResponse()
            case "POST": return updateProgress(request, device: device, now: now)
            default: return Self.error(405, "不支持此请求")
            }
        }
        if path == "/v1/sync" {
            switch request.method {
            case "GET": return libraryResponse()
            case "POST": return updateLibrary(request)
            default: return Self.error(405, "不支持此请求")
            }
        }
        return Self.error(404, "接口不存在")
    }

    static func parseRange(_ value: String, size: Int64) -> (offset: Int64, length: Int64, end: Int64)? {
        guard size >= 0, value.lowercased().hasPrefix("bytes=") else { return nil }
        let spec = value.dropFirst(6).trimmingCharacters(in: .whitespaces)
        guard !spec.contains(","), let dash = spec.firstIndex(of: "-") else { return nil }
        let left = spec[..<dash].trimmingCharacters(in: .whitespaces)
        let right = spec[spec.index(after: dash)...].trimmingCharacters(in: .whitespaces)
        if left.isEmpty {
            guard let suffix = Int64(right), suffix > 0, size > 0 else { return nil }
            let start = max(0, size - suffix)
            return (start, size - start, size - 1)
        }
        guard let start = Int64(left), start >= 0, start < size else { return nil }
        if right.isEmpty {
            return (start, size - start, size - 1)
        }
        guard let requestedEnd = Int64(right), requestedEnd >= start else { return nil }
        let end = min(requestedEnd, size - 1)
        return (start, end - start + 1, end)
    }

    private func pair(_ request: LANServerRequest, now: Date) -> LANServerResponse {
        guard request.method == "POST" else { return Self.error(405, "不支持此请求") }
        guard let body = try? JSONDecoder().decode(PairRequest.self, from: request.body),
              body.code.count == 6, !body.deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return Self.error(400, "配对信息无效")
        }
        enum Outcome {
            case paired(LANServerDevice, String)
            case pending(id: String, pollToken: String)
        }
        let result: Result<Outcome, LANServerError> = lock.withLock {
            prunePending(now: now)
            guard let expected = pairingCode, let expires = pairingExpiresAt else {
                return .failure(.invalidPairingCode)
            }
            guard expires > now else {
                pairingCode = nil
                pairingExpiresAt = nil
                return .failure(.pairingExpired)
            }
            guard pairingFailures < maximumPairingFailures else {
                return .failure(.pairingLocked)
            }
            guard constantTimeEqual(body.code, expected) else {
                pairingFailures += 1
                return .failure(.invalidPairingCode)
            }
            if approvalRequired {
                let id = UUID().uuidString
                let device = LANServerDevice(id: id, name: body.deviceName, pairedAt: now)
                let pollToken = LANServerRandom.token()
                pending[id] = PendingPairing(device: device, requestedAt: now,
                                              pollToken: pollToken, state: .pending, token: nil)
                pairingCode = nil
                pairingExpiresAt = nil
                pairingFailures = 0
                return .success(.pending(id: id, pollToken: pollToken))
            }
            let device = LANServerDevice(id: UUID().uuidString, name: body.deviceName, pairedAt: now)
            let token = LANServerRandom.token()
            devices[device.id] = (device, Self.tokenHash(token))
            pairingCode = nil
            pairingExpiresAt = nil
            pairingFailures = 0
            persistLocked()
            return .success(.paired(device, token))
        }
        switch result {
        case .failure(let error):
            switch error {
            case .pairingExpired: return Self.error(410, "配对码已过期")
            case .pairingLocked: return Self.error(429, "错误次数过多，请重新生成配对码")
            default: return Self.error(403, "配对码无效")
            }
        case .success(.paired(let device, let token)):
            return Self.json(200, PairResponse(device: device, token: token))
        case .success(.pending(let id, let pollToken)):
            return Self.json(202, PendingPairResponse(state: "pending", requestID: id, pollToken: pollToken))
        }
    }

    private func directConnect(_ request: LANServerRequest, now: Date) -> LANServerResponse {
        guard request.method == "POST" else { return Self.error(405, "不支持此请求") }
        guard request.body.count <= 64 * 1024,
              let body = try? JSONDecoder().decode(ConnectRequest.self, from: request.body) else {
            return Self.error(400, "连接信息无效")
        }
        let name = body.deviceName.components(separatedBy: .controlCharacters)
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80 else { return Self.error(400, "设备名称无效") }
        let requestedID = body.deviceID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let requested = requestedID.flatMap(UUID.init(uuidString:))
        if approvalRequired {
            guard let id = requested?.uuidString,
                  let header = request.headers["authorization"], header.hasPrefix("Bearer "),
                  header.utf8.count == 79, body.trustID == trustID else {
                return Self.error(403, "请更新 iPhone 轻果，在「来自 Mac」中申请信任。")
            }
            let keyHash = Self.tokenHash(String(header.dropFirst(7)))
            return lock.withLock {
                prunePending(now: now)
                if let known = devices[id] {
                    guard constantTimeEqual(known.tokenHash, keyHash) else {
                        return Self.error(403, "此设备的凭据不匹配，请在 Mac 移除旧信任后重试。")
                    }
                    return LANServerResponse(status: 204)
                }
                if let entry = pending[id] {
                    guard entry.requestKeyHash == keyHash, let confirmation = entry.confirmation else {
                        return Self.error(409, "已有连接请求正在等待确认。")
                    }
                    guard entry.state == .pending else {
                        pending.removeValue(forKey: id)
                        return Self.error(403, "Mac 已拒绝此次信任请求。")
                    }
                    return Self.json(202, TrustResponse(confirmation: confirmation))
                }
                guard pending.count < 12 else { return Self.error(429, "请稍后重试。") }
                let confirmation = String(format: "%04d", Int.random(in: 0...9999))
                let device = LANServerDevice(id: id, name: name, pairedAt: now)
                pending[id] = PendingPairing(device: device, requestedAt: now, pollToken: "",
                                             state: .pending, token: nil,
                                             requestKeyHash: keyHash, confirmation: confirmation)
                return Self.json(202, TrustResponse(confirmation: confirmation))
            }
        }
        let result: (device: LANServerDevice, token: String) = lock.withLock {
            let id = requested?.uuidString ?? UUID().uuidString
            let device = LANServerDevice(id: id, name: name, pairedAt: now)
            let token = LANServerRandom.token()
            devices[id] = (device, Self.tokenHash(token))
            persistLocked()
            return (device, token)
        }
        return Self.json(200, PairResponse(device: result.device, token: result.token))
    }

    private func pollPairing(_ request: LANServerRequest, now: Date) -> LANServerResponse {
        guard let body = try? JSONDecoder().decode(PairStatusRequest.self, from: request.body) else {
            return Self.error(400, "配对请求无效")
        }
        let response: LANServerResponse = lock.withLock {
            prunePending(now: now)
            guard let entry = pending[body.requestID],
                  entry.requestKeyHash == nil,
                  constantTimeEqual(entry.pollToken, body.pollToken) else {
                return Self.error(403, "配对请求无效")
            }
            switch entry.state {
            case .pending:
                return Self.json(202, PendingStatusResponse(state: "pending"))
            case .rejected:
                return Self.error(403, "Mac 已拒绝此配对请求")
            case .approved:
                guard let token = entry.token else { return Self.error(403, "配对请求无效") }
                return Self.json(200, PairResponse(device: entry.device, token: token))
            }
        }
        return response
    }

    private func prunePending(now: Date) {
        pending = pending.filter { _, entry in
            now.timeIntervalSince(entry.requestedAt) < (entry.requestKeyHash == nil ? 600 : 120)
        }
    }

    private func authorizedDevice(_ request: LANServerRequest) -> LANServerDevice? {
        guard let header = request.headers["authorization"],
              header.lowercased().hasPrefix("bearer ") else { return nil }
        let token = String(header.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        guard !token.isEmpty else { return nil }
        return authorizedDevice(token: token)
    }

    private func authorizedDevice(token: String) -> LANServerDevice? {
        guard !token.isEmpty else { return nil }
        let tokenHash = Self.tokenHash(token)
        return lock.withLock {
            devices.values.first { constantTimeEqual($0.tokenHash, tokenHash) }?.device
        }
    }

    private func streamQueryToken(_ request: LANServerRequest) -> String? {
        guard let query = request.target.split(separator: "?", maxSplits: 1,
                                               omittingEmptySubsequences: false).dropFirst().first else {
            return nil
        }
        for item in query.split(separator: "&") {
            let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2, pair[0] == "token" else { continue }
            return String(pair[1]).removingPercentEncoding
        }
        return nil
    }

    private func mediaList() -> LANServerResponse {
        let items = mediaIndex().values.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        return Self.json(200, MediaListResponse(items: items))
    }

    private func mediaIndex() -> [String: LANServerMedia] {
        let roots = lock.withLock { self.roots }
        var result: [String: LANServerMedia] = [:]
        for root in roots {
            if let file = canonicalFile(root), isInsideAllowedRoot(file, roots: roots) {
                if let media = media(for: file, roots: roots) { result[media.id] = media }
                continue
            }
            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles],
                errorHandler: { _, _ in true }
            ) else { continue }
            while let candidate = enumerator.nextObject() as? URL {
                guard let values = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]),
                      values.isRegularFile == true else { continue }
                guard isInsideAllowedRoot(candidate, roots: roots) else { continue }
                guard let canonical = canonicalFile(candidate), isInsideAllowedRoot(canonical, roots: roots) else { continue }
                if let media = media(for: canonical, roots: roots) { result[media.id] = media }
            }
        }
        lock.withLock {
            if self.roots == roots { indexedMedia = Set(result.keys) }
        }
        return result
    }

    private func stream(mediaID: String, request: LANServerRequest) -> LANServerResponse {
        guard let media = mediaIndex()[mediaID] else { return Self.error(404, "视频不存在") }
        guard let file = mediaURL(for: media), let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            return Self.error(404, "视频不可用")
        }
        return fileResponse(file, request: request, size: Int64(size), mediaID: mediaID)
    }

    private func streamPrepared(mediaID: String, request: LANServerRequest) async -> LANServerResponse {
        guard let media = mediaIndex()[mediaID] else { return Self.error(404, "视频不存在") }
        guard let source = mediaURL(for: media) else { return Self.error(404, "视频不可用") }
        let prepared: URL
        do {
            prepared = try await mediaPreparer.prepare(source, mediaID: mediaID)
        } catch {
            return Self.error(422, "这个视频暂时无法转换播放：\(error.localizedDescription)")
        }
        guard let size = try? prepared.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            return Self.error(404, "视频不可用")
        }
        return fileResponse(prepared, request: request, size: Int64(size), mediaID: mediaID)
    }

    private func fileResponse(
        _ file: URL,
        request: LANServerRequest,
        size: Int64,
        mediaID: String
    ) -> LANServerResponse {
        let total = size
        var range: (offset: Int64, length: Int64, end: Int64)?
        if let value = request.headers["range"] {
            guard let parsed = Self.parseRange(value, size: total) else {
                return LANServerResponse(status: 416, headers: ["Content-Range": "bytes */\(total)"])
            }
            range = parsed
        }
        let offset = range?.offset ?? 0
        let length = range?.length ?? total
        var headers = [
            "Accept-Ranges": "bytes",
            "Cache-Control": "no-store",
            "Content-Type": Self.contentType(for: file.pathExtension),
            "Content-Length": String(length)
        ]
        if let range {
            headers["Content-Range"] = "bytes \(range.offset)-\(range.end)/\(total)"
        }
        let status = range == nil ? 200 : 206
        if request.method == "HEAD" {
            return LANServerResponse(status: status, headers: headers, mediaID: mediaID)
        }
        guard request.method == "GET" else { return Self.error(405, "不支持此请求") }
        return LANServerResponse(
            status: status, headers: headers, fileURL: file,
            fileOffset: offset, fileLength: length, mediaID: mediaID
        )
    }

    private static func streamMediaID(from request: LANServerRequest) -> String? {
        guard let path = decodedPath(request.path) else { return nil }
        let components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard components.count == 4, components[0] == "v1", components[1] == "media",
              components[3] == "stream" else { return nil }
        return components[2]
    }

    private static func deleteMediaID(from request: LANServerRequest) -> String? {
        guard let path = decodedPath(request.path) else { return nil }
        let components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard components.count == 3, components[0] == "v1", components[1] == "media" else {
            return nil
        }
        return components[2]
    }

    private func mediaURL(for media: LANServerMedia) -> URL? {
        let roots = lock.withLock { self.roots }
        for root in roots {
            if let file = canonicalFile(root), isInsideAllowedRoot(file, roots: roots),
               let candidate = self.media(for: file, roots: roots), candidate.id == media.id {
                return file
            }
            let candidate = root.appending(path: media.relativePath)
            guard let canonical = canonicalFile(candidate), isInsideAllowedRoot(canonical, roots: roots) else { continue }
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: canonical.path),
                  let size = attributes[.size] as? NSNumber,
                  let modified = attributes[.modificationDate] as? Date else { continue }
            if Self.mediaID(path: canonical.path, size: size.int64Value, modifiedAt: modified) == media.id {
                return canonical
            }
        }
        return nil
    }

    private func deleteMedia(mediaID: String) -> LANServerResponse {
        guard let media = mediaIndex()[mediaID],
              let file = deletableMediaFile(for: media) else {
            return Self.error(404, "视频不存在或已取消共享")
        }
        let allowedRoots = lock.withLock { self.roots }
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true,
              values.isSymbolicLink != true,
              isInsideAllowedRoot(file, roots: allowedRoots),
              let verified = self.media(for: file, roots: allowedRoots),
              verified.id == mediaID else {
            return Self.error(404, "视频不存在或已取消共享")
        }
        do {
            try FileManager.default.removeItem(at: file)
        } catch CocoaError.fileNoSuchFile {
            return Self.error(404, "视频不存在或已取消共享")
        } catch {
            return Self.error(500, "无法永久删除这个视频，请检查 Mac 上的文件权限。")
        }
        let callback = removeDeletedMediaState(mediaID: mediaID, file: file)
        LocalRemux.removeCache(mediaID: mediaID)
        callback?(mediaID, file)
        return LANServerResponse(status: 204)
    }

    private func removeDeletedMediaState(
        mediaID: String,
        file: URL
    ) -> (@Sendable (String, URL) -> Void)? {
        lock.withLock {
            roots.removeAll { $0.standardizedFileURL.path == file.path }
            indexedMedia.remove(mediaID)
            progress.removeValue(forKey: mediaID)
            persistLocked()
            return mediaDidDelete
        }
    }

    private func deletableMediaFile(for media: LANServerMedia) -> URL? {
        let roots = lock.withLock { self.roots }
        for root in roots {
            if let file = canonicalFile(root), isInsideAllowedRoot(file, roots: roots),
               let candidate = self.media(for: file, roots: roots), candidate.id == media.id {
                return file
            }
            let candidate = root.appending(path: media.relativePath)
            guard let values = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  let file = canonicalFile(candidate),
                  candidate.standardizedFileURL.path == file.path,
                  isInsideAllowedRoot(file, roots: roots),
                  let verified = self.media(for: file, roots: roots),
                  verified.id == media.id else {
                continue
            }
            return file
        }
        return nil
    }

    private func media(for file: URL, roots: [URL]) -> LANServerMedia? {
        guard Self.videoExtensions.contains(file.pathExtension.lowercased()) else { return nil }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        return LANServerMedia(id: Self.mediaID(path: file.path, size: size.int64Value, modifiedAt: modified),
                              name: file.lastPathComponent,
                              relativePath: relativePath(file, roots: roots),
                              size: size.int64Value,
                              modifiedAt: modified)
    }

    private func progressResponse() -> LANServerResponse {
        let media = Set(mediaIndex().keys)
        let items = lock.withLock { progress.values.filter { media.contains($0.mediaID) } }
            .sorted { $0.mediaID < $1.mediaID }
        return Self.json(200, ProgressListResponse(items: items))
    }

    private func updateProgress(_ request: LANServerRequest, device: LANServerDevice, now: Date) -> LANServerResponse {
        guard request.body.count <= 1_000_000,
              let update = try? JSONDecoder().decode(ProgressUpdate.self, from: request.body),
              update.seconds.isFinite, update.duration.isFinite,
              update.seconds >= 0, update.duration >= 0 else {
            return Self.error(400, "观看进度无效")
        }
        guard mediaIndex()[update.mediaID] != nil else { return Self.error(404, "视频不存在或未授权") }
        let clampedSeconds = update.duration > 0 ? min(update.seconds, update.duration) : update.seconds
        let completed = update.completed || (update.duration > 0 && clampedSeconds >= update.duration - 2)
        let outcome: Result<LANServerProgress, LANServerError> = lock.withLock {
            let current = progress[update.mediaID]
            let currentRevision = current?.revision ?? 0
            if (update.baseRevision ?? 0) != currentRevision {
                return .failure(.conflict)
            }
            let nextRevision = currentRevision + 1
            let record = LANServerProgress(mediaID: update.mediaID,
                                           seconds: clampedSeconds,
                                           duration: update.duration,
                                           completed: completed,
                                           revision: nextRevision,
                                           updatedAt: now,
                                           updatedBy: device.id)
            progress[update.mediaID] = record
            persistLocked()
            return .success(record)
        }
        switch outcome {
        case .success(let record):
            let callback = lock.withLock { progressDidChange }
            callback?(record.mediaID, record)
            return Self.json(200, record)
        case .failure:
            let current = lock.withLock { progress[update.mediaID] }
            return Self.json(409, ConflictResponse(error: "进度已更新", current: current))
        }
    }

    private func libraryResponse() -> LANServerResponse {
        let (revision, snapshot) = lock.withLock { (libraryRevision, librarySnapshot) }
        return libraryResponse(revision: revision, snapshot: snapshot)
    }

    private func libraryResponse(revision: Int, snapshot: LibrarySyncSnapshot) -> LANServerResponse {
        let response = LibrarySyncResponse(revision: revision, snapshot: snapshot)
        if !approvalRequired { return Self.json(200, response) }
        guard let data = try? JSONEncoder().encode(response) else { return Self.error(500, "无法读取同步数据") }
        return LANServerResponse(status: 200, headers: ["Content-Type": "application/json"], body: data)
    }

    private func updateLibrary(_ request: LANServerRequest) -> LANServerResponse {
        let decoder = approvalRequired ? JSONDecoder() : JSONDecoder.lanServer
        guard request.body.count <= 4 * 1_024 * 1_024,
              let incoming = try? decoder.decode(
                LibrarySyncSnapshot.self,
                from: request.body
              ) else {
            return Self.error(400, "同步数据无效")
        }
        let merged = mergeLibrary(incoming)
        let revision = lock.withLock { libraryRevision }
        return libraryResponse(revision: revision, snapshot: merged)
    }

    private func isInsideAllowedRoot(_ url: URL, roots: [URL]) -> Bool {
        let path = url.standardizedFileURL.path
        return roots.contains { root in
            let rootPath = root.standardizedFileURL.path
            return path == rootPath || path.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/")
        }
    }

    @discardableResult
    private func persistLocked() -> Bool {
        let state = LANServerStore.State(
            roots: roots.map(\.path).sorted(),
            devices: devices.values
                .map { LANServerStore.StoredDevice(device: $0.device, tokenHash: $0.tokenHash) }
                .sorted { $0.device.id < $1.device.id },
            progress: progress.values.sorted { $0.mediaID < $1.mediaID },
            librarySnapshot: librarySnapshot,
            libraryRevision: libraryRevision,
            trustID: approvalRequired ? trustID : nil
        )
        return store.save(state)
    }

    private static func tokenHash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func relativePath(_ url: URL, roots: [URL]) -> String {
        let path = url.standardizedFileURL.path
        for root in roots {
            let rootPath = root.standardizedFileURL.path
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            if path.hasPrefix(prefix) { return String(path.dropFirst(prefix.count)) }
        }
        return url.lastPathComponent
    }

    private func canonicalFile(_ url: URL) -> URL? {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        guard let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        return resolved
    }

    private static func canonicalRoot(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    private static func decodedPath(_ path: String) -> String? {
        guard let decoded = path.removingPercentEncoding, decoded.hasPrefix("/") else { return nil }
        let parts = decoded.split(separator: "/", omittingEmptySubsequences: true)
        guard !parts.contains("."), !parts.contains("..") else { return nil }
        return "/" + parts.joined(separator: "/")
    }

    private static func mediaID(path: String, size: Int64, modifiedAt: Date) -> String {
        let input = "\(path)\u{0}\(size)\u{0}\(modifiedAt.timeIntervalSince1970)"
        return SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func contentType(for extensionName: String) -> String {
        switch extensionName.lowercased() {
        case "mp4", "m4v": "video/mp4"
        case "mov": "video/quicktime"
        case "mkv": "video/x-matroska"
        case "webm": "video/webm"
        case "m4a": "audio/mp4"
        default: "application/octet-stream"
        }
    }

    private static let videoExtensions: Set<String> = [
        "mp4", "m4v", "mov", "mkv", "webm", "avi", "ts", "m2ts"
    ]

    private static func json<T: Encodable>(_ status: Int, _ value: T) -> LANServerResponse {
        let data = (try? JSONEncoder.lanServer.encode(value)) ?? Data("{}".utf8)
        return LANServerResponse(status: status, headers: ["Content-Type": "application/json; charset=utf-8"], body: data)
    }

    private static func error(_ status: Int, _ message: String) -> LANServerResponse {
        json(status, ErrorResponse(error: message))
    }
}

private enum LANServerRandom {
    static func token() -> String {
        UUID().uuidString + UUID().uuidString
    }
}

private actor LANMediaPreparer {
    private var inFlight: [String: Task<URL, Error>] = [:]
    private var blocked: Set<String> = []

    func prepare(_ source: URL, mediaID: String) async throws -> URL {
        guard !blocked.contains(mediaID) else { throw CancellationError() }
        if let running = inFlight[mediaID] {
            return try await running.value
        }
        let task = Task {
            try await LocalRemux.prepareCached(source, mediaID: mediaID)
        }
        inFlight[mediaID] = task
        do {
            let result = try await task.value
            inFlight.removeValue(forKey: mediaID)
            return result
        } catch {
            inFlight.removeValue(forKey: mediaID)
            throw error
        }
    }

    func beginDeletion(mediaID: String) async {
        blocked.insert(mediaID)
        guard let running = inFlight.removeValue(forKey: mediaID) else { return }
        running.cancel()
        _ = await running.result
    }

    func endDeletion(mediaID: String) {
        blocked.remove(mediaID)
    }
}

private func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
    let left = Array(lhs.utf8), right = Array(rhs.utf8)
    guard left.count == right.count else { return false }
    var difference: UInt8 = 0
    for index in left.indices { difference |= left[index] ^ right[index] }
    return difference == 0
}

private struct PairRequest: Decodable {
    let code: String
    let deviceName: String
}

private struct ConnectRequest: Decodable {
    let deviceName: String
    let deviceID: String?
    let trustID: String?
}

private struct TrustResponse: Codable {
    let confirmation: String
}

private struct PlaybackUpdate: Decodable {
    let mediaID: String
    let playing: Bool
}

private struct PendingPairing {
    enum State {
        case pending, approved, rejected
    }

    var device: LANServerDevice
    let requestedAt: Date
    let pollToken: String
    var state: State
    var token: String?
    var requestKeyHash: String?
    var confirmation: String?
}

private struct PairResponse: Encodable {
    let device: LANServerDevice
    let token: String
}

private struct PendingPairResponse: Encodable {
    let state: String
    let requestID: String
    let pollToken: String
}

private struct PendingStatusResponse: Encodable {
    let state: String
}

private struct PairStatusRequest: Decodable {
    let requestID: String
    let pollToken: String
}

private struct InfoResponse: Encodable {
    let name: String
    let protocolVersion: Int
    let requiresPairing: Bool
    let directConnect: Bool
    let trustID: String?
}

private struct MediaListResponse: Encodable {
    let items: [LANServerMedia]
}

private struct ProgressListResponse: Encodable {
    let items: [LANServerProgress]
}

private struct ProgressUpdate: Decodable {
    let mediaID: String
    let seconds: Double
    let duration: Double
    let completed: Bool
    let baseRevision: Int?
}

private struct LibrarySyncResponse: Encodable {
    let revision: Int
    let snapshot: LibrarySyncSnapshot
}

private struct ErrorResponse: Encodable {
    let error: String
}

private struct ConflictResponse: Encodable {
    let error: String
    let current: LANServerProgress?
}

private extension JSONEncoder {
    static var lanServer: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

private extension JSONDecoder {
    static var lanServer: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

private extension NSLock {
    func withLock<Result>(_ body: () throws -> Result) rethrows -> Result {
        lock()
        defer { unlock() }
        return try body()
    }
}

/// Network.framework wrapper. It deliberately binds to a TCP listener and
/// rejects non-local remote addresses before reading any request.
final class LANServer: @unchecked Sendable {
    private let handler: LANServerRequestHandler
    private let queue = DispatchQueue(label: "Guoguo.LANServer", qos: .userInitiated)
    private var listener: NWListener?
    private var listenerPort: UInt16?
    private var listenerError: String?
    private var readyWaiters: [(UUID, CheckedContinuation<UInt16, Error>)] = []
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var connectionDevices: [ObjectIdentifier: String] = [:]
    private var connectionMedia: [ObjectIdentifier: String] = [:]
    private var buffered: [ObjectIdentifier: Data] = [:]
    private var fileHandles: [ObjectIdentifier: FileHandle] = [:]

    init(handler: LANServerRequestHandler) {
        self.handler = handler
    }

    deinit { stop() }

    var port: UInt16? {
        queue.sync { listenerPort }
    }

    func start(port: UInt16 = 0) throws {
        try queue.sync {
            guard listener == nil else { return }
            let parameters = NWParameters.tcp
            let endpoint = NWEndpoint.hostPort(host: .ipv4(.any), port: NWEndpoint.Port(rawValue: port) ?? .any)
            parameters.requiredLocalEndpoint = endpoint
            let listener = try NWListener(using: parameters)
            listener.service = NWListener.Service(name: handler.deviceName, type: "_guoguo._tcp")
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                switch state {
                case .ready:
                    guard let self, let port = listener?.port?.rawValue else { return }
                    self.listenerPort = port
                    self.listenerError = nil
                    self.resumeReadyWaiters(.success(port))
                case let .waiting(error):
                    self?.listenerError = error.localizedDescription
                case let .failed(error):
                    self?.listenerPort = nil
                    self?.listenerError = error.localizedDescription
                    listener?.cancel()
                    self?.resumeReadyWaiters(
                        .failure(LANServerStartError.unavailable(error.localizedDescription))
                    )
                default:
                    break
                }
            }
            listener.start(queue: queue)
            self.listener = listener
        }
    }

    func waitUntilReady(timeout: TimeInterval = 15) async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: LANServerStartError.stopped)
                    return
                }
                if let port = self.listenerPort {
                    continuation.resume(returning: port)
                    return
                }
                let id = UUID()
                self.readyWaiters.append((id, continuation))
                self.queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                    guard let self,
                          let index = self.readyWaiters.firstIndex(where: { $0.0 == id }) else { return }
                    let waiter = self.readyWaiters.remove(at: index)
                    let message = self.listenerError
                        ?? "无法启动局域网共享，请检查本地网络权限、防火墙或网络设置。"
                    waiter.1.resume(throwing: LANServerStartError.unavailable(message))
                }
            }
        }
    }

    func stop() {
        queue.sync {
            handler.clearPendingRequests()
            listener?.cancel()
            listener = nil
            listenerPort = nil
            listenerError = nil
            resumeReadyWaiters(.failure(LANServerStartError.stopped))
            connections.values.forEach { $0.cancel() }
            connections.removeAll()
            connectionDevices.removeAll()
            connectionMedia.removeAll()
            buffered.removeAll()
            fileHandles.values.forEach { try? $0.close() }
            fileHandles.removeAll()
        }
    }

    private func resumeReadyWaiters(_ result: Result<UInt16, Error>) {
        let waiters = readyWaiters
        readyWaiters.removeAll()
        for waiter in waiters {
            waiter.1.resume(with: result)
        }
    }

    private func accept(_ connection: NWConnection) {
        connections[ObjectIdentifier(connection)] = connection
        buffered[ObjectIdentifier(connection)] = Data()
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready:
                guard let endpoint = connection.currentPath?.remoteEndpoint,
                      Self.isLocal(endpoint) else {
                    self.close(connection)
                    return
                }
                self.receive(on: connection)
            case .failed, .cancelled:
                self.close(connection)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self, weak connection] data, _, isComplete, error in
            guard let self, let connection else { return }
            if let data { self.buffered[ObjectIdentifier(connection), default: Data()].append(data) }
            if let request = self.takeRequest(for: connection) {
                Task { [weak self, weak connection] in
                    guard let self else { return }
                    let response = await self.handler.handleAsync(request)
                    self.queue.async { [weak self, weak connection] in
                        guard let self, let connection else { return }
                        self.send(response, on: connection)
                    }
                }
            } else if isComplete || error != nil {
                self.close(connection)
            } else if (self.buffered[ObjectIdentifier(connection)]?.count ?? 0) > 1_000_000 {
                self.close(connection)
            } else {
                self.receive(on: connection)
            }
        }
    }

    private func takeRequest(for connection: NWConnection) -> LANServerRequest? {
        let key = ObjectIdentifier(connection)
        guard var data = buffered[key], let separator = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let headerData = data[..<separator.lowerBound]
        guard let header = String(data: headerData, encoding: .utf8) else {
            close(connection)
            return nil
        }
        let lines = header.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: " ", maxSplits: 2).map(String.init)
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }
        let length = max(0, Int(headers["content-length"] ?? "0") ?? 0)
        guard length <= 1_000_000 else {
            close(connection)
            return nil
        }
        let bodyStart = separator.upperBound
        guard data.count >= bodyStart + length else { return nil }
        let body = Data(data[bodyStart..<(bodyStart + length)])
        data.removeSubrange(..<(bodyStart + length))
        buffered[key] = data
        return LANServerRequest(method: parts[0], target: parts[1], headers: headers, body: body)
    }

    private func send(_ response: LANServerResponse, on connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        if let deviceID = response.deviceID {
            connectionDevices[key] = deviceID
        }
        if let mediaID = response.mediaID {
            connectionMedia[key] = mediaID
        }
        let reason = HTTPReason.phrase(for: response.status)
        var headers = response.headers
        headers["Connection"] = "close"
        if headers["Content-Length"] == nil { headers["Content-Length"] = String(response.body.count) }
        let header = "HTTP/1.1 \(response.status) \(reason)\r\n" +
            headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\r\n") + "\r\n\r\n"
        connection.send(content: Data(header.utf8) + response.body, completion: .contentProcessed { [weak self, weak connection] error in
            guard let self, let connection else { return }
            if error != nil { self.close(connection) }
            else if let file = response.fileURL, response.fileLength > 0 {
                do {
                    let handle = try FileHandle(forReadingFrom: file)
                    try handle.seek(toOffset: UInt64(response.fileOffset))
                    self.fileHandles[ObjectIdentifier(connection)] = handle
                    self.sendFile(handle, remaining: response.fileLength, on: connection)
                } catch {
                    self.close(connection)
                }
            } else { self.close(connection) }
        })
    }

    private func sendFile(_ handle: FileHandle, remaining: Int64, on connection: NWConnection) {
        guard remaining > 0 else { close(connection); return }
        let length = Int(min(remaining, 256 * 1024))
        let data: Data
        do {
            data = try handle.read(upToCount: length) ?? Data()
        } catch { close(connection); return }
        guard !data.isEmpty else { close(connection); return }
        connection.send(content: data, completion: .contentProcessed { [weak self, weak connection] error in
            guard let self, let connection else { return }
            if error != nil { self.close(connection) }
            else { self.sendFile(handle, remaining: remaining - Int64(data.count), on: connection) }
        })
    }

    private func close(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        connections.removeValue(forKey: key)
        connectionDevices.removeValue(forKey: key)
        connectionMedia.removeValue(forKey: key)
        buffered.removeValue(forKey: key)
        try? fileHandles.removeValue(forKey: key)?.close()
        connection.cancel()
    }

    func disconnect(deviceID: String) {
        queue.async {
            let keys = self.connections.keys.filter { self.connectionDevices[$0] == deviceID }
            for key in keys {
                if let connection = self.connections[key] { self.close(connection) }
            }
        }
    }

    func disconnect(exceptMediaIDs valid: Set<String>) {
        queue.async {
            for (key, mediaID) in self.connectionMedia where !valid.contains(mediaID) {
                if let connection = self.connections[key] { self.close(connection) }
            }
        }
    }

    func disconnect(mediaID: String) {
        queue.async {
            let keys = self.connections.keys.filter { self.connectionMedia[$0] == mediaID }
            for key in keys {
                if let connection = self.connections[key] { self.close(connection) }
            }
        }
    }

    static func isLocal(_ endpoint: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = endpoint else { return false }
        let raw: String
        switch host {
        case let .ipv4(address): raw = "\(address)"
        case let .ipv6(address): raw = "\(address)"
        case let .name(name, _): raw = name
        @unknown default: return false
        }
        let address = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if address == "localhost" || address == "127.0.0.1" || address == "::1" { return true }
        if let octets = IPv4(address) {
            return octets[0] == 10 ||
                (octets[0] == 172 && (16...31).contains(octets[1])) ||
                (octets[0] == 192 && octets[1] == 168) ||
                (octets[0] == 169 && octets[1] == 254)
        }
        let lower = address.lowercased()
        return lower.hasPrefix("fc") || lower.hasPrefix("fd") || lower.hasPrefix("fe8") ||
            lower.hasPrefix("fe9") || lower.hasPrefix("fea") || lower.hasPrefix("feb")
    }

    private struct IPv4 {
        let octets: [Int]
        init?(_ string: String) {
            let parts = string.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 4 else { return nil }
            var values: [Int] = []
            for part in parts {
                guard let value = Int(part), (0...255).contains(value) else { return nil }
                values.append(value)
            }
            octets = values
        }
        subscript(index: Int) -> Int { octets[index] }
    }
}

private enum HTTPReason {
    static func phrase(for status: Int) -> String {
        switch status {
        case 200: "OK"
        case 202: "Accepted"
        case 204: "No Content"
        case 206: "Partial Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 409: "Conflict"
        case 410: "Gone"
        case 416: "Range Not Satisfiable"
        case 422: "Unprocessable Content"
        case 429: "Too Many Requests"
        case 500: "Internal Server Error"
        default: "Error"
        }
    }
}
