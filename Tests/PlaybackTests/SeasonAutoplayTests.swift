import Openhongguo
import Testing
#if os(macOS)
@testable import HongguoMac
#endif

struct SeasonAutoplayTests {
    @Test func selectsOnlyTheNextPlayableSeason() {
        let first = Season(seriesId: "one", title: "第一季", index: 1, episodeCount: 10)
        let second = Season(seriesId: "two", title: "第二季", index: 2, episodeCount: 10)
        let third = Season(seriesId: "three", title: "第三季", index: 3, episodeCount: 10)
        let album = Album(seasons: [third, first, second])
        #expect(album.nextPlayableSeason(after: "one")?.id == "two")
        #expect(album.nextPlayableSeason(after: "two")?.id == "three")
        #expect(album.nextPlayableSeason(after: "three") == nil)
        #expect(album.nextPlayableSeason(after: "unknown") == nil)
        var unavailable = second
        unavailable.episodeCount = 0
        #expect(Album(seasons: [first, unavailable, third]).nextPlayableSeason(after: "one") == nil)
        var duplicate = second
        duplicate.index = 1
        #expect(Album(seasons: [first, duplicate]).nextPlayableSeason(after: "one") == nil)
    }
}
