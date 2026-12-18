#if os(macOS)
import Foundation
import Testing
@testable import HongguoMac

@Test func detectsContainerNotSuffix() {
    let ebml = Data([0x1a, 0x45, 0xdf, 0xa3])
    #expect(LocalRemux.isMatroska(ebml + Data("matroska".utf8)))
    #expect(!LocalRemux.isMatroska(ebml + Data("webm".utf8)))
    #expect(!LocalRemux.isMatroska(Data("ftypmp42matroska".utf8)))
    #expect(!LocalRemux.isMatroska(Data()))
}
#endif
