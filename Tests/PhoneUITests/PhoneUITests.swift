import XCTest

final class PhoneUITests: XCTestCase {
    @MainActor private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-GuoguoMuted", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        return app
    }

    @MainActor private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor func testNavigation() async throws {
        let app = launch()
        app.tabBars.buttons["本地"].tap()
        XCTAssertTrue(app.navigationBars["本地视频"].waitForExistence(timeout: 5))
        capture("local")
        app.tabBars.buttons["我的"].tap()
        capture("library")
        app.buttons["播放设置"].tap()
        XCTAssertTrue(app.navigationBars["播放设置"].waitForExistence(timeout: 5))
        capture("settings")
        app.tabBars.buttons["榜单"].tap()
        app.buttons["新剧榜"].tap()
        XCTAssertTrue(app.buttons["新剧榜"].isSelected)
        XCTAssertTrue(app.buttons["dramaCard"].firstMatch.waitForExistence(timeout: 20))
        try await Task.sleep(for: .seconds(2))
        capture("charts")
    }

    @MainActor func testSearchAndScroll() throws {
        let app = launch()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("总裁\n")
        XCTAssertTrue(app.navigationBars["搜索结果"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["dramaCard"].firstMatch.waitForExistence(timeout: 25))
        capture("search")
        for _ in 0..<3 { app.swipeUp() }
        capture("scrolled")
        XCTAssertTrue(app.buttons["dramaCard"].firstMatch.exists)
    }

    // Requires a live catalog and a playable featured series.
    @MainActor func testFeaturedPlayback() throws {
        let app = launch()
        let hero = app.buttons["featuredDrama"]
        XCTAssertTrue(hero.waitForExistence(timeout: 35))
        capture("home")
        hero.tap()
        let pause = app.buttons["暂停"]
        guard pause.waitForExistence(timeout: 55) else {
            capture("unavailable")
            XCTFail("精选剧集未进入播放状态")
            return
        }
        pause.tap()
        XCTAssertTrue(app.buttons["播放"].waitForExistence(timeout: 5))
        if app.buttons["收藏"].exists {
            app.buttons["收藏"].tap()
            XCTAssertTrue(app.buttons["取消收藏"].waitForExistence(timeout: 5))
            app.buttons["取消收藏"].tap()
        }
        capture("paused")
        app.buttons["选集"].tap()
        XCTAssertTrue(app.buttons["完成"].waitForExistence(timeout: 5))
        capture("episodes")
        app.buttons["完成"].tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(app.buttons["关闭播放"].waitForExistence(timeout: 5))
        capture("landscape")
        XCUIDevice.shared.orientation = .portrait
        app.buttons["关闭播放"].tap()
        XCTAssertTrue(hero.waitForExistence(timeout: 5))
    }
}
