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
}
#endif
