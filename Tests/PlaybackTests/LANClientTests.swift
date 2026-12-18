import Foundation
import Testing

#if os(iOS)
struct LANClientTests {
    @Test func bonjourHostProducesLocalHTTPURL() {
        let serviceID = ["", "guoguo", "_tcp", "local."].joined(separator: ".")
        let server = LANRemoteServer(
            id: "Mac|\(serviceID)",
            name: "我的 Mac",
            host: "My-Mac.local.",
            port: 4242
        )
        #expect(server.baseURL?.absoluteString == "http://My-Mac.local:4242")
    }

    @Test func ipv6HostProducesBracketedURL() {
        let serviceID = ["", "guoguo", "_tcp", "local."].joined(separator: ".")
        let server = LANRemoteServer(
            id: "Mac|\(serviceID)",
            name: "我的 Mac",
            host: "fe80::1",
            port: 4242
        )
        #expect(server.baseURL?.absoluteString == "http://[fe80::1]:4242")
    }
}
#endif
