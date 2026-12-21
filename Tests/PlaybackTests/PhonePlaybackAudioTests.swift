#if os(iOS)
import AVFoundation
import Testing

struct PhonePlaybackAudioTests {
    @MainActor @Test func videoReplacesSoloAmbientWithPlaybackCategory() throws {
        let session = AVAudioSession.sharedInstance()
        let category = session.category
        let mode = session.mode
        let options = session.categoryOptions
        defer { try? session.setCategory(category, mode: mode, options: options) }

        try session.setCategory(.soloAmbient, mode: .default)
        PhonePlaybackAudio.configure()
        #expect(session.category == .playback)
        #expect(session.mode == .default)
    }
}
#endif
