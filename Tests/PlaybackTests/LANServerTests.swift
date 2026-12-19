#if os(macOS)
import Foundation
import Network
import Testing
@testable import HongguoMac

struct LANServerTests {
    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "guoguo-lan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func pair(_ handler: LANServerRequestHandler, code: String, name: String = "测试 iPhone") throws -> String {
        let body = try JSONSerialization.data(withJSONObject: ["code": code, "deviceName": name])
        let response = handler.handle(LANServerRequest(method: "POST", target: "/v1/pair", body: body))
        #expect(response.status == 200)
        let object = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        return try #require(object["token"] as? String)
    }

    private func connect(_ handler: LANServerRequestHandler, id: String = UUID().uuidString,
                         name: String = "直连 iPhone") throws -> (token: String, deviceID: String) {
        let body = try JSONSerialization.data(withJSONObject: [
            "deviceID": id,
            "deviceName": name
        ])
        let response = handler.handle(LANServerRequest(method: "POST", target: "/v1/connect", body: body))
        #expect(response.status == 200)
        let object = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        let device = try #require(object["device"] as? [String: Any])
        return (try #require(object["token"] as? String),
                try #require(device["id"] as? String))
    }

    private func auth(_ token: String, method: String = "GET", path: String, body: Data = Data(),
                      headers: [String: String] = [:]) -> LANServerRequest {
        var values = headers
        values["Authorization"] = "Bearer \(token)"
        return LANServerRequest(method: method, target: path, headers: values, body: body)
    }

    private func mediaItems(_ response: LANServerResponse) throws -> [[String: Any]] {
        let object = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        return try #require(object["items"] as? [[String: Any]])
    }

    @Test func pairingIsOneTimeExpiringAndLimited() throws {
        let handler = LANServerRequestHandler(store: .memory)
        let now = Date(timeIntervalSince1970: 1_000)
        let code = handler.issuePairingCode(now: now)
        #expect(code.count == 6)
        #expect(handler.currentPairingCode == nil)

        let wrong = try JSONSerialization.data(withJSONObject: ["code": "000000", "deviceName": "x"])
        if code != "000000" {
            #expect(handler.handle(LANServerRequest(method: "POST", target: "/v1/pair", body: wrong), now: now).status == 403)
        }
        let body = try JSONSerialization.data(withJSONObject: ["code": code, "deviceName": "x"])
        #expect(handler.handle(LANServerRequest(method: "POST", target: "/v1/pair", body: body), now: now).status == 200)
        #expect(handler.handle(LANServerRequest(method: "POST", target: "/v1/pair", body: body), now: now).status == 403)
        #expect(handler.pairedDevices.count == 1)

        let expiredCode = handler.issuePairingCode(now: now)
        let expired = try JSONSerialization.data(withJSONObject: ["code": expiredCode, "deviceName": "y"])
        #expect(handler.handle(LANServerRequest(method: "POST", target: "/v1/pair", body: expired), now: now.addingTimeInterval(301)).status == 410)
    }

    @Test func directConnectNeedsNoPairingCodeAndReusesDeviceID() throws {
        let handler = LANServerRequestHandler(deviceName: "客厅 Mac", store: .memory)
        let info = handler.handle(LANServerRequest(method: "GET", target: "/v1/info"))
        let object = try #require(JSONSerialization.jsonObject(with: info.body) as? [String: Any])
        #expect(object["protocolVersion"] as? Int == 2)
        #expect(object["requiresPairing"] as? Bool == false)
        #expect(object["directConnect"] as? Bool == true)

        let id = UUID().uuidString
        let first = try connect(handler, id: id, name: "卧室 iPhone")
        let second = try connect(handler, id: id, name: "卧室 iPhone 改名")
        #expect(first.deviceID == id)
        #expect(second.deviceID == id)
        #expect(first.token != second.token)
        #expect(handler.pairedDevices.count == 1)
        #expect(handler.pairedDevices.first?.name == "卧室 iPhone 改名")
        #expect(handler.handle(auth(first.token, path: "/v1/media")).status == 401)
        #expect(handler.handle(auth(second.token, path: "/v1/media")).status == 200)
    }

    @Test func trustSurvivesRestartAndRejectsImpersonationAndRevocation() throws {
        let folder = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LANServerStore(directory: folder)
        let legacy = LANServerRequestHandler(store: store)
        let old = try connect(legacy)
        let time = Date(timeIntervalSince1970: 1_800_000_000.125)
        var snapshot = LibrarySyncSnapshot.empty
        snapshot.search = .init(terms: ["保存"], updatedAt: time)
        legacy.mergeLibrary(snapshot)
        let server = LANServerRequestHandler(requiresApproval: true, store: store)
        #expect(server.currentLibrarySnapshot == snapshot)
        #expect(server.pairedDevices.isEmpty)
        #expect(server.handle(auth(old.token, path: "/v1/sync")).status == 401)
        let info = server.handle(LANServerRequest(method: "GET", target: "/v1/info"))
        let details = try #require(JSONSerialization.jsonObject(with: info.body) as? [String: Any])
        let trustID = try #require(details["trustID"] as? String)
        let phone = UUID().uuidString
        let key = UUID().uuidString + UUID().uuidString
        let body = try JSONEncoder().encode(["deviceID": phone, "deviceName": "iPhone", "trustID": trustID])
        let request = auth(key, method: "POST", path: "/v1/connect", body: body)
        let otherKey = UUID().uuidString + UUID().uuidString
        let other = auth(otherKey, method: "POST", path: "/v1/connect", body: body)
        #expect(server.handle(LANServerRequest(method: "POST", target: "/v1/connect", body: body)).status == 403)
        let waiting = server.handle(request)
        #expect(waiting.status == 202)
        #expect(server.handle(request) == waiting)
        #expect(server.handle(other).status == 409)
        #expect(server.pendingDevices.count == 1)
        #expect(server.pendingDevices.first?.confirmation?.count == 4)
        #expect(server.handle(auth(key, path: "/v1/media")).status == 401)
        #expect(server.handle(auth(key, path: "/v1/sync")).status == 401)
        #expect(server.approvePending(id: phone) != nil)
        let restored = LANServerRequestHandler(deviceName: "改名后的 Mac", requiresApproval: true, store: store)
        #expect(restored.handle(request).status == 204)
        #expect(restored.handle(other).status == 403)
        #expect(restored.pairedDevices.map(\.id) == [phone])
        #expect(restored.pendingDevices.isEmpty)
        #expect(restored.handle(auth(key, path: "/v1/media")).status == 200)
        #expect(!String(decoding: try Data(contentsOf: #require(store.url)), as: UTF8.self).contains(key))
        snapshot.search = .init(terms: ["同步"], updatedAt: time.addingTimeInterval(0.25))
        let write = auth(key, method: "POST", path: "/v1/sync", body: try JSONEncoder().encode(snapshot))
        #expect(restored.handle(write).status == 200)
        #expect(restored.currentLibrarySnapshot == snapshot)
        restored.revokeDevice(id: phone)
        #expect(restored.handle(auth(key, path: "/v1/sync")).status == 401)
        #expect(restored.handle(request).status == 202)
        restored.rejectPending(id: phone)
        #expect(restored.handle(request).status == 403)
        #expect(restored.pairedDevices.isEmpty)
        #expect(restored.pendingDevices.isEmpty)
        let afterRevoke = LANServerRequestHandler(requiresApproval: true, store: store)
        #expect(afterRevoke.handle(auth(key, path: "/v1/media")).status == 401)
    }

    @Test func syncMergesPerItemAndKeepsTombstones() throws {
        let handler = LANServerRequestHandler(store: .memory)
        let phone = try connect(handler, name: "同步 iPhone")
        let older = Date(timeIntervalSince1970: 1_000)
        let newer = Date(timeIntervalSince1970: 2_000)
        let drama = Drama(id: "drama-1", title: "测试短剧", cover: "cover", count: 3)
        let progress = ProgressRecord(
            drama: drama, episode: 2, seconds: 42, duration: 90, updatedAt: older
        )
        let first = LibrarySyncSnapshot(
            favorites: [.init(id: drama.id, value: drama, updatedAt: older)],
            follows: [],
            history: [.init(id: drama.id, value: progress, updatedAt: older)],
            search: LibrarySearchSync(terms: ["总裁"], updatedAt: older)
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let posted = handler.handle(auth(
            phone.token, method: "POST", path: "/v1/sync", body: try encoder.encode(first)
        ))
        #expect(posted.status == 200)
        let merged = try #require(JSONSerialization.jsonObject(with: posted.body) as? [String: Any])
        #expect(merged["revision"] as? Int == 1)

        let removed = LibrarySyncSnapshot(
            favorites: [.init(id: drama.id, value: nil, updatedAt: newer)],
            follows: [],
            history: [.init(id: drama.id, value: nil, updatedAt: newer)],
            search: LibrarySearchSync(terms: [], updatedAt: newer)
        )
        let removedResponse = handler.handle(auth(
            phone.token, method: "POST", path: "/v1/sync", body: try encoder.encode(removed)
        ))
        #expect(removedResponse.status == 200)
        #expect(handler.currentLibrarySnapshot.favorites.first?.deleted == true)
        #expect(handler.currentLibrarySnapshot.history.first?.deleted == true)
        #expect(handler.currentLibrarySnapshot.search.terms.isEmpty)

        let stale = handler.handle(auth(
            phone.token, method: "POST", path: "/v1/sync", body: try encoder.encode(first)
        ))
        #expect(stale.status == 200)
        #expect(handler.currentLibrarySnapshot.favorites.first?.deleted == true)
        #expect(handler.currentLibrarySnapshot.history.first?.deleted == true)
        #expect(handler.currentLibrarySnapshot.search.terms.isEmpty)

        let get = handler.handle(auth(phone.token, path: "/v1/sync"))
        #expect(get.status == 200)
        let fetched = try JSONSerialization.jsonObject(with: get.body) as? [String: Any]
        #expect(fetched?["revision"] as? Int == 2)
    }

    @Test func pairingLocksAfterRepeatedFailures() throws {
        let handler = LANServerRequestHandler(store: .memory)
        let now = Date(timeIntervalSince1970: 2_000)
        let code = handler.issuePairingCode(now: now)
        let wrongCode = code == "000000" ? "111111" : "000000"
        let wrong = try JSONSerialization.data(withJSONObject: ["code": wrongCode, "deviceName": "x"])
        for _ in 0..<5 {
            #expect(handler.handle(LANServerRequest(method: "POST", target: "/v1/pair", body: wrong), now: now).status == 403)
        }
        let correct = try JSONSerialization.data(withJSONObject: ["code": code, "deviceName": "x"])
        #expect(handler.handle(LANServerRequest(method: "POST", target: "/v1/pair", body: correct), now: now).status == 429)
    }

    @Test func pendingPairingRequiresMacApproval() throws {
        let handler = LANServerRequestHandler(requiresApproval: true, store: .memory)
        let code = handler.issuePairingCode()
        let request = try JSONSerialization.data(withJSONObject: ["code": code, "deviceName": "等待中的 iPhone"])
        let pairResponse = handler.handle(LANServerRequest(method: "POST", target: "/v1/pair", body: request))
        #expect(pairResponse.status == 202)
        let pending = try #require(JSONSerialization.jsonObject(with: pairResponse.body) as? [String: Any])
        let requestID = try #require(pending["requestID"] as? String)
        let pollToken = try #require(pending["pollToken"] as? String)
        #expect(handler.pairedDevices.isEmpty)
        #expect(handler.pendingDevices.map(\.name) == ["等待中的 iPhone"])

        let statusBody = try JSONSerialization.data(withJSONObject: ["requestID": requestID, "pollToken": pollToken])
        let waiting = handler.handle(LANServerRequest(method: "POST", target: "/v1/pair/status", body: statusBody))
        #expect(waiting.status == 202)
        let approved = try #require(handler.approvePending(id: requestID))
        let status = handler.handle(LANServerRequest(method: "POST", target: "/v1/pair/status", body: statusBody))
        #expect(status.status == 200)
        let credential = try #require(JSONSerialization.jsonObject(with: status.body) as? [String: Any])
        #expect(credential["token"] as? String == approved.token)
        #expect(handler.pairedDevices.map(\.id) == [approved.device.id])
        #expect(handler.pendingDevices.isEmpty)
        #expect(handler.handle(auth(approved.token, path: "/v1/media")).status == 200)
    }

    @Test func mediaRequiresAuthAndStaysInsideRoot() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let movie = root.appending(path: "inside.mp4")
        try Data("0123456789".utf8).write(to: movie)
        let outside = root.deletingLastPathComponent().appending(path: "outside-\(UUID().uuidString).mp4")
        try Data("secret".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: root.appending(path: "escape.mp4"), withDestinationURL: outside)
        let handler = LANServerRequestHandler(roots: [root], store: .memory)

        #expect(handler.handle(LANServerRequest(method: "GET", target: "/v1/media")).status == 401)
        let code = handler.issuePairingCode()
        let token = try pair(handler, code: code)
        let response = handler.handle(auth(token, path: "/v1/media"))
        #expect(response.status == 200)
        #expect(response.deviceID == handler.pairedDevices.first?.id)
        let object = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        let items = try #require(object["items"] as? [[String: Any]])
        #expect(items.count == 1)
        #expect(items.first?["name"] as? String == "inside.mp4")
        #expect(items.first?["id"] as? String != nil)
        let id = try #require(items.first?["id"] as? String)
        #expect(handler.handle(auth(token, path: "/v1/media/\(id)/stream")).status == 200)
        #expect(handler.handle(auth(token, path: "/v1/media/../../outside-\(UUID().uuidString).mp4/stream")).status == 400)
        #expect(handler.handle(auth(token, path: "/v1/media/not-a-media/stream")).status == 404)
    }

    @Test func rangeResponsesAndHead() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("0123456789".utf8).write(to: root.appending(path: "clip.mp4"))
        let handler = LANServerRequestHandler(roots: [root], store: .memory)
        let token = try pair(handler, code: handler.issuePairingCode())
        let list = handler.handle(auth(token, path: "/v1/media"))
        let object = try #require(JSONSerialization.jsonObject(with: list.body) as? [String: Any])
        let items = try #require(object["items"] as? [[String: Any]])
        let id = try #require(items.first?["id"] as? String)
        let path = "/v1/media/\(id)/stream"

        let full = handler.handle(auth(token, path: path))
        #expect(full.status == 200)
        #expect(full.headers["Content-Length"] == "10")
        #expect(full.headers["Cache-Control"] == "no-store")
        #expect(full.fileOffset == 0 && full.fileLength == 10)
        #expect(full.mediaID == id)

        let partial = handler.handle(auth(token, path: path, headers: ["Range": "bytes=2-5"]))
        #expect(partial.status == 206)
        #expect(partial.headers["Content-Range"] == "bytes 2-5/10")
        #expect(partial.fileOffset == 2 && partial.fileLength == 4)

        let suffix = handler.handle(auth(token, path: path, headers: ["Range": "bytes=-3"]))
        #expect(suffix.status == 206)
        #expect(suffix.headers["Content-Range"] == "bytes 7-9/10")

        let open = handler.handle(auth(token, path: path, headers: ["Range": "bytes=8-"]))
        #expect(open.status == 206)
        #expect(open.fileLength == 2)

        let invalid = handler.handle(auth(token, path: path, headers: ["Range": "bytes=20-30"]))
        #expect(invalid.status == 416)
        #expect(invalid.headers["Content-Range"] == "bytes */10")
        let head = handler.handle(auth(token, method: "HEAD", path: path))
        #expect(head.status == 200)
        #expect(head.headers["Content-Length"] == "10")
        #expect(head.headers["Cache-Control"] == "no-store")
        #expect(head.fileURL == nil)
    }

    @Test func progressRejectsStaleRevisionAndRevokedDevice() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("0123456789".utf8).write(to: root.appending(path: "clip.mp4"))
        let handler = LANServerRequestHandler(roots: [root], store: .memory)
        let token = try pair(handler, code: handler.issuePairingCode())
        let list = handler.handle(auth(token, path: "/v1/media"))
        let object = try #require(JSONSerialization.jsonObject(with: list.body) as? [String: Any])
        let items = try #require(object["items"] as? [[String: Any]])
        let id = try #require(items.first?["id"] as? String)

        func update(base: Int?, seconds: Double) throws -> LANServerResponse {
            var payload: [String: Any] = [
                "mediaID": id, "seconds": seconds, "duration": 10, "completed": false
            ]
            if let base { payload["baseRevision"] = base }
            let body = try JSONSerialization.data(withJSONObject: payload)
            return handler.handle(auth(token, method: "POST", path: "/v1/progress", body: body))
        }

        let first = try update(base: 0, seconds: 4)
        #expect(first.status == 200)
        let saved = try #require(JSONSerialization.jsonObject(with: first.body) as? [String: Any])
        #expect(saved["seconds"] as? Double == 4)
        #expect(saved["revision"] as? Int == 1)
        #expect(try update(base: 0, seconds: 2).status == 409)
        #expect(try update(base: 1, seconds: 2).status == 200)
        let stale = handler.handle(auth(token, method: "POST", path: "/v1/progress", body: try JSONSerialization.data(withJSONObject: [
            "mediaID": id, "seconds": 8, "duration": 10, "completed": false
        ])))
        #expect(stale.status == 409)

        handler.revokeAllDevices()
        #expect(handler.handle(auth(token, path: "/v1/media")).status == 401)
    }

    @Test func onlyPrivateOrLoopbackEndpointsAreAccepted() {
        let port = NWEndpoint.Port(rawValue: 1)!
        #expect(LANServer.isLocal(.hostPort(host: .ipv4(IPv4Address("192.168.1.20")!), port: port)))
        #expect(LANServer.isLocal(.hostPort(host: .ipv4(IPv4Address("10.0.0.2")!), port: port)))
        #expect(LANServer.isLocal(.hostPort(host: .ipv4(IPv4Address("172.20.0.2")!), port: port)))
        #expect(LANServer.isLocal(.hostPort(host: .ipv4(IPv4Address("127.0.0.1")!), port: port)))
        #expect(LANServer.isLocal(.hostPort(host: .ipv6(IPv6Address("::1")!), port: port)))
        #expect(LANServer.isLocal(.hostPort(host: .ipv6(IPv6Address("fe80::1")!), port: port)))
        #expect(!LANServer.isLocal(.hostPort(host: .ipv4(IPv4Address("8.8.8.8")!), port: port)))
        #expect(!LANServer.isLocal(.hostPort(host: .ipv6(IPv6Address("2001:4860:4860::8888")!), port: port)))
    }

    @Test func listenerServesInfoAndStops() async throws {
        let handler = LANServerRequestHandler(deviceName: "测试 Mac", store: .memory)
        let server = LANServer(handler: handler)
        try server.start()
        defer { server.stop() }
        let boundPort = try await server.waitUntilReady()
        let response = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(boundPort)/v1/info")!)
        #expect((response.1 as? HTTPURLResponse)?.statusCode == 200)
        let info = try JSONSerialization.jsonObject(with: response.0) as? [String: Any]
        #expect(info?["name"] as? String == "测试 Mac")
        server.stop()
        #expect(server.port == nil)
    }

    @Test func listenerStreamsAuthorizedRange() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("0123456789".utf8).write(to: root.appending(path: "clip.mp4"))
        let handler = LANServerRequestHandler(roots: [root], store: .memory)
        let token = try pair(handler, code: handler.issuePairingCode())
        let list = handler.handle(auth(token, path: "/v1/media"))
        let object = try #require(JSONSerialization.jsonObject(with: list.body) as? [String: Any])
        let items = try #require(object["items"] as? [[String: Any]])
        let id = try #require(items.first?["id"] as? String)
        let server = LANServer(handler: handler)
        try server.start()
        defer { server.stop() }
        var port: UInt16?
        for _ in 0..<50 {
            port = server.port
            if port != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let boundPort = try #require(port)
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(boundPort)/v1/media/\(id)/stream")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("bytes=2-5", forHTTPHeaderField: "Range")
        let response = try await URLSession.shared.data(for: request)
        #expect((response.1 as? HTTPURLResponse)?.statusCode == 206)
        #expect(response.0 == Data("2345".utf8))
    }

    @Test func listenerStreamsLargeRangeInChunks() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data((0..<700_000).map { UInt8(truncatingIfNeeded: $0) })
        try payload.write(to: root.appending(path: "large.mp4"))
        let handler = LANServerRequestHandler(roots: [root], store: .memory)
        let token = try pair(handler, code: handler.issuePairingCode())
        let list = handler.handle(auth(token, path: "/v1/media"))
        let object = try #require(JSONSerialization.jsonObject(with: list.body) as? [String: Any])
        let items = try #require(object["items"] as? [[String: Any]])
        let id = try #require(items.first?["id"] as? String)
        let server = LANServer(handler: handler)
        try server.start()
        defer { server.stop() }
        var port: UInt16?
        for _ in 0..<50 {
            port = server.port
            if port != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let boundPort = try #require(port)
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(boundPort)/v1/media/\(id)/stream")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("bytes=100-699999", forHTTPHeaderField: "Range")
        let response = try await URLSession.shared.data(for: request)
        #expect((response.1 as? HTTPURLResponse)?.statusCode == 206)
        #expect(response.0.count == 699_900)
        #expect(response.0 == payload.subdata(in: 100..<700_000))
    }

    @Test func deleteClosesAnActiveStreamForTheSameMedia() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data(repeating: 0x5a, count: 16 * 1_024 * 1_024)
        try payload.write(to: root.appending(path: "long.mp4"))
        let handler = LANServerRequestHandler(roots: [root], store: .memory)
        let token = try pair(handler, code: handler.issuePairingCode())
        let list = handler.handle(auth(token, path: "/v1/media"))
        let id = try #require(try mediaItems(list).first?["id"] as? String)
        let server = LANServer(handler: handler)
        try server.start()
        defer { server.stop() }
        let port = try await server.waitUntilReady()
        handler.setMediaDidDelete { [weak server] mediaID, _ in
            server?.disconnect(mediaID: mediaID)
        }

        var streamRequest = URLRequest(
            url: URL(string: "http://127.0.0.1:\(port)/v1/media/\(id)/stream")!
        )
        streamRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (bytes, response) = try await URLSession.shared.bytes(for: streamRequest)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)

        var received = 0
        var deletionStatus: Int?
        do {
            for try await _ in bytes {
                received += 1
                if deletionStatus == nil {
                    var deleteRequest = URLRequest(
                        url: URL(string: "http://127.0.0.1:\(port)/v1/media/\(id)")!
                    )
                    deleteRequest.httpMethod = "DELETE"
                    deleteRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    let (_, deleteResponse) = try await URLSession.shared.data(for: deleteRequest)
                    deletionStatus = (deleteResponse as? HTTPURLResponse)?.statusCode
                }
            }
        } catch {
            #expect(deletionStatus == 204)
        }
        #expect(deletionStatus == 204)
        #expect(received < payload.count)
    }

    @Test func persistedDevicesAndProgressSurviveRestartWithoutPlainTokens() throws {
        let root = try temporaryRoot()
        let directory = try temporaryRoot()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: directory)
        }
        try Data("0123456789".utf8).write(to: root.appending(path: "clip.mp4"))
        let store = LANServerStore(directory: directory)
        let first = LANServerRequestHandler(roots: [root], store: store)
        let token = try pair(first, code: first.issuePairingCode(), name: "客厅 iPhone")
        let mediaList = first.handle(auth(token, path: "/v1/media"))
        let object = try #require(JSONSerialization.jsonObject(with: mediaList.body) as? [String: Any])
        let items = try #require(object["items"] as? [[String: Any]])
        let mediaID = try #require(items.first?["id"] as? String)
        let update = try JSONSerialization.data(withJSONObject: [
            "mediaID": mediaID, "seconds": 4.0, "duration": 10.0,
            "completed": false, "baseRevision": 0
        ])
        #expect(first.handle(auth(token, method: "POST", path: "/v1/progress", body: update)).status == 200)
        let drama = Drama(id: "persisted", title: "持久化", cover: "", count: 1)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let snapshot = LibrarySyncSnapshot(
            favorites: [.init(id: drama.id, value: drama, updatedAt: Date(timeIntervalSince1970: 3_000))],
            follows: [],
            history: [],
            search: LibrarySearchSync(terms: ["持久化"], updatedAt: Date(timeIntervalSince1970: 3_000))
        )
        #expect(first.handle(auth(
            token, method: "POST", path: "/v1/sync", body: try encoder.encode(snapshot)
        )).status == 200)

        let file = try #require(store.url)
        let permissions = try #require(
            FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        )
        #expect(permissions.intValue & 0o777 == 0o600)
        let contents = try String(contentsOf: file, encoding: .utf8)
        #expect(!contents.contains(token))
        #expect(contents.contains("tokenHash"))

        let restored = LANServerRequestHandler(store: store)
        #expect(restored.pairedDevices.map(\.name) == ["客厅 iPhone"])
        #expect(restored.sharedMediaCount == 1)
        #expect(restored.handle(auth(token, path: "/v1/media")).status == 200)
        let progress = restored.progressRecords
        #expect(progress.count == 1)
        #expect(progress.first?.seconds == 4)
        #expect(progress.first?.revision == 1)
        #expect(restored.currentLibrarySnapshot.favorites.first?.id == "persisted")
        #expect(restored.currentLibrarySnapshot.search.terms == ["持久化"])

        restored.revokeDevice(id: restored.pairedDevices[0].id)
        let afterRevoke = LANServerRequestHandler(store: store)
        #expect(afterRevoke.pairedDevices.isEmpty)
        #expect(afterRevoke.handle(auth(token, path: "/v1/media")).status == 401)
    }

    @Test func corruptedPersistedStateFallsBackWithoutCrashing() throws {
        let directory = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LANServerStore(directory: directory)
        let file = try #require(store.url)
        try Data("not-json".utf8).write(to: file)

        let handler = LANServerRequestHandler(store: store)
        #expect(handler.pairedDevices.isEmpty)
        #expect(handler.progressRecords.isEmpty)
        #expect(handler.handle(LANServerRequest(method: "GET", target: "/v1/info")).status == 200)

        let added = handler.addDevice(name: "恢复后的 iPhone")
        let restored = LANServerRequestHandler(store: store)
        #expect(restored.pairedDevices.map(\.name) == ["恢复后的 iPhone"])
        #expect(restored.handle(auth(added.token, path: "/v1/media")).status == 200)
    }

    @MainActor
    @Test func pausedMacPreservesPhoneProgressUntilPlaybackResumes() async throws {
        let root = try temporaryRoot().resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let clip = root.appending(path: "handoff.mp4")
        try Data("video".utf8).write(to: clip)
        let store = LocalPlaybackStore(directory: root)
        let playlist = LocalPlaylist(store: store, restorePaths: false)
        playlist.open(files: [clip])
        let suite = "handoff-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = Library(client: try .create(), defaults: defaults)
        let handler = LANServerRequestHandler(roots: [clip], store: .memory)
        let coordinator = LANShareCoordinator(handler: handler)
        coordinator.bind(library: library, playlist: playlist)
        let phone = try connect(handler)
        let mediaID = try #require(handler.mediaID(for: clip))
        var checkpoint = LocalPlaybackCheckpoint()
        checkpoint.record(playlist, file: clip, seconds: 15, duration: 100)
        checkpoint.record(playlist, file: clip, seconds: 17, duration: 100)
        #expect(handler.progressRecords.first?.revision == 2)

        for revision in 2...4 {
            let position = Double(revision * 10)
            let update = try JSONSerialization.data(withJSONObject: [
                "mediaID": mediaID, "seconds": position, "duration": 100,
                "completed": false, "baseRevision": revision
            ])
            let response = handler.handle(auth(phone.token, method: "POST", path: "/v1/progress", body: update))
            #expect(response.status == 200)
            for _ in 0..<50 where playlist.progress(for: clip)?.seconds != position {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(playlist.current == 0)
            #expect(store.load().progress[clip.path]?.seconds == position)
            checkpoint.record(playlist, file: clip, seconds: 17, duration: 100)
            #expect(handler.progressRecords.first?.revision == revision + 1)
            #expect(handler.progressRecords.first?.updatedBy == phone.deviceID)
            #expect(checkpoint.resumePosition(playlist, file: clip, seconds: 17, duration: 100) == position)
        }

        #expect(checkpoint.resumePosition(playlist, file: clip, seconds: 9, duration: 100) == nil)
        checkpoint.record(playlist, file: clip, seconds: 9, duration: 100)
        #expect(handler.progressRecords.first?.seconds == 9)
        #expect(handler.progressRecords.first?.revision == 6)
        #expect(handler.progressRecords.first?.updatedBy == "mac")
    }

    @Test func progressCallbackAndLocalProgressBridge() throws {
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [(String, LANServerProgress)] = []

            func append(mediaID: String, progress: LANServerProgress) {
                lock.withLock { values.append((mediaID, progress)) }
            }

            var snapshot: [(String, LANServerProgress)] {
                lock.withLock { values }
            }
        }

        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let clip = root.appending(path: "clip.mp4")
        try Data("0123456789".utf8).write(to: clip)
        let recorder = Recorder()
        let handler = LANServerRequestHandler(
            roots: [root],
            store: .memory,
            progressDidChange: { mediaID, progress in
                recorder.append(mediaID: mediaID, progress: progress)
            }
        )
        let token = try pair(handler, code: handler.issuePairingCode())
        let list = handler.handle(auth(token, path: "/v1/media"))
        let object = try #require(JSONSerialization.jsonObject(with: list.body) as? [String: Any])
        let items = try #require(object["items"] as? [[String: Any]])
        let mediaID = try #require(items.first?["id"] as? String)
        #expect(handler.mediaURL(forMediaID: mediaID) == clip.resolvingSymlinksInPath())

        let update = try JSONSerialization.data(withJSONObject: [
            "mediaID": mediaID, "seconds": 3.0, "duration": 10.0,
            "completed": false, "baseRevision": 0
        ])
        #expect(handler.handle(auth(token, method: "POST", path: "/v1/progress", body: update)).status == 200)
        #expect(recorder.snapshot.count == 1)
        #expect(recorder.snapshot.first?.0 == mediaID)
        #expect(recorder.snapshot.first?.1.seconds == 3)
        let echoed = try #require(handler.upsertLocalProgress(
            mediaID: mediaID, seconds: 3.0, duration: 10.0, completed: false
        ))
        #expect(echoed.revision == 1)

        let local = try #require(handler.upsertLocalProgress(
            mediaID: mediaID, seconds: 8.0, duration: 10.0, completed: false
        ))
        #expect(local.revision == 2)
        #expect(local.updatedBy == "mac")
        #expect(local.seconds == 8)
        let duplicate = try #require(handler.upsertLocalProgress(
            mediaID: mediaID, seconds: 8.0, duration: 10.0, completed: false
        ))
        #expect(duplicate.revision == 2)
        #expect(recorder.snapshot.count == 1)

        let progressList = handler.handle(auth(token, path: "/v1/progress"))
        let progressObject = try #require(
            JSONSerialization.jsonObject(with: progressList.body) as? [String: Any]
        )
        let records = try #require(progressObject["items"] as? [[String: Any]])
        #expect(records.count == 1)
        #expect(records.first?["seconds"] as? Double == 8)
    }

    @Test func streamAcceptsQueryCredentialButOtherEndpointsRequireHeader() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("0123456789".utf8).write(to: root.appending(path: "clip.mp4"))
        let handler = LANServerRequestHandler(roots: [root], store: .memory)
        let token = try pair(handler, code: handler.issuePairingCode())
        let list = handler.handle(auth(token, path: "/v1/media"))
        let object = try #require(JSONSerialization.jsonObject(with: list.body) as? [String: Any])
        let items = try #require(object["items"] as? [[String: Any]])
        let id = try #require(items.first?["id"] as? String)
        let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? token

        let stream = handler.handle(LANServerRequest(
            method: "GET", target: "/v1/media/\(id)/stream?token=\(encoded)",
            headers: ["Range": "bytes=2-5"]
        ))
        #expect(stream.status == 206)
        #expect(stream.fileOffset == 2 && stream.fileLength == 4)

        let media = handler.handle(LANServerRequest(
            method: "GET", target: "/v1/media?token=\(encoded)"
        ))
        #expect(media.status == 401)

        handler.revokeAllDevices()
        let revoked = handler.handle(LANServerRequest(
            method: "GET", target: "/v1/media/\(id)/stream?token=\(encoded)"
        ))
        #expect(revoked.status == 401)
    }

    @Test func removingSharedRootsDropsStaleProgressFromPersistentState() throws {
        let root = try temporaryRoot()
        let directory = try temporaryRoot()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: directory)
        }
        try Data("0123456789".utf8).write(to: root.appending(path: "clip.mp4"))
        let store = LANServerStore(directory: directory)
        let handler = LANServerRequestHandler(roots: [root], store: store)
        let token = try pair(handler, code: handler.issuePairingCode())
        let list = handler.handle(auth(token, path: "/v1/media"))
        let object = try #require(JSONSerialization.jsonObject(with: list.body) as? [String: Any])
        let items = try #require(object["items"] as? [[String: Any]])
        let id = try #require(items.first?["id"] as? String)
        let body = try JSONSerialization.data(withJSONObject: [
            "mediaID": id, "seconds": 4.0, "duration": 10.0,
            "completed": false, "baseRevision": 0
        ])
        #expect(handler.handle(auth(token, method: "POST", path: "/v1/progress", body: body)).status == 200)
        #expect(handler.progressRecords.count == 1)

        handler.replaceRoots([])
        #expect(handler.sharedMediaCount == 0)
        #expect(handler.progressRecords.isEmpty)
        let restored = LANServerRequestHandler(store: store)
        #expect(restored.sharedMediaCount == 0)
        #expect(restored.progressRecords.isEmpty)
    }

    @Test func deleteRequiresHeaderCredentialAndRejectsInvalidPaths() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let clip = root.appending(path: "clip.mp4")
        try Data("0123456789".utf8).write(to: clip)
        let handler = LANServerRequestHandler(roots: [root], store: .memory)
        let token = try pair(handler, code: handler.issuePairingCode())
        let list = handler.handle(auth(token, path: "/v1/media"))
        let id = try #require(try mediaItems(list).first?["id"] as? String)
        let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? token

        let unauthenticated = handler.handle(LANServerRequest(
            method: "DELETE", target: "/v1/media/\(id)"
        ))
        #expect(unauthenticated.status == 401)
        let queryToken = handler.handle(LANServerRequest(
            method: "DELETE", target: "/v1/media/\(id)?token=\(encoded)"
        ))
        #expect(queryToken.status == 401)
        #expect(handler.handle(auth(
            token, method: "DELETE", path: "/v1/media/../\(id)"
        )).status == 400)
        #expect(handler.handle(auth(
            token, method: "DELETE", path: "/v1/media/not-a-media"
        )).status == 404)
        #expect(handler.handle(auth(
            token, method: "POST", path: "/v1/media/\(id)"
        )).status == 405)
        #expect(FileManager.default.fileExists(atPath: clip.path))
    }

    @Test func asyncDeleteUsesHeaderCredentialOnly() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let clip = root.appending(path: "async-delete.mp4")
        try Data("0123456789".utf8).write(to: clip)
        let handler = LANServerRequestHandler(roots: [root], store: .memory)
        let token = try pair(handler, code: handler.issuePairingCode())
        let list = handler.handle(auth(token, path: "/v1/media"))
        let id = try #require(try mediaItems(list).first?["id"] as? String)
        let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? token

        let queryOnly = await handler.handleAsync(LANServerRequest(
            method: "DELETE", target: "/v1/media/\(id)?token=\(encoded)"
        ))
        #expect(queryOnly.status == 401)
        #expect(FileManager.default.fileExists(atPath: clip.path))

        let deleted = await handler.handleAsync(auth(
            token, method: "DELETE", path: "/v1/media/\(id)"
        ))
        #expect(deleted.status == 204)
        #expect(deleted.deviceID == handler.pairedDevices.first?.id)
        #expect(!FileManager.default.fileExists(atPath: clip.path))
    }

    @Test func deletePermanentlyRemovesStandaloneSharedFileAndCleansState() throws {
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [(String, URL)] = []

            func append(mediaID: String, url: URL) {
                lock.withLock { values.append((mediaID, url)) }
            }

            var snapshot: [(String, URL)] {
                lock.withLock { values }
            }
        }

        let container = try temporaryRoot()
        let storeDirectory = try temporaryRoot()
        let clip = container.appending(path: "permanent-delete.mp4")
        try Data("0123456789".utf8).write(to: clip)
        defer {
            try? FileManager.default.removeItem(at: container)
            try? FileManager.default.removeItem(at: storeDirectory)
        }
        let store = LANServerStore(directory: storeDirectory)
        let handler = LANServerRequestHandler(roots: [clip], store: store)
        let recorder = Recorder()
        handler.setMediaDidDelete { mediaID, url in
            recorder.append(mediaID: mediaID, url: url)
        }
        let token = try pair(handler, code: handler.issuePairingCode())
        let list = handler.handle(auth(token, path: "/v1/media"))
        let id = try #require(try mediaItems(list).first?["id"] as? String)
        let progress = try JSONSerialization.data(withJSONObject: [
            "mediaID": id, "seconds": 4.0, "duration": 10.0,
            "completed": false, "baseRevision": 0
        ])
        #expect(handler.handle(auth(
            token, method: "POST", path: "/v1/progress", body: progress
        )).status == 200)

        let cacheFolder = Media.cache.appending(path: "LAN", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true)
        let currentCache = cacheFolder.appending(path: "\(id)-v2.mp4")
        let legacyCache = cacheFolder.appending(path: "\(id).mp4")
        try Data("current".utf8).write(to: currentCache)
        try Data("legacy".utf8).write(to: legacyCache)
        defer {
            try? FileManager.default.removeItem(at: currentCache)
            try? FileManager.default.removeItem(at: legacyCache)
        }

        let deleted = handler.handle(auth(
            token, method: "DELETE", path: "/v1/media/\(id)"
        ))
        #expect(deleted.status == 204)
        #expect(deleted.deviceID == handler.pairedDevices.first?.id)
        #expect(!FileManager.default.fileExists(atPath: clip.path))
        #expect(handler.sharedMediaCount == 0)
        #expect(handler.progressRecords.isEmpty)
        #expect(handler.mediaURL(forMediaID: id) == nil)
        #expect(!FileManager.default.fileExists(atPath: currentCache.path))
        #expect(!FileManager.default.fileExists(atPath: legacyCache.path))
        #expect(recorder.snapshot.count == 1)
        #expect(recorder.snapshot.first?.0 == id)
        #expect(recorder.snapshot.first?.1 == clip.resolvingSymlinksInPath().standardizedFileURL)
        #expect(try mediaItems(handler.handle(auth(token, path: "/v1/media"))).isEmpty)
        let progressList = try #require(
            JSONSerialization.jsonObject(with: handler.handle(auth(token, path: "/v1/progress")).body)
                as? [String: Any]
        )
        #expect((progressList["items"] as? [[String: Any]])?.isEmpty == true)

        let restored = LANServerRequestHandler(store: store)
        #expect(restored.sharedMediaCount == 0)
        #expect(restored.progressRecords.isEmpty)
        #expect(restored.handle(auth(token, path: "/v1/media")).status == 200)
    }

    @Test func deleteInsideFolderKeepsRootAndNeverTouchesSymlinkTarget() throws {
        let root = try temporaryRoot()
        let storeDirectory = try temporaryRoot()
        let outside = root.deletingLastPathComponent()
            .appending(path: "outside-\(UUID().uuidString).mp4")
        let inside = root.appending(path: "inside.mp4")
        let escape = root.appending(path: "escape.mp4")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
            try? FileManager.default.removeItem(at: storeDirectory)
        }
        try Data("outside-secret".utf8).write(to: outside)
        try Data("inside-video".utf8).write(to: inside)
        try FileManager.default.createSymbolicLink(at: escape, withDestinationURL: outside)
        let store = LANServerStore(directory: storeDirectory)
        let handler = LANServerRequestHandler(roots: [root], store: store)
        let token = try pair(handler, code: handler.issuePairingCode())
        let list = handler.handle(auth(token, path: "/v1/media"))
        let items = try mediaItems(list)
        #expect(items.count == 1)
        let id = try #require(items.first?["id"] as? String)

        #expect(handler.handle(auth(
            token, method: "DELETE", path: "/v1/media/\(id)"
        )).status == 204)
        #expect(!FileManager.default.fileExists(atPath: inside.path))
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(FileManager.default.fileExists(atPath: escape.path))
        #expect(handler.sharedMediaCount == 0)

        try Data("replacement".utf8).write(to: root.appending(path: "replacement.mp4"))
        #expect(handler.sharedMediaCount == 1)
        let restored = LANServerRequestHandler(store: store)
        #expect(restored.sharedMediaCount == 1)
    }

    @MainActor
    @Test func localPlaylistRemovesDeletedFilesSafely() throws {
        let directory = try temporaryRoot()
        let mediaDirectory = try temporaryRoot()
        let first = mediaDirectory.appending(path: "a.mp4")
        let second = mediaDirectory.appending(path: "b.mp4")
        let third = mediaDirectory.appending(path: "c.mp4")
        defer {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: mediaDirectory)
        }
        for url in [first, second, third] {
            try Data(url.lastPathComponent.utf8).write(to: url)
        }
        let store = LocalPlaybackStore(directory: directory)
        let playlist = LocalPlaylist(store: store, restorePaths: false)
        playlist.open(files: [first, second, third])
        playlist.current = 2
        playlist.record(third, seconds: 4, duration: 10)
        playlist.record(first, seconds: 2, duration: 10)

        try FileManager.default.removeItem(at: first)
        playlist.removeDeletedFile(at: first.resolvingSymlinksInPath().standardizedFileURL)
        #expect(playlist.files.map(\.url.path) == [second.path, third.path])
        #expect(playlist.current == 1)
        #expect(playlist.lastPlayedPath == third.path)
        #expect(playlist.progress(for: first) == nil)
        #expect(playlist.progress(for: third)?.seconds == 4)
        let afterFirst = store.load()
        #expect(afterFirst.playlist?.filePaths == [second.path, third.path])
        #expect(afterFirst.progress[first.path] == nil)

        try FileManager.default.removeItem(at: third)
        playlist.removeDeletedFile(at: third.resolvingSymlinksInPath().standardizedFileURL)
        #expect(playlist.files.map(\.url.path) == [second.path])
        #expect(playlist.current == nil)
        #expect(playlist.lastPlayedPath == nil)
        #expect(playlist.progress(for: third) == nil)
        let afterCurrent = store.load()
        #expect(afterCurrent.playlist?.filePaths == [second.path])
        #expect(afterCurrent.lastPlayedPath == nil)
    }

    @MainActor
    @Test func localPlaylistPermanentlyDeletesAndRejectsChangedOrLinkedFiles() throws {
        let directory = try temporaryRoot()
        let mediaDirectory = try temporaryRoot()
        let first = mediaDirectory.appending(path: "first.mp4")
        let second = mediaDirectory.appending(path: "second.mp4")
        let linked = mediaDirectory.appending(path: "linked.mp4")
        defer {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: mediaDirectory)
        }
        try Data("first-video".utf8).write(to: first)
        try Data("second-video".utf8).write(to: second)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: second)

        let playlist = LocalPlaylist(
            store: LocalPlaybackStore(directory: directory),
            restorePaths: false
        )
        playlist.open(files: [first, second])
        let firstVideo = try #require(playlist.files.first { $0.url == first })
        let secondVideo = try #require(playlist.files.first { $0.url == second })
        playlist.current = 0
        playlist.record(first, seconds: 4, duration: 10)

        try playlist.deletePermanently(firstVideo)
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(playlist.files.map(\.url.path) == [second.path])
        #expect(playlist.current == nil)
        #expect(playlist.progress(for: first) == nil)

        try Data("second-video-changed".utf8).write(to: second)
        do {
            try playlist.deletePermanently(secondVideo)
            Issue.record("文件变化后不应继续删除")
        } catch let error as LocalVideoDeleteError {
            #expect(error == .changed)
        }
        #expect(FileManager.default.fileExists(atPath: second.path))

        let linkVideo = LocalVideo(
            url: linked,
            identity: LocalFileIdentity(size: 0, modifiedAt: 0)
        )
        do {
            try playlist.deletePermanently(linkVideo)
            Issue.record("不应通过本地列表删除符号链接")
        } catch let error as LocalVideoDeleteError {
            #expect(error == .notRegularFile)
        }
        #expect(FileManager.default.fileExists(atPath: linked.path))
        #expect(FileManager.default.fileExists(atPath: second.path))

        try FileManager.default.removeItem(at: second)
        do {
            try playlist.deletePermanently(secondVideo)
            Issue.record("不存在的文件不应显示为删除成功")
        } catch let error as LocalVideoDeleteError {
            #expect(error == .missing)
        }
    }

    @Test func localDeletionCleansSharedMediaStateAndCache() throws {
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [(String, URL)] = []

            func append(mediaID: String, url: URL) {
                lock.withLock { values.append((mediaID, url)) }
            }

            var snapshot: [(String, URL)] {
                lock.withLock { values }
            }
        }

        let root = try temporaryRoot()
        let storeDirectory = try temporaryRoot()
        let clip = root.appending(path: "local-delete.mp4")
        try Data("0123456789".utf8).write(to: clip)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: storeDirectory)
        }
        let store = LANServerStore(directory: storeDirectory)
        let handler = LANServerRequestHandler(roots: [root], store: store)
        let recorder = Recorder()
        handler.setMediaDidDelete { mediaID, url in
            recorder.append(mediaID: mediaID, url: url)
        }
        let token = try pair(handler, code: handler.issuePairingCode())
        let list = handler.handle(auth(token, path: "/v1/media"))
        let mediaID = try #require(try mediaItems(list).first?["id"] as? String)
        #expect(handler.fileMediaID(for: clip) == mediaID)
        let progress = try JSONSerialization.data(withJSONObject: [
            "mediaID": mediaID, "seconds": 4.0, "duration": 10.0,
            "completed": false, "baseRevision": 0
        ])
        #expect(handler.handle(auth(
            token, method: "POST", path: "/v1/progress", body: progress
        )).status == 200)

        let cacheFolder = Media.cache.appending(path: "LAN", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true)
        let cache = cacheFolder.appending(path: "\(mediaID)-v2.mp4")
        try Data("cache".utf8).write(to: cache)
        defer { try? FileManager.default.removeItem(at: cache) }

        try FileManager.default.removeItem(at: clip)
        handler.didDeleteMediaLocally(mediaID: mediaID, url: clip)

        #expect(handler.sharedMediaCount == 0)
        #expect(handler.progressRecords.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: cache.path))
        #expect(recorder.snapshot.count == 1)
        #expect(recorder.snapshot.first?.0 == mediaID)
        #expect(recorder.snapshot.first?.1 == clip.resolvingSymlinksInPath().standardizedFileURL)
        #expect(store.load()?.roots == [root.resolvingSymlinksInPath().standardizedFileURL.path])

        let standalone = root.appending(path: "standalone.mp4")
        let standaloneStore = LANServerStore(directory: try temporaryRoot())
        defer { try? FileManager.default.removeItem(at: standaloneStore.url!.deletingLastPathComponent()) }
        try Data("standalone".utf8).write(to: standalone)
        let standaloneHandler = LANServerRequestHandler(
            roots: [standalone],
            store: standaloneStore
        )
        let standaloneID = try #require(standaloneHandler.fileMediaID(for: standalone))
        try FileManager.default.removeItem(at: standalone)
        standaloneHandler.didDeleteMediaLocally(mediaID: standaloneID, url: standalone)
        #expect(standaloneHandler.sharedMediaCount == 0)
        #expect(standaloneStore.load()?.roots.isEmpty == true)
    }

    @MainActor
    @Test func shareModelDropsRootRemovedByPhoneFromSnapshot() async throws {
        let root = try temporaryRoot()
        let file = root.appending(path: "shared.mp4")
        try Data("video".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "LANShareModelTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set([file.path], forKey: "lanShareRoots")
        let backend = LANShareBackend(
            start: { _ in LANShareSnapshot(isRunning: true, sharedMediaCount: 1) },
            stop: {},
            snapshot: { LANShareSnapshot(isRunning: true, sharedMediaCount: 0) },
            rotatePairing: { LANShareSnapshot(isRunning: true, sharedMediaCount: 0) },
            revoke: { _ in throw LANShareModel.BackendError.unavailable },
            updateRoots: { _ in }
        )
        let model = LANShareModel(defaults: defaults, backend: backend)
        #expect(model.sharedRoots.map(\.path) == [file.path])
        model.setEnabled(true)
        try await Task.sleep(for: .milliseconds(80))
        #expect(model.isEnabled)

        try FileManager.default.removeItem(at: file)
        model.refreshPairing()
        try await Task.sleep(for: .milliseconds(80))
        #expect(model.sharedRoots.isEmpty)
        #expect(defaults.stringArray(forKey: "lanShareRoots")?.isEmpty == true)
        try await Task.sleep(for: .milliseconds(1_100))
        #expect(model.isEnabled)
    }
}
#endif
