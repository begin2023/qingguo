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
    case connected
    case unavailable(String)
}

private struct LANStoredCredential: Codable, Sendable {
    let token: String
    let deviceID: String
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

    func save(_ credential: LANStoredCredential, account: String) {
        guard let data = try? JSONEncoder().encode(credential) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        if SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecItemNotFound {
            var addition = query
            addition.merge(attributes) { _, new in new }
            SecItemAdd(addition as CFDictionary, nil)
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
    let requiresPairing: Bool
    let directConnect: Bool?
}

private struct LANPairResponse: Decodable {
    let device: LANPairedDevice
    let token: String
}

private struct LANPairedDevice: Decodable {
    let id: String
    let name: String
    let pairedAt: Date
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
    private var activeToken: String?
    private var activeDeviceID: String?
    private var activeServer: LANRemoteServer?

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
        if state == .idle { state = .searching }
        let browser = NetServiceBrowser()
        browser.delegate = self
        browser.schedule(in: .main, forMode: .common)
        let serviceType = "_" + "guoguo" + "." + "_" + "tcp" + "."
        browser.searchForServices(ofType: serviceType, inDomain: "local.")
        self.browser = browser
    }

    func stop() {
        browser?.stop()
        browser = nil
        connectionTask?.cancel()
        connectionTask = nil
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
        media = []
        progress = [:]
        state = .idle
        start()
    }

    func select(_ server: LANRemoteServer) {
        selectedServerID = server.id
        message = nil
        activeToken = nil
        activeDeviceID = nil
        media = []
        progress = [:]
        connect(to: server)
    }

    func connectToSelected() {
        guard let server = selectedServer else { return }
        connect(to: server)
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
            let body = try LANJSON.encoder().encode(snapshot)
            let response = try await request(server, path: "/v1/sync", method: "POST",
                                             body: body, token: token)
            if response.status == 200 {
                let saved = try LANJSON.decoder().decode(LANLibrarySyncResponse.self, from: response.data)
                return .success(saved.snapshot)
            }
            if response.status == 401 {
                clearCredential(for: server)
                return .failure(.unauthorized)
            }
            return .failure(.server(serverMessage(response.data, fallback: "同步个人数据失败。")))
        } catch is CancellationError {
            return .failure(.offline)
        } catch {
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
        services.removeValue(forKey: key)
        resolved.removeValue(forKey: key)
        if key == selectedServerID, state == .connected {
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
        let server = LANRemoteServer(id: key, name: sender.name, host: host, port: sender.port)
        resolved[key] = server
        publishServers()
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
        let updated = resolved.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        servers = updated
        if let selectedServerID, let fresh = updated.first(where: { $0.id == selectedServerID }) {
            if case .connected = state, activeServer?.host != fresh.host || activeServer?.port != fresh.port {
                activeServerDidMove(fresh)
            } else if case .unavailable = state, credentials.load(account: fresh.id) != nil {
                connect(to: fresh)
            }
        } else if selectedServerID != nil, !updated.isEmpty {
            selectedServerID = nil
        }
        if selectedServerID == nil, let credentialServer = updated.first(where: { credentials.load(account: $0.id) != nil }) {
            select(credentialServer)
        } else if selectedServerID == nil, updated.count == 1, state != .connecting {
            select(updated[0])
        }
        if updated.isEmpty, state != .connecting {
            state = .searching
        }
    }

    private func activeServerDidMove(_ server: LANRemoteServer) {
        connect(to: server)
    }

    private func connect(to server: LANRemoteServer) {
        connectionTask?.cancel()
        state = .connecting
        message = nil
        connectionTask = Task { [weak self, server] in
            guard let self else { return }
            do {
                if let credential = self.credentials.load(account: server.id) {
                    do {
                        try await self.loadLibrary(server: server, token: credential.token)
                        return
                    } catch LANClientError.unauthorized {
                        self.credentials.delete(account: server.id)
                    }
                }
                let paired = try await self.directConnect(server: server)
                let credential = LANStoredCredential(token: paired.token, deviceID: paired.device.id)
                self.credentials.save(credential, account: server.id)
                try await self.loadLibrary(server: server, token: paired.token)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.fail(error)
            }
        }
    }

    private func loadLibrary(server: LANRemoteServer, token: String) async throws {
        let info = try await request(server, path: "/v1/info", method: "GET")
        guard info.status == 200 else {
            throw LANClientError.server(serverMessage(info.data, fallback: "Mac 服务不可用。"))
        }
        let details = try LANJSON.decoder().decode(LANInfoResponse.self, from: info.data)
        guard details.directConnect == true else {
            throw LANClientError.server("这台 Mac 的轻果版本过旧，请先更新电脑端。")
        }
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
        selectedServerID = server.id
        activeServer = server
        activeToken = token
        activeDeviceID = credentials.load(account: server.id)?.deviceID
        media = decoded.items
        progress = records
        message = nil
        state = .connected
    }

    private func directConnect(server: LANRemoteServer) async throws -> LANPairResponse {
        let deviceID = UIDevice.current.identifierForVendor?.uuidString
        let body = try LANJSON.encoder().encode([
            "deviceName": UIDevice.current.name,
            "deviceID": deviceID ?? ""
        ])
        let response = try await request(server, path: "/v1/connect", method: "POST", body: body)
        guard response.status == 200 else {
            throw LANClientError.server(serverMessage(response.data, fallback: "连接这台 Mac 失败。"))
        }
        return try LANJSON.decoder().decode(LANPairResponse.self, from: response.data)
    }

    private func clearCredential(for server: LANRemoteServer) {
        credentials.delete(account: server.id)
        activeToken = nil
        activeDeviceID = nil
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
        request.timeoutInterval = 8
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
