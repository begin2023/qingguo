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
    #expect(LocalRemux.isISOBaseMedia(Data("0000ftypmp42".utf8)))
    #expect(!LocalRemux.isISOBaseMedia(Data("matroska".utf8)))
    #expect(!LocalRemux.isISOBaseMedia(Data()))
}

@Test func detectsHEV1SampleEntryInMoov() throws {
    let folder = FileManager.default.temporaryDirectory
        .appending(path: "local-remux-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    func box(_ type: String, payload: Data) -> Data {
        let size = UInt32(payload.count + 8)
        var data = Data([
            UInt8((size >> 24) & 0xff), UInt8((size >> 16) & 0xff),
            UInt8((size >> 8) & 0xff), UInt8(size & 0xff),
        ])
        data.append(Data(type.utf8))
        data.append(payload)
        return data
    }

    let ftyp = box("ftyp", payload: Data("isom".utf8) + Data(repeating: 0, count: 8))

    let hev1 = folder.appending(path: "hev1.mp4")
    let hev1Moov = box("moov", payload: Data(repeating: 0, count: 24) + Data("hev1".utf8))
    try (ftyp + hev1Moov).write(to: hev1)
    #expect(try LocalRemux.needsHEVCTagFix(at: hev1))

    let hvc1 = folder.appending(path: "hvc1.mp4")
    let hvc1Moov = box("moov", payload: Data(repeating: 0, count: 24) + Data("hvc1".utf8))
    try (ftyp + hvc1Moov).write(to: hvc1)
    #expect(try !LocalRemux.needsHEVCTagFix(at: hvc1))
}

@Test func remuxSelectsOnlyOneAudioTrack() {
    let source = URL(filePath: "/tmp/source.mkv")
    let output = URL(filePath: "/tmp/output.mp4")
    let arguments = LocalRemux.remuxArguments(
        source: source,
        output: output,
        matroska: true,
        tagHEVC: true
    )
    #expect(arguments == [
        "-nostdin", "-v", "error", "-n", "-f", "matroska", "-i", source.path,
        "-map", "0:V:0", "-map", "0:a:0?", "-c", "copy", "-tag:v", "hvc1", output.path,
    ])
    #expect(!arguments.contains("0:a?"))
}
#endif
