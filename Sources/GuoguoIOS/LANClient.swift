import Foundation
import Network
import Observation
import Security
import UIKit

struct LANRemoteServer: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let host: String
    let port: Int

    var baseURL: URL? {
        var components = URLComponents()
        components.scheme = "http"
        var normalized = host.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if normalized.hasPrefix("[") && normalized.hasSuffix("]") {
            normalized.removeFirst()
            normalized.removeLast()
        }
        if normalized.contains(":") {
            let escaped = normalized.replacingOccurrences(of: "%", with: "%25")
            components.percentEncodedHost = "[\(escaped)]"
        } else {
            components.host = normalized
        }
        components.port = port
        return components.url
    }
}

struct LANRemoteMedia: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let relativePath: String
    let size: Int64
    let modifiedAt: Date
}

struct LANRemoteProgress: Codable, Hashable, Sendable {
    let mediaID: String
    var seconds: Double
    var duration: Double
    var completed: Bool
    var revision: Int
    var updatedAt: Date
    var updatedBy: String
}

@MainActor
final class LANPlaybackPosition {
    let mediaID: String
    let serverID: String
    var record: LANRemoteProgress?

    init(mediaID: String, serverID: String, record: LANRemoteProgress?) {
        self.mediaID = mediaID
        self.serverID = serverID
        self.record = record
    }
}

enum LANClientError: LocalizedError, Equatable {
    case invalidServer
    case offline
    case unauthorized
    case invalidResponse
    case server(String)
    case conflict(LANRemoteProgress)

    var errorDescription: String? {
        switch self {
        case .invalidServer: "无法识别这台 Mac 的局域网地址。"
        case .offline: "连接不到这台 Mac。请确认电脑已唤醒、轻果已打开并开启局域网共享，手机和电脑在同一个网络。"
        case .unauthorized: "这台手机已失去访问权限，请在 Mac 轻果中重新授权。"
        case .invalidResponse: "Mac 返回了无法识别的数据。"
        case let .server(message): message
        case let .conflict(current): "另一台设备已更新观看进度（\(Int(current.seconds)) 秒）。"
        }
    }
}

enum LANConnectionState: Equatable {
    case idle
    case searching
    case connecting
    case awaitingTrust(String)
    case connected
    case unavailable(String)
}

private struct LANStoredCredential: Codable, Sendable {
    let token: String
    let deviceID: String
    var pendingUntil: Date?
}

private struct LANCredentialStore {
    private let service: String = {
        let base = "local.guomu.GuoguoPhone.lan"
        return ProcessInfo.processInfo.arguments.contains("-GuoguoUITest") ? base + ".uitests" : base
    }()

    func load(account: String) -> LANStoredCredential? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(LANStoredCredential.self, from: data)
    }

    func save(_ credential: LANStoredCredential, account: String) throws {
        let data = try JSONEncoder().encode(credential)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addition = query
            addition.merge(attributes) { _, new in new }
            status = SecItemAdd(addition as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw LANClientError.server("无法保存这台 Mac 的连接凭据，请解锁手机后重试。")
        }
    }

    func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

private enum LANJSON {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: text) { return date }
            let standard = ISO8601DateFormatter()
            standard.formatOptions = [.withInternetDateTime]
            if let date = standard.date(from: text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "无效日期")
        }
        return decoder
    }
}

private struct LANInfoResponse: Decodable {
    let name: String
    let protocolVersion: Int
    let trustID: String?
}

private struct LANTrustResponse: Decodable {
    let confirmation: String
}

private struct LANMediaListResponse: Decodable {
    let items: [LANRemoteMedia]
}

private struct LANProgressListResponse: Decodable {
    let items: [LANRemoteProgress]
}

private struct LANErrorResponse: Decodable {
    let error: String
}

private struct LANConflictResponse: Decodable {
    let error: String
    let current: LANRemoteProgress?
}

private struct LANLibrarySyncResponse: Decodable {
    let revision: Int
    let snapshot: LibrarySyncSnapshot
}

@MainActor
@Observable
final class LANPhoneClient: NSObject, @preconcurrency NetServiceBrowserDelegate, @preconcurrency NetServiceDelegate {
    private(set) var servers: [LANRemoteServer] = []
    private(set) var selectedServerID: String?
    private(set) var state: LANConnectionState = .idle
    private(set) var media: [LANRemoteMedia] = []
    private(set) var progress: [String: LANRemoteProgress] = [:]
    private(set) var message: String?
    private(set) var isDiscovering = false

    private let credentials = LANCredentialStore()
    private let session: URLSession
    private var browser: NetServiceBrowser?
    private var services: [String: NetService] = [:]
    private var resolved: [String: LANRemoteServer] = [:]
    private var connectionTask: Task<Void, Never>?
    @ObservationIgnored private var progressWrite: Task<Result<LANRemoteProgress, LANClientError>, Never>?
    @ObservationIgnored private var playbackWrite: Task<Void, Never>?
    @ObservationIgnored private var nextRetry = Date.distantPast
    private var activeToken: String?
    private var activeServer: LANRemoteServer?
    private(set) var lastSync: Date?

    override init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 30
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
        super.init()
    }

    var selectedServer: LANRemoteServer? {
        guard let selectedServerID else { return nil }
        return servers.first { $0.id == selectedServerID } ?? activeServer
    }

    func start() {
        guard !isDiscovering else { return }
        isDiscovering = true
        nextRetry = Date().addingTimeInterval(12)
        if state == .idle { state = .searching }
        #if DEBUG && targetEnvironment(simulator)
        if let value = ProcessInfo.processInfo.environment["GUOGUO_LAN_TEST_PORT"],
           let port = UInt16(value), port > 0 {
            discover(key: "fixture", host: "127.0.0.1", port: Int(port))
            return
        }
        #endif
        let browser = NetServiceBrowser()
        browser.delegate = self
        browser.schedule(in: .main, forMode: .common)
        let serviceType = "_" + "guoguo" + "." + "_" + "tcp" + "."
        browser.searchForServices(ofType: serviceType, inDomain: "local.")
        self.browser = browser
    }

    func stop() {
        browser?.delegate = nil
        browser?.stop()
        browser = nil
        connectionTask?.cancel()
        connectionTask = nil
        for service in services.values { service.delegate = nil; service.stop() }
        services.removeAll()
        resolved.removeAll()
        isDiscovering = false
        if state == .searching || state == .connecting {
            state = .idle
        }
    }

    func retryDiscovery() {
        stop()
        servers = []
        selectedServerID = nil
        activeServer = nil
        activeToken = nil
        lastSync = nil
        message = nil
        media = []
        progress = [:]
        state = .idle
        start()
    }

    func select(_ server: LANRemoteServer) {
        selectedServerID = server.id
        message = nil
        activeToken = nil
        activeServer = server
        lastSync = nil
        media = []
        progress = [:]
        connect(to: server, requestTrust: true)
    }

    func connectToSelected() {
        guard let server = selectedServer else { return }
        connect(to: server, requestTrust: true)
    }

    func reconnectIfNeeded(immediately: Bool = false) {
        if state == .idle { start(); return }
        guard immediately || Date() >= nextRetry else { return }
        if state == .searching, servers.isEmpty, !services.isEmpty || immediately {
            retryDiscovery()
            return
        }
        guard case .unavailable = state else { return }
        if servers.isEmpty { retryDiscovery(); return }
        guard let server = selectedServer, credentials.load(account: server.id) != nil else { return }
        nextRetry = Date().addingTimeInterval(8)
        if let fresh = servers.first(where: { $0.id == server.id }) {
            connect(to: fresh)
        } else {
            retryDiscovery()
        }
    }

    func reportPlayback(_ position: LANPlaybackPosition, playing: Bool) {
        guard let server = selectedServer, server.id == position.serverID, let token = activeToken else { return }
        let previous = playbackWrite
        playbackWrite = Task {
            await previous?.value
            guard let data = try? JSONSerialization.data(withJSONObject: [
                "mediaID": position.mediaID, "playing": playing
            ]) else { return }
            _ = try? await request(server, path: "/v1/playback", method: "POST", body: data, token: token)
        }
    }

    func refresh() {
        guard let server = selectedServer, let token = activeToken else { return }
        connectionTask?.cancel()
        connectionTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.loadLibrary(server: server, token: token)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.fail(error)
            }
        }
    }

    func streamURL(for media: LANRemoteMedia) -> URL? {
        guard let base = selectedServer?.baseURL, let token = activeToken else { return nil }
        var components = URLComponents(url: base.appending(path: "/v1/media/\(media.id)/stream"),
                                       resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "token", value: token)]
        return components?.url
    }

    var authorizationHeader: String? {
        activeToken.map { "Bearer \($0)" }
    }

    func progress(for mediaID: String) -> LANRemoteProgress? {
        progress[mediaID]
    }

    func deleteMedia(_ media: LANRemoteMedia) async -> Result<Void, LANClientError> {
        guard let server = selectedServer, let token = activeToken else {
            return .failure(.offline)
        }
        connectionTask?.cancel()
        connectionTask = nil
        do {
            let response = try await request(
                server,
                path: mediaPath(for: media.id),
                method: "DELETE",
                token: token
            )
            if response.status == 200 || response.status == 204 {
                self.media.removeAll { $0.id == media.id }
                progress.removeValue(forKey: media.id)
                return .success(())
            }
            if response.status == 401 {
                clearCredential(for: server)
                return .failure(.unauthorized)
            }
            return .failure(.server(serverMessage(response.data, fallback: "删除 Mac 上的视频失败。")))
        } catch is CancellationError {
            return .failure(.offline)
        } catch {
            return .failure(.offline)
        }
    }

    private func fetchProgress(server: LANRemoteServer, token: String) async throws -> [String: LANRemoteProgress] {
        let response = try await request(server, path: "/v1/progress", method: "GET", token: token)
        if response.status == 401 { throw LANClientError.unauthorized }
        guard response.status == 200 else { throw LANClientError.invalidResponse }
        let list = try LANJSON.decoder().decode(LANProgressListResponse.self, from: response.data)
        return Dictionary(list.items.map { ($0.mediaID, $0) }, uniquingKeysWith: { first, second in
            first.revision >= second.revision ? first : second
        })
    }

    func playbackPosition(for mediaID: String) async throws -> LANPlaybackPosition {
        guard let server = selectedServer, let token = activeToken else { throw LANClientError.offline }
        _ = await progressWrite?.value
        try Task.checkCancellation()
        let records = try await fetchProgress(server: server, token: token)
        try Task.checkCancellation()
        guard selectedServerID == server.id, activeToken == token else { throw LANClientError.offline }
        progress[mediaID] = records[mediaID]
        return LANPlaybackPosition(mediaID: mediaID, serverID: server.id, record: records[mediaID])
    }

    func saveProgress(
        _ position: LANPlaybackPosition, seconds: Double, duration: Double, completed: Bool,
        replacing conflict: LANRemoteProgress? = nil
    ) -> Task<Result<LANRemoteProgress, LANClientError>, Never> {
        let previous = progressWrite
        let write = Task<Result<LANRemoteProgress, LANClientError>, Never> {
            _ = await previous?.value
            guard let server = selectedServer, server.id == position.serverID,
                  let token = activeToken else { return .failure(.offline) }
            if conflict == nil, let record = position.record, record.completed == completed,
               abs(record.seconds - seconds) < 0.01, abs(record.duration - duration) < 0.01 {
                return .success(record)
            }
            let result = await postProgress(
                server: server, token: token, mediaID: position.mediaID,
                seconds: seconds, duration: duration, completed: completed,
                baseRevision: conflict?.revision ?? position.record?.revision ?? 0
            )
            if case .success(let saved) = result { position.record = saved }
            return result
        }
        progressWrite = write
        return write
    }

    private func postProgress(
        server: LANRemoteServer, token: String, mediaID: String,
        seconds: Double, duration: Double, completed: Bool, baseRevision: Int
    ) async -> Result<LANRemoteProgress, LANClientError> {
        do {
            let payload: [String: Any] = [
                "mediaID": mediaID,
                "seconds": seconds,
                "duration": duration,
                "completed": completed,
                "baseRevision": baseRevision
            ]
            let body = try JSONSerialization.data(withJSONObject: payload)
            let response = try await request(server, path: "/v1/progress", method: "POST", body: body, token: token)
            guard selectedServerID == server.id, activeToken == token else { return .failure(.offline) }
            if response.status == 200 {
                let saved = try LANJSON.decoder().decode(LANRemoteProgress.self, from: response.data)
                guard saved.mediaID == mediaID else { return .failure(.invalidResponse) }
                progress[mediaID] = saved
                return .success(saved)
            }
            if response.status == 409 {
                let conflict = try LANJSON.decoder().decode(LANConflictResponse.self, from: response.data)
                if let current = conflict.current, current.mediaID == mediaID {
                    progress[mediaID] = current
                    return .failure(.conflict(current))
                }
            }
            if response.status == 401 {
                clearCredential(for: server)
                message = LANClientError.unauthorized.localizedDescription
                return .failure(.unauthorized)
            }
            return .failure(.server(serverMessage(response.data, fallback: "保存观看进度失败。")))
        } catch {
            return .failure(.offline)
        }
    }

    func exchangeLibrary(
        _ snapshot: LibrarySyncSnapshot
    ) async -> Result<LibrarySyncSnapshot, LANClientError> {
        guard let server = selectedServer, let token = activeToken else {
            return .failure(.offline)
        }
        do {
            let body = try JSONEncoder().encode(snapshot)
            let response = try await request(server, path: "/v1/sync", method: "POST",
                                             body: body, token: token)
            guard selectedServerID == server.id, activeToken == token else { return .failure(.offline) }
            if response.status == 200 {
                let saved = try JSONDecoder().decode(LANLibrarySyncResponse.self, from: response.data)
                lastSync = Date()
                message = nil
                return .success(saved.snapshot)
            }
            if response.status == 401 {
                clearCredential(for: server)
                return .failure(.unauthorized)
            }
            let error = LANClientError.server(serverMessage(response.data, fallback: "同步个人数据失败。"))
            message = error.localizedDescription
            return .failure(error)
        } catch is CancellationError {
            return .failure(.offline)
        } catch {
            if selectedServerID == server.id, activeToken == token, !Task.isCancelled {
                fail(error)
                nextRetry = Date().addingTimeInterval(3)
            }
            return .failure(.offline)
        }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        let key = key(for: service)
        services[key] = service
        service.delegate = self
        service.resolve(withTimeout: 3)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        let key = key(for: service)
        services.removeValue(forKey: key)?.delegate = nil
        if let removed = resolved.removeValue(forKey: key), removed.id == selectedServerID {
            connectionTask?.cancel()
            state = .unavailable("这台 Mac 当前不在线，请确认电脑已唤醒并保持轻果运行。")
        }
        publishServers()
    }

    func netServiceBrowserDidStopSearch(_ browser: NetServiceBrowser) {
        isDiscovering = false
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        isDiscovering = false
        fail(LANClientError.server("无法搜索局域网设备，请检查本地网络权限。"))
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard sender.port > 0, let host = sender.hostName, !host.isEmpty else { return }
        let key = key(for: sender)
        guard services[key] === sender else { return }
        discover(key: key, host: host, port: sender.port, service: sender)
    }

    private func discover(key: String, host: String, port: Int, service: NetService? = nil) {
        let candidate = LANRemoteServer(id: key, name: key, host: host, port: port)
        Task {
            do {
                let info = try await serverInfo(candidate)
                guard isDiscovering, service == nil || services[key] === service,
                      let id = info.trustID else { return }
                #if DEBUG && targetEnvironment(simulator)
                if let expected = ProcessInfo.processInfo.environment["GUOGUO_LAN_TEST_SERVER_ID"],
                   expected != id { return }
                #endif
                resolved[key] = LANRemoteServer(id: id, name: info.name, host: host, port: port)
                publishServers()
                #if DEBUG && targetEnvironment(simulator)
                if key == "fixture", !ProcessInfo.processInfo.arguments.contains("-GuoguoUITestLAN"),
                   selectedServerID == nil, let fixture = resolved[key] {
                    select(fixture)
                }
                #endif
            } catch {
                guard isDiscovering, service == nil || services[key] === service, servers.isEmpty else { return }
                fail(error)
            }
        }
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        let key = key(for: sender)
        if services[key] == nil {
            resolved.removeValue(forKey: key)
            publishServers()
        }
    }

    private func key(for service: NetService) -> String {
        "\(service.name)|\(service.type)|\(service.domain)"
    }

    private func publishServers() {
        let unique = Dictionary(resolved.values.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        let updated = unique.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        servers = updated
        if let selectedServerID, let fresh = updated.first(where: { $0.id == selectedServerID }) {
            if state == .connected && (activeServer?.host != fresh.host || activeServer?.port != fresh.port) {
                connect(to: fresh)
            } else if credentials.load(account: fresh.id) != nil {
                switch state {
                case .unavailable, .searching, .idle: connect(to: fresh)
                default: break
                }
            }
        } else if selectedServerID != nil, !updated.isEmpty {
            selectedServerID = nil
        }
        if selectedServerID == nil, let credentialServer = updated.first(where: { credentials.load(account: $0.id) != nil }) {
            connect(to: credentialServer)
        }
        if updated.isEmpty, state != .connecting {
            state = .searching
        }
    }

    private func connect(to server: LANRemoteServer, requestTrust: Bool = false) {
        connectionTask?.cancel()
        selectedServerID = server.id
        activeServer = server
        state = .connecting
        message = nil
        connectionTask = Task { [weak self, server] in
            guard let self else { return }
            do {
                let info = try await self.serverInfo(server)
                guard info.trustID == server.id else { throw LANClientError.invalidServer }
                try Task.checkCancellation()
                if let credential = self.credentials.load(account: server.id) {
                    do {
                        try await self.loadLibrary(server: server, token: credential.token)
                        return
                    } catch LANClientError.unauthorized {
                        try Task.checkCancellation()
                        if !requestTrust, let until = credential.pendingUntil, until > Date() {
                            try await self.requestTrust(on: server)
                            return
                        }
                        if !requestTrust {
                            self.clearCredential(for: server)
                            return
                        }
                    }
                }
                guard requestTrust else { throw LANClientError.unauthorized }
                try await self.requestTrust(on: server)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.fail(error)
            }
        }
    }

    private func serverInfo(_ server: LANRemoteServer) async throws -> LANInfoResponse {
        let info = try await request(server, path: "/v1/info", method: "GET")
        guard info.status == 200 else {
            throw LANClientError.server(serverMessage(info.data, fallback: "Mac 服务不可用。"))
        }
        let details = try LANJSON.decoder().decode(LANInfoResponse.self, from: info.data)
        guard details.protocolVersion >= 3, let id = details.trustID, UUID(uuidString: id) != nil else {
            throw LANClientError.server("这台 Mac 的轻果版本过旧，请先更新电脑端。")
        }
        return details
    }

    private func loadLibrary(server: LANRemoteServer, token: String) async throws {
        let list = try await request(server, path: "/v1/media", method: "GET", token: token)
        if list.status == 401 {
            throw LANClientError.unauthorized
        }
        guard list.status == 200 else {
            throw LANClientError.server(serverMessage(list.data, fallback: "读取 Mac 视频列表失败。"))
        }
        let decoded = try LANJSON.decoder().decode(LANMediaListResponse.self, from: list.data)
        _ = await progressWrite?.value
        let records = try await fetchProgress(server: server, token: token)
        try Task.checkCancellation()
        if var stored = credentials.load(account: server.id), stored.pendingUntil != nil, stored.token == token {
            stored.pendingUntil = nil
            try credentials.save(stored, account: server.id)
        }
        selectedServerID = server.id
        activeServer = server
        activeToken = token
        media = decoded.items
        progress = records
        message = nil
        state = .connected
    }

    private func requestTrust(on server: LANRemoteServer) async throws {
        var credential = credentials.load(account: server.id) ?? LANStoredCredential(
            token: UUID().uuidString + UUID().uuidString, deviceID: UUID().uuidString
        )
        let deadline = Date().addingTimeInterval(115)
        credential.pendingUntil = deadline
        try credentials.save(credential, account: server.id)
        let body = try LANJSON.encoder().encode([
            "deviceName": UIDevice.current.name,
            "deviceID": credential.deviceID,
            "trustID": server.id
        ])
        while Date() < deadline {
            try Task.checkCancellation()
            let response = try await request(server, path: "/v1/connect", method: "POST",
                                             body: body, token: credential.token)
            try Task.checkCancellation()
            if response.status == 204 {
                try await loadLibrary(server: server, token: credential.token)
                return
            }
            guard response.status == 202 else {
                if response.status == 403 { credentials.delete(account: server.id) }
                throw LANClientError.server(serverMessage(response.data, fallback: "连接这台 Mac 失败。"))
            }
            let waiting = try LANJSON.decoder().decode(LANTrustResponse.self, from: response.data)
            state = .awaitingTrust(waiting.confirmation)
            try await Task.sleep(for: .milliseconds(1250))
        }
        throw LANClientError.server("信任请求已超时，请重新选择这台 Mac。")
    }

    private func clearCredential(for server: LANRemoteServer) {
        credentials.delete(account: server.id)
        activeToken = nil
        lastSync = nil
        media = []
        progress = [:]
        state = .unavailable(LANClientError.unauthorized.localizedDescription)
        message = LANClientError.unauthorized.localizedDescription
    }

    private func fail(_ error: Error) {
        if let clientError = error as? LANClientError {
            switch clientError {
            case .unauthorized:
                state = .unavailable(clientError.localizedDescription)
            default:
                state = .unavailable(clientError.localizedDescription)
            }
            message = clientError.localizedDescription
        } else if error is URLError {
            state = .unavailable(LANClientError.offline.localizedDescription)
            message = LANClientError.offline.localizedDescription
        } else {
            state = .unavailable(error.localizedDescription)
            message = error.localizedDescription
        }
    }

    private struct HTTPResponse {
        let status: Int
        let data: Data
    }

    private func request(_ server: LANRemoteServer, path: String, method: String,
                         body: Data? = nil, token: String? = nil) async throws -> HTTPResponse {
        guard let base = server.baseURL, let url = URL(string: path, relativeTo: base)?.absoluteURL else {
            throw LANClientError.invalidServer
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = path == "/v1/sync" ? 2 : 8
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw LANClientError.invalidResponse }
            return HTTPResponse(status: http.statusCode, data: data)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as LANClientError {
            throw error
        } catch {
            throw LANClientError.offline
        }
    }

    private func serverMessage(_ data: Data, fallback: String) -> String {
        (try? JSONDecoder().decode(LANErrorResponse.self, from: data))?.error ?? fallback
    }

    private func mediaPath(for mediaID: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let encoded = mediaID.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return "/v1/media/\(encoded)"
    }
}
