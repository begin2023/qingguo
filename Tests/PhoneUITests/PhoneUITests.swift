import Foundation
import UIKit
import XCTest

final class PhoneUITests: XCTestCase {
    @MainActor private func launch(
        localFiles: Bool = false,
        lanSync: Bool = false,
        historyFixtures: Bool = false,
        groupedHistory: Bool = false,
        fixturePort: UInt16? = nil,
        reset: Bool = true
    ) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        var arguments = [
            "-GuoguoUITest", "-GuoguoUITestAppearance", "light", "-GuoguoMuted",
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
        ]
        if reset { arguments.append("-GuoguoUITestReset") }
        if localFiles { arguments.append("-GuoguoUITestLocalFiles") }
        if historyFixtures { arguments.append("-GuoguoUITestHistory") }
        if groupedHistory { arguments.append("-GuoguoUITestGroupedHistory") }
        if lanSync { arguments.append("-GuoguoUITestLAN") }
        if let fixturePort { app.launchEnvironment["GUOGUO_LAN_TEST_PORT"] = String(fixturePort) }
        if lanSync, let id = ProcessInfo.processInfo.environment["GUOGUO_LAN_TEST_SERVER_ID"] {
            app.launchEnvironment["GUOGUO_LAN_TEST_SERVER_ID"] = id
        }
        app.launchArguments = arguments
        app.launch()
        return app
    }

    @MainActor private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor private func edgeSwipeBack(_ app: XCUIApplication) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.015, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5))
        start.press(forDuration: 0.08, thenDragTo: end)
    }

    @MainActor private func rotate(_ app: XCUIApplication, to orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        let wantsLandscape = orientation == .landscapeLeft || orientation == .landscapeRight
        let deadline = Date().addingTimeInterval(5)
        while (app.frame.width > app.frame.height) != wantsLandscape, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertEqual(app.frame.width > app.frame.height, wantsLandscape, "设备没有完成旋转")
        Thread.sleep(forTimeInterval: 0.4)
    }

    @MainActor private func switchAwayAndReturn(_ app: XCUIApplication) {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.activate()
        XCTAssertTrue(settings.wait(for: .runningForeground, timeout: 5))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        // The scene becomes foreground before the app-switch animation finishes.
        Thread.sleep(forTimeInterval: 0.8)
    }

    @MainActor private func waitUntil(_ predicate: NSPredicate, for element: XCUIElement,
                                      timeout: TimeInterval, message: String) {
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: timeout), .completed, message)
    }

    @MainActor private func verifyOrientationLock(
        _ app: XCUIApplication,
        captureName: String
    ) {
        let lock = app.buttons["playerOrientationLock"]
        XCTAssertTrue(lock.waitForExistence(timeout: 5), "横屏播放器没有锁定按钮")
        XCTAssertEqual(lock.value as? String, "未锁定")
        lock.tap()
        XCTAssertEqual(lock.value as? String, "仅限横屏")
        capture(captureName)
        if XCUIDevice.shared.orientation != .portrait {
            XCUIDevice.shared.orientation = .portrait
            Thread.sleep(forTimeInterval: 1.2)
        }
        XCTAssertTrue(app.frame.width > app.frame.height, "锁定后设备转回竖屏了")
        lock.tap()
        XCTAssertEqual(lock.value as? String, "操作锁定")
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        lock.tap()
        let rotateButton = app.buttons["playerRotate"]
        XCTAssertTrue(rotateButton.waitForExistence(timeout: 4))
        XCTAssertGreaterThan(app.frame.width, app.frame.height, "解锁不应把播放器切到竖屏")
        XCTAssertEqual(lock.value as? String, "未锁定")
        XCTAssertEqual(rotateButton.label, "切换到竖屏")
        capture(captureName + "-unlocked")
    }

    @MainActor private func submitSearch(_ text: String, in app: XCUIApplication) {
        let field = app.textFields["phoneSearchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(text)
        waitUntil(NSPredicate(format: "value == %@", text), for: field,
                  timeout: 5, message: "搜索框没有接收输入文字")
        field.typeText("\n")
    }

    @MainActor private func verifyBackAndEdgeSwipe(
        _ app: XCUIApplication,
        title: String,
        parent: String,
        open: @MainActor () -> Void
    ) {
        open()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 10))
        capture(title)
        let back = app.navigationBars[title].buttons.element(boundBy: 0)
        XCTAssertTrue(back.exists, "\(title) 缺少返回按钮")
        back.tap()
        waitForRoot(parent, in: app)

        open()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 10))
        edgeSwipeBack(app)
        waitForRoot(parent, in: app, message: "\(title) 不支持左边缘右滑返回")
    }

    @MainActor private func waitForRoot(_ title: String, in app: XCUIApplication,
                                        message: String? = nil, file: StaticString = #filePath,
                                        line: UInt = #line) {
        let exists: Bool
        switch title {
        case "我的":
            exists = app.staticTexts["myTitle"].waitForExistence(timeout: 5)
        case "排行榜":
            exists = app.staticTexts["chartsTitle"].waitForExistence(timeout: 5)
        case "本地视频":
            exists = app.staticTexts["localTitle"].waitForExistence(timeout: 5)
        default:
            exists = app.navigationBars[title].waitForExistence(timeout: 5)
        }
        XCTAssertTrue(exists, message ?? "没有回到 \(title)", file: file, line: line)
    }

    @MainActor func testEveryPushedPageHasBackAndEdgeSwipe() {
        let app = launch()
        XCTAssertTrue(app.tabBars.buttons["我的"].waitForExistence(timeout: 10))
        app.tabBars.buttons["我的"].tap()
        XCTAssertTrue(app.staticTexts["myTitle"].waitForExistence(timeout: 5))
        capture("my-root")

        verifyBackAndEdgeSwipe(app, title: "我的收藏", parent: "我的") {
            app.buttons["我的收藏"].tap()
        }
        verifyBackAndEdgeSwipe(app, title: "我的系列", parent: "我的") {
            app.buttons["我的系列"].tap()
        }
        verifyBackAndEdgeSwipe(app, title: "播放设置", parent: "我的") {
            app.buttons["播放设置"].tap()
        }

        app.tabBars.buttons["本地"].tap()
        XCTAssertTrue(app.staticTexts["localTitle"].waitForExistence(timeout: 5))
        let fromMac = app.buttons["localFromMac"]
        XCTAssertTrue(fromMac.waitForExistence(timeout: 5))
        verifyBackAndEdgeSwipe(app, title: "来自 Mac", parent: "本地视频") {
            fromMac.tap()
        }
    }

    @MainActor func testHomeChartsLocalEmptyStatesAndSettings() {
        let app = launch()
        XCTAssertTrue(app.tabBars.buttons["精选"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.textFields["phoneSearchField"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.navigationBars["轻果"].exists)
        capture("home-without-title")
        XCTAssertLessThan(app.textFields["phoneSearchField"].frame.minY, 95,
                          "首页搜索框顶部留白过大")
        let searchBar = app.otherElements["phoneSearchBar"]
        XCTAssertTrue(searchBar.waitForExistence(timeout: 5))
        XCTAssertEqual(Double(searchBar.frame.minX), 16, accuracy: 1,
                       "首页搜索框没有与内容左边缘对齐")

        app.tabBars.buttons["榜单"].tap()
        XCTAssertTrue(app.staticTexts["chartsTitle"].waitForExistence(timeout: 5))
        XCTAssertLessThan(app.staticTexts["chartsTitle"].frame.minY, 100,
                          "排行榜顶部留白过大")
        XCTAssertEqual(Double(app.staticTexts["chartsTitle"].frame.midX),
                       Double(app.frame.midX), accuracy: 2,
                       "排行榜大标题没有居中")
        for chart in ["热播榜", "新剧榜", "热搜榜", "收藏榜", "推荐榜"] {
            XCTAssertTrue(app.buttons[chart].exists)
        }
        XCTAssertTrue(app.buttons["热播榜"].isSelected)
        let swipeStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.84, dy: 0.55))
        let swipeEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.55))
        swipeStart.press(forDuration: 0.05, thenDragTo: swipeEnd)
        waitUntil(NSPredicate(format: "isSelected == true"), for: app.buttons["新剧榜"],
                  timeout: 5, message: "左滑没有切到新剧榜")
        app.buttons["推荐榜"].tap()
        waitUntil(NSPredicate(format: "isSelected == true"), for: app.buttons["推荐榜"],
                  timeout: 5, message: "点击没有切到推荐榜")
        XCTAssertTrue(app.buttons["dramaCard"].firstMatch.waitForExistence(timeout: 25))
        capture("charts-swipe")

        app.tabBars.buttons["本地"].tap()
        XCTAssertTrue(app.staticTexts["localTitle"].waitForExistence(timeout: 5))
        XCTAssertEqual(Double(app.staticTexts["localTitle"].frame.midX),
                       Double(app.frame.midX), accuracy: 2,
                       "本地视频大标题没有居中")
        let openFolder = app.buttons["localOpenFolder"]
        let pickVideo = app.buttons["localPickVideo"]
        let fromMac = app.buttons["localFromMac"]
        XCTAssertTrue(openFolder.waitForExistence(timeout: 5))
        XCTAssertTrue(pickVideo.exists)
        XCTAssertTrue(fromMac.exists)
        XCTAssertEqual(app.buttons.matching(identifier: "localFromMac").count, 1,
                       "本地空状态不应同时显示两个来自 Mac 入口")
        XCTAssertEqual(Double(openFolder.frame.width), Double(pickVideo.frame.width), accuracy: 1)
        XCTAssertEqual(Double(openFolder.frame.width), Double(fromMac.frame.width), accuracy: 1)
        XCTAssertEqual(Double(openFolder.frame.height), Double(pickVideo.frame.height), accuracy: 1)
        XCTAssertEqual(Double(openFolder.frame.height), Double(fromMac.frame.height), accuracy: 1)
        capture("local-empty")

        openFolder.tap()
        XCTAssertTrue(app.buttons["取消"].waitForExistence(timeout: 10))
        app.buttons["取消"].tap()
        XCTAssertTrue(openFolder.waitForExistence(timeout: 10))
        pickVideo.tap()
        XCTAssertTrue(app.buttons["取消"].waitForExistence(timeout: 10))
        app.buttons["取消"].tap()
        XCTAssertTrue(pickVideo.waitForExistence(timeout: 10))

        app.tabBars.buttons["我的"].tap()
        XCTAssertTrue(app.staticTexts["myTitle"].waitForExistence(timeout: 5))
        XCTAssertLessThan(app.staticTexts["myTitle"].frame.minY, 100,
                          "我的页面顶部留白过大")
        XCTAssertEqual(Double(app.staticTexts["myTitle"].frame.midX),
                       Double(app.frame.midX), accuracy: 2,
                       "我的大标题没有居中")
        XCTAssertTrue(app.staticTexts["还没有观看记录"].exists)
        capture("my-root")
        app.buttons["播放设置"].tap()
        XCTAssertTrue(app.navigationBars["播放设置"].waitForExistence(timeout: 5))
        let autoplay = app.switches["自动连播"]
        XCTAssertTrue(autoplay.waitForExistence(timeout: 5))
        let original = autoplay.value as? String
        autoplay.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
        waitUntil(NSPredicate(format: "value != %@", original ?? "1"), for: autoplay,
                  timeout: 5, message: "自动连播开关没有变化")
        let changed = autoplay.value as? String
        capture("settings")
        app.navigationBars["播放设置"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["myTitle"].waitForExistence(timeout: 5))
        app.buttons["播放设置"].tap()
        XCTAssertEqual(app.switches["自动连播"].value as? String, changed)
    }

    @MainActor func testSearchAndScroll() {
        let app = launch()
        submitSearch("ios", in: app)
        XCTAssertTrue(app.staticTexts["搜索结果"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["dramaCard"].firstMatch.waitForExistence(timeout: 25))
        capture("search")
        for _ in 0..<3 { app.swipeUp() }
        capture("scrolled")
        XCTAssertTrue(app.buttons["dramaCard"].firstMatch.exists)
        let close = app.buttons["cancelSearch"]
        XCTAssertTrue(close.exists)
        close.tap()
        XCTAssertTrue(app.buttons["featuredDrama"].waitForExistence(timeout: 10))
        app.textFields["phoneSearchField"].tap()
        let recent = app.buttons["ios"].firstMatch
        XCTAssertTrue(recent.waitForExistence(timeout: 5), "搜索历史没有显示最近的搜索词")
        recent.tap()
        XCTAssertTrue(app.staticTexts["搜索结果"].waitForExistence(timeout: 10))
    }

    // Requires a live catalog and a playable featured series.
    @MainActor func testFeaturedPlaybackAndLibrary() {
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
        XCTAssertTrue(app.buttons["关闭播放"].exists)
        Thread.sleep(forTimeInterval: 4)
        XCTAssertFalse(app.buttons["关闭播放"].exists, "播放控制栏应自动隐藏")
        capture("controls-hidden")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["关闭播放"].waitForExistence(timeout: 5), "点击画面后无法唤回关闭按钮")

        pause.tap()
        XCTAssertTrue(app.buttons["播放"].waitForExistence(timeout: 5))
        app.buttons["收藏"].tap()
        XCTAssertTrue(app.buttons["取消收藏"].waitForExistence(timeout: 5))
        capture("paused")

        app.buttons["弹幕设置"].tap()
        XCTAssertTrue(app.staticTexts["弹幕设置"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["显示区域"].exists)
        XCTAssertTrue(app.staticTexts["不透明度"].exists)
        capture("danmaku-settings")
        app.buttons["完成"].tap()

        app.buttons["选集"].tap()
        let episodes = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "选集 ·")).firstMatch
        XCTAssertTrue(episodes.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["完成"].exists)
        capture("episodes")
        app.buttons["完成"].tap()

        rotate(app, to: .landscapeLeft)
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(app.buttons["关闭播放"].waitForExistence(timeout: 5))
        capture("landscape")
        app.buttons["选集"].tap()
        XCTAssertTrue(episodes.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(episodes.frame.minX, app.frame.width * 0.5)
        capture("landscape-episodes")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.45)).tap()
        XCTAssertTrue(episodes.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["播放"].waitForExistence(timeout: 5))
        verifyOrientationLock(app, captureName: "online-landscape-locked")
        app.buttons["playerRotate"].tap()
        XCTAssertTrue(app.buttons["playerOrientationLock"].waitForNonExistence(timeout: 4))
        app.buttons["更多播放选项"].tap()
        XCTAssertTrue(app.buttons["系列"].waitForExistence(timeout: 5))
        app.buttons["系列"].tap()
        XCTAssertTrue(app.staticTexts["系列"].waitForExistence(timeout: 10))
        let follow = app.buttons["追系列"]
        XCTAssertTrue(follow.waitForExistence(timeout: 20))
        follow.tap()
        XCTAssertTrue(app.buttons["取消追更"].waitForExistence(timeout: 5))
        capture("series-sheet")
        app.buttons["完成"].tap()
        let resume = app.buttons["播放"]
        if resume.waitForExistence(timeout: 2) { resume.tap() }
        XCTAssertTrue(app.buttons["暂停"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 4)
        XCTAssertFalse(app.buttons["关闭播放"].exists, "播放控制栏应再次自动隐藏")
        edgeSwipeBack(app)
        XCTAssertTrue(hero.waitForExistence(timeout: 5), "在线播放器不支持左边缘右滑退出")
        XCTAssertFalse(app.buttons["继续观看"].exists, "首页不应再显示历史快捷按钮")
        capture("home-after-history")

        app.tabBars.buttons["我的"].tap()
        XCTAssertTrue(app.staticTexts["myTitle"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["historyRow"].waitForExistence(timeout: 5))

        app.buttons["我的收藏"].tap()
        XCTAssertTrue(app.navigationBars["我的收藏"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["dramaCard"].firstMatch.waitForExistence(timeout: 10))
        capture("favorites-filled")
        app.buttons["dramaCard"].firstMatch.tap()
        XCTAssertTrue(app.buttons["关闭播放"].waitForExistence(timeout: 10))
        app.buttons["关闭播放"].tap()
        XCTAssertTrue(app.navigationBars["我的收藏"].waitForExistence(timeout: 5))
        app.navigationBars["我的收藏"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["myTitle"].waitForExistence(timeout: 5))

        app.buttons["我的系列"].tap()
        XCTAssertTrue(app.navigationBars["我的系列"].waitForExistence(timeout: 5))
        let album = app.buttons["followedAlbum"].firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 10))
        album.tap()
        XCTAssertTrue(app.navigationBars["系列"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["seasonRow"].firstMatch.waitForExistence(timeout: 20))
        capture("series-detail")
        app.navigationBars["系列"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["我的系列"].waitForExistence(timeout: 5))
        album.tap()
        XCTAssertTrue(app.navigationBars["系列"].waitForExistence(timeout: 10))
        edgeSwipeBack(app)
        XCTAssertTrue(app.navigationBars["我的系列"].waitForExistence(timeout: 5))
        album.tap()
        XCTAssertTrue(app.buttons["seasonRow"].firstMatch.waitForExistence(timeout: 20))
        app.buttons["seasonRow"].firstMatch.tap()
        XCTAssertTrue(app.buttons["关闭播放"].waitForExistence(timeout: 10))
        app.buttons["关闭播放"].tap()
        XCTAssertTrue(app.navigationBars["系列"].waitForExistence(timeout: 10))
        app.navigationBars["系列"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["我的系列"].waitForExistence(timeout: 5))
        app.navigationBars["我的系列"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["myTitle"].waitForExistence(timeout: 5))

        app.buttons["清空"].tap()
        XCTAssertTrue(app.buttons["清空历史"].waitForExistence(timeout: 5))
        if app.buttons["取消"].exists {
            app.buttons["取消"].tap()
        } else {
            XCTAssertTrue(app.otherElements["PopoverDismissRegion"].exists)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.2)).tap()
        }
        XCTAssertTrue(app.buttons["清空历史"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["historyRow"].waitForExistence(timeout: 5))
        app.buttons["清空"].tap()
        app.buttons["清空历史"].tap()
        XCTAssertTrue(app.staticTexts["还没有观看记录"].waitForExistence(timeout: 5))
        capture("history-empty")
        app.buttons["撤销删除"].tap()
        XCTAssertTrue(app.buttons["historyRow"].waitForExistence(timeout: 5))
        capture("history-restored")
    }

    @MainActor func testHistoryDeletionAndUndo() {
        let app = launch(historyFixtures: true)
        app.tabBars.buttons["我的"].tap()
        let rows = app.buttons.matching(identifier: "historyRow")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(rows.count, 3)
        capture("history-filled")

        rows.element(boundBy: 0).swipeLeft()
        let delete = app.buttons["删除"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        capture("history-swipe")
        delete.tap()
        XCTAssertEqual(rows.count, 2)
        app.buttons["撤销删除"].tap()
        XCTAssertEqual(rows.count, 3)

        app.buttons["多选"].tap()
        rows.element(boundBy: 0).tap()
        rows.element(boundBy: 1).tap()
        capture("history-multiselect")
        app.buttons["删除(2)"].tap()
        XCTAssertEqual(rows.count, 1)
        app.buttons["撤销删除"].tap()
        XCTAssertEqual(rows.count, 3)
        app.buttons["清空"].tap()
        app.buttons["清空历史"].tap()
        XCTAssertTrue(app.staticTexts["还没有观看记录"].waitForExistence(timeout: 5))
        capture("history-empty")
        app.buttons["撤销删除"].tap()
        XCTAssertEqual(rows.count, 3)
    }

    @MainActor func testGroupedHistoryExpandsAndScrolls() {
        let app = launch(groupedHistory: true)
        app.tabBars.buttons["我的"].tap()
        let group = app.buttons["historyGroup"]
        XCTAssertTrue(group.waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(identifier: "historyGroup").count, 1)
        XCTAssertFalse(app.buttons["historyRow"].exists)
        XCTAssertTrue(app.staticTexts["叠放测试"].exists)
        XCTAssertTrue(app.staticTexts["最新 叠放测试 第12季 · 看到第 12 集"].exists,
                      "折叠状态应显示最新一季，而不是最近更新的季")
        capture("history-group-collapsed")

        group.tap()
        let scroller = app.scrollViews["historySeasonScroller"]
        XCTAssertTrue(scroller.waitForExistence(timeout: 5))
        XCTAssertLessThan(scroller.frame.height, app.frame.height * 0.5,
                          "展开后的各季记录应限制高度")
        let latestSeason = app.buttons["historySeasonRow-grouped-history-12"]
        let earliestSeason = app.buttons["historySeasonRow-grouped-history-1"]
        XCTAssertTrue(latestSeason.waitForExistence(timeout: 5))
        capture("history-group-expanded")

        for _ in 0..<6 where !earliestSeason.exists || !earliestSeason.isHittable {
            scroller.swipeUp()
        }
        XCTAssertTrue(earliestSeason.isHittable, "展开区域应能上下滑动查看较早的季")
        capture("history-group-scrolled")

        earliestSeason.swipeLeft()
        let delete = app.buttons["删除"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        XCTAssertTrue(earliestSeason.waitForNonExistence(timeout: 5))
        group.tap()
        XCTAssertTrue(scroller.waitForNonExistence(timeout: 5))
        capture("history-group-recollapsed")

        app.buttons["多选"].tap()
        let toggle = app.buttons["historyGroupToggle-album:grouped-history-album"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 3))
        toggle.tap()
        XCTAssertTrue(scroller.waitForExistence(timeout: 5))
        let singleSeason = app.buttons["historySeasonRow-grouped-history-11"]
        XCTAssertTrue(singleSeason.waitForExistence(timeout: 5))
        singleSeason.tap()
        XCTAssertTrue(app.buttons["删除(1)"].waitForExistence(timeout: 3),
                      "多选时应能展开合集并只选择其中一季")
        capture("history-multiselect-season")
        app.buttons["取消"].tap()
    }

    @MainActor func testRotateAndSelectEpisode() {
        let app = launch()
        let hero = app.buttons["featuredDrama"]
        XCTAssertTrue(hero.waitForExistence(timeout: 35))
        hero.tap()
        let pause = app.buttons["暂停"]
        XCTAssertTrue(pause.waitForExistence(timeout: 55))
        pause.tap()
        XCTAssertTrue(app.buttons["playerRotate"].isHittable)
        capture("online-portrait-controls")
        app.buttons["选集"].tap()
        let second = app.buttons["第 2 集"]
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        rotate(app, to: .landscapeRight)
        defer { XCUIDevice.shared.orientation = .portrait }
        waitUntil(NSPredicate(format: "isHittable == YES"), for: app.buttons["完成"],
                  timeout: 4, message: "旋转后无法点按选集面板的完成按钮")
        XCTAssertGreaterThan(second.frame.minX, app.frame.width * 0.5)
        capture("rotated-episodes")
        second.tap()
        XCTAssertTrue(second.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["关闭播放"].exists, "从选集面板切集后控制栏消失")
        XCTAssertTrue(pause.waitForExistence(timeout: 55))
        pause.tap()
        XCTAssertTrue(app.staticTexts["第 2 集"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["playerBattery"].exists)
        XCTAssertGreaterThan(app.buttons["播放速度"].frame.midX, app.frame.midX)
        capture("second-episode")
        app.buttons["清晰度"].tap()
        XCTAssertTrue(app.staticTexts["清晰度"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["最高"].isHittable)
        capture("landscape-quality")
        app.buttons["完成"].tap()
        let play = app.buttons["播放"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        XCTAssertEqual(play.frame.midX, app.frame.midX, accuracy: 2)
        let blank = app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.4))
        blank.tap()
        XCTAssertTrue(play.waitForNonExistence(timeout: 3))
        app.pinch(withScale: 1.8, velocity: 1)
        XCTAssertTrue(app.descendants(matching: .any)["playerZoom"].waitForExistence(timeout: 2))
        blank.tap()
        let reset = app.buttons["还原画面"]
        XCTAssertTrue(reset.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["playerOrientationLock"].isHittable)
        capture("online-zoomed-controls")
        reset.tap()
        XCTAssertTrue(reset.waitForNonExistence(timeout: 3))
        verifyOrientationLock(app, captureName: "online-horizontal-lock")
    }

    @MainActor func testHoldToBoostAndLandscapeQueue() throws {
        let app = launch(localFiles: true)
        app.tabBars.buttons["本地"].tap()
        let row = app.buttons.matching(identifier: "localVideoRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let pause = app.buttons["暂停"]
        XCTAssertTrue(pause.waitForExistence(timeout: 8))
        pause.tap()
        let speed = app.buttons["播放速度"]
        speed.tap()
        XCTAssertTrue(app.staticTexts["播放速度"].waitForExistence(timeout: 5))
        capture("local-speed")
        app.buttons["0.5×"].tap()
        let play = app.buttons["播放"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        let surface = app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.38))
        surface.press(forDuration: 0.65)
        XCTAssertTrue(play.exists)
        let elapsed = app.staticTexts["playerElapsed"]
        let start = try XCTUnwrap(Int(elapsed.label.suffix(2)))
        play.tap()
        surface.press(forDuration: 2.5)
        XCTAssertTrue(pause.waitForExistence(timeout: 3))
        pause.tap()
        let end = try XCTUnwrap(Int(elapsed.label.suffix(2)))
        XCTAssertGreaterThanOrEqual((end - start + 60) % 60, 3)
        XCTAssertEqual(speed.value as? String, "0.5×")
        play.tap()
        Thread.sleep(forTimeInterval: 1.7)
        pause.tap()
        let restored = try XCTUnwrap(Int(elapsed.label.suffix(2)))
        XCTAssertLessThanOrEqual((restored - end + 60) % 60, 2)
        rotate(app, to: .landscapeLeft)
        defer { XCUIDevice.shared.orientation = .portrait }
        app.buttons["localPlaylist"].tap()
        let done = app.buttons["playerPanelDone"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        let queue = app.staticTexts["playerPanelTitle"]
        XCTAssertEqual(queue.label, "播放列表")
        XCTAssertGreaterThan(queue.frame.minX, app.frame.width * 0.5)
        capture("landscape-queue")
        done.tap()
        XCTAssertTrue(play.waitForExistence(timeout: 5))
    }

    @MainActor func testBrightnessAndVolumeVerticalSwipes() {
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = launch(localFiles: true)
        app.tabBars.buttons["本地"].tap()
        let row = app.buttons.matching(identifier: "localVideoRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.buttons["暂停"].waitForExistence(timeout: 8))

        let hud = app.descendants(matching: .any)["playerAdjustment"]
        func percent() -> Int {
            guard let value = hud.value as? String else { return -1 }
            return Int(value.trimmingCharacters(in: CharacterSet(charactersIn: "%"))) ?? -1
        }
        func drag(x: CGFloat, from: CGFloat, to: CGFloat) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: from))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: to))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        func verifySide(x: CGFloat, label: String, captureName: String) {
            drag(x: x, from: 0.68, to: 0.32)
            XCTAssertTrue(hud.waitForExistence(timeout: 2), "\(label)上滑没有显示")
            XCTAssertEqual(hud.label, label)
            XCTAssertTrue((0...100).contains(percent()), "\(label)没有显示系统值")
            capture(captureName)
            XCTAssertTrue(hud.waitForNonExistence(timeout: 3))
        }
        func verifyTapRevealsControls(x: CGFloat, label: String) {
            drag(x: x, from: 0.68, to: 0.32)
            XCTAssertTrue(hud.waitForExistence(timeout: 2), "\(label)上滑没有显示")
            let emptyArea = app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.3))
            emptyArea.tap()
            XCTAssertTrue(hud.waitForNonExistence(timeout: 1), "点屏幕后\(label)浮层没有立即收起")
            XCTAssertTrue(app.staticTexts["playerElapsed"].waitForExistence(timeout: 1),
                          "点屏幕后播放控件没有立即显示")
            XCTAssertTrue(app.buttons["关闭本地播放"].exists)
            emptyArea.tap()
            XCTAssertTrue(app.buttons["关闭本地播放"].waitForNonExistence(timeout: 4))
        }

        rotate(app, to: .landscapeLeft)
        XCTAssertTrue(app.buttons["关闭本地播放"].waitForNonExistence(timeout: 6))
        verifySide(x: 0.08, label: "亮度", captureName: "landscape-left-brightness")
        verifyTapRevealsControls(x: 0.92, label: "音量")
        verifySide(x: 0.92, label: "音量", captureName: "landscape-left-volume")

        rotate(app, to: .portrait)
        drag(x: 0.24, from: 0.32, to: 0.68)
        XCTAssertFalse(hud.waitForExistence(timeout: 1.5), "竖屏仍然响应了亮度手势")
        drag(x: 0.76, from: 0.32, to: 0.68)
        XCTAssertFalse(hud.waitForExistence(timeout: 1.5), "竖屏仍然响应了音量手势")

        rotate(app, to: .landscapeRight)
        verifySide(x: 0.08, label: "亮度", captureName: "landscape-right-brightness")
        verifySide(x: 0.92, label: "音量", captureName: "landscape-right-volume")

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["Sample-01.mp4"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["localPlaylist"].label.contains("1 / 2"))
    }

    @MainActor func testNotificationCenterKeepsPlaybackRunning() {
        let app = launch(localFiles: true)
        app.tabBars.buttons["本地"].tap()
        let row = app.buttons.matching(identifier: "localVideoRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.buttons["暂停"].waitForExistence(timeout: 8))

        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.01))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
        start.press(forDuration: 0.05, thenDragTo: end)
        sleep(2)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.70))
            .press(forDuration: 0.05,
                   thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.30)))
        sleep(1)

        app.activate()
        sleep(1)
        if !app.buttons["暂停"].exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.3)).tap()
        }
        XCTAssertTrue(app.buttons["暂停"].waitForExistence(timeout: 5),
                      "通知中心返回后视频不应自动暂停")
    }

    @MainActor func testPinchZoomAndSeamlessNextEpisode() throws {
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = launch(localFiles: true)
        app.tabBars.buttons["本地"].tap()
        let row = app.buttons.matching(identifier: "localVideoRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.buttons["暂停"].waitForExistence(timeout: 8))

        let videoArea = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        videoArea.tap()
        XCTAssertTrue(app.buttons["关闭本地播放"].waitForNonExistence(timeout: 4))

        let zoomHUD = app.descendants(matching: .any)["playerZoom"]
        func zoomValue() throws -> Double {
            let raw = try XCTUnwrap(zoomHUD.value as? String)
            return try XCTUnwrap(Double(raw.replacingOccurrences(of: "×", with: "")))
        }

        app.pinch(withScale: 2.0, velocity: 1.0)
        XCTAssertTrue(zoomHUD.waitForExistence(timeout: 2), "双指张开没有显示缩放提示")
        XCTAssertEqual(zoomHUD.label, "画面缩放")
        XCTAssertGreaterThan(try zoomValue(), 1.5)
        capture("portrait-pinch-zoom")
        XCTAssertTrue(zoomHUD.waitForNonExistence(timeout: 3))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.45))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.45)))
        XCTAssertFalse(app.descendants(matching: .any)["playerSeek"].exists)
        capture("portrait-pan")

        app.pinch(withScale: 0.25, velocity: -1.0)
        XCTAssertTrue(zoomHUD.waitForExistence(timeout: 2), "双指捏合没有显示缩放提示")
        XCTAssertEqual(try zoomValue(), 1.0, accuracy: 0.05)
        capture("portrait-pinch-reset")
        XCTAssertTrue(zoomHUD.waitForNonExistence(timeout: 3))

        videoArea.tap()
        XCTAssertTrue(app.buttons["关闭本地播放"].waitForExistence(timeout: 4))
        app.buttons["下一个"].tap()
        XCTAssertTrue(app.buttons["关闭本地播放"].exists, "点下一个后控制栏立即消失")
        XCTAssertTrue(app.buttons["暂停"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["localPlaylist"].label.contains("2 / 2"))
        capture("seamless-next-episode-ready")

        app.buttons["localPlaylist"].tap()
        let queueRows = app.buttons.matching(identifier: "localQueueRow")
        XCTAssertTrue(queueRows.firstMatch.waitForExistence(timeout: 4))
        queueRows.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["playerPanelDone"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["关闭本地播放"].exists)
        XCTAssertTrue(app.buttons["localPlaylist"].label.contains("1 / 2"))

        XCTAssertTrue(app.buttons["关闭本地播放"].waitForNonExistence(timeout: 5))
        rotate(app, to: .landscapeLeft)
        app.pinch(withScale: 1.6, velocity: 1.0)
        XCTAssertTrue(zoomHUD.waitForExistence(timeout: 2), "横屏双指缩放没有显示")
        XCTAssertGreaterThan(try zoomValue(), 1.2)
        XCTAssertFalse(app.descendants(matching: .any)["playerAdjustment"].exists,
                       "双指缩放误触了亮度或音量调节")
        capture("landscape-pinch-zoom")
        XCTAssertTrue(zoomHUD.waitForNonExistence(timeout: 3))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.45)).tap()
        let reset = app.buttons["还原画面"]
        XCTAssertTrue(reset.waitForExistence(timeout: 3))
        capture("landscape-reset-control")
        reset.tap()
        XCTAssertTrue(reset.waitForNonExistence(timeout: 2))
        capture("landscape-reset-done")
    }

    @MainActor func testZoomedPanAndGestureRecovery() {
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = launch(localFiles: true)
        app.tabBars.buttons["本地"].tap()
        let row = app.buttons.matching(identifier: "localVideoRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let pause = app.buttons["暂停"]
        XCTAssertTrue(pause.waitForExistence(timeout: 8))
        pause.tap()
        XCTAssertTrue(app.buttons["播放"].waitForExistence(timeout: 4))
        rotate(app, to: .landscapeLeft)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.38)).tap()
        XCTAssertTrue(app.buttons["关闭本地播放"].waitForNonExistence(timeout: 4))

        let zoom = app.descendants(matching: .any)["playerZoom"]
        let seek = app.descendants(matching: .any)["playerSeek"]
        let adjustment = app.descendants(matching: .any)["playerAdjustment"]
        func drag(_ x: CGFloat, _ y: CGFloat, to endX: CGFloat, _ endY: CGFloat) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: endX, dy: endY))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        func pausedFrame(_ name: String) -> Data {
            XCTAssertFalse(seek.exists, "平移误触了进度调节")
            XCTAssertFalse(adjustment.exists, "平移误触了亮度或音量调节")
            XCTAssertFalse(row.exists && row.isHittable, "平移误退出了播放器")
            let screen = XCUIScreen.main.screenshot()
            let attachment = XCTAttachment(screenshot: screen)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            return UIGraphicsImageRenderer(size: CGSize(width: 80, height: 40)).pngData { _ in
                screen.image.draw(in: CGRect(x: -10, y: -5, width: 100, height: 50))
            }
        }

        app.pinch(withScale: 2, velocity: 1)
        XCTAssertTrue(zoom.waitForExistence(timeout: 2))
        XCTAssertTrue(zoom.waitForNonExistence(timeout: 3))
        let initial = pausedFrame("zoom-pan-start")
        drag(0.68, 0.45, to: 0.34, 0.45)
        let left = pausedFrame("zoom-pan-left")
        XCTAssertNotEqual(initial, left, "横向拖动没有移动画面")
        drag(0.015, 0.45, to: 0.48, 0.45)
        XCTAssertNotEqual(left, pausedFrame("zoom-pan-edge"), "从左边缘拖动没有移动画面")
        drag(0.18, 0.68, to: 0.18, 0.32)
        let up = pausedFrame("zoom-pan-up")
        drag(0.82, 0.32, to: 0.82, 0.68)
        XCTAssertNotEqual(up, pausedFrame("zoom-pan-down"), "上下拖动没有移动画面")

        app.pinch(withScale: 0.25, velocity: -1)
        XCTAssertTrue(zoom.waitForExistence(timeout: 2))
        XCTAssertEqual(zoom.value as? String, "1.0×")
        XCTAssertTrue(zoom.waitForNonExistence(timeout: 3))
        drag(0.18, 0.68, to: 0.18, 0.32)
        XCTAssertTrue(adjustment.waitForExistence(timeout: 2))
        XCTAssertEqual(adjustment.label, "亮度")
        drag(0.32, 0.45, to: 0.54, 0.45)
        XCTAssertTrue(seek.waitForExistence(timeout: 2), "还原画面后未恢复进度手势")
    }

    @MainActor func testManualPlayerRotationWhileDeviceStaysPortrait() {
        XCUIDevice.shared.orientation = .portrait
        let app = launch(localFiles: true)
        app.tabBars.buttons["本地"].tap()
        let row = app.buttons.matching(identifier: "localVideoRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let pause = app.buttons["暂停"]
        XCTAssertTrue(pause.waitForExistence(timeout: 8))
        pause.tap()
        let play = app.buttons["播放"]
        let rotateButton = app.buttons["playerRotate"]
        let lock = app.buttons["playerOrientationLock"]
        let elapsed = app.staticTexts["playerElapsed"]
        XCTAssertTrue(play.waitForExistence(timeout: 4))
        let position = elapsed.label
        XCTAssertEqual(rotateButton.label, "切换到横屏")
        XCTAssertGreaterThan(rotateButton.frame.minX, app.sliders["播放进度"].frame.maxX)
        capture("manual-portrait")

        rotateButton.tap()
        XCTAssertTrue(lock.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        XCTAssertEqual(lock.value as? String, "未锁定")
        XCTAssertEqual(rotateButton.label, "切换到竖屏")
        XCTAssertTrue(play.isHittable)
        XCTAssertEqual(elapsed.label, position)
        capture("manual-landscape")

        verifyOrientationLock(app, captureName: "manual-locked")
        XCTAssertTrue(play.isHittable)
        XCTAssertEqual(elapsed.label, position)
        switchAwayAndReturn(app)
        XCTAssertTrue(lock.waitForExistence(timeout: 4), "从其他应用返回后手动横屏丢失")
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        XCTAssertEqual(lock.value as? String, "未锁定")
        XCTAssertTrue(play.isHittable)
        XCTAssertEqual(elapsed.label, position)
        capture("manual-landscape-return")

        rotateButton.tap()
        XCTAssertTrue(lock.waitForNonExistence(timeout: 5))
        switchAwayAndReturn(app)
        XCTAssertLessThan(app.frame.width, app.frame.height)
        XCTAssertEqual(rotateButton.label, "切换到横屏")
        XCTAssertTrue(play.isHittable)
        XCTAssertEqual(elapsed.label, position)
        capture("manual-portrait-return")
        play.tap()
        rotateButton.tap()
        XCTAssertTrue(lock.waitForExistence(timeout: 5))
        XCTAssertTrue(pause.isHittable)
        switchAwayAndReturn(app)
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        if !pause.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.35)).tap()
        }
        XCTAssertTrue(pause.waitForExistence(timeout: 4))
        pause.tap()
        capture("manual-playing-return")
        app.buttons["关闭本地播放"].tap()
        waitForRoot("本地视频", in: app)
        XCTAssertLessThan(app.frame.width, app.frame.height, "退出播放器后没有恢复竖屏")
        capture("manual-rotation-dismissed")
    }

    @MainActor func testAutoRotationAfterManualLandscapeReturn() {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = launch(localFiles: true)
        app.tabBars.buttons["本地"].tap()
        let row = app.buttons.matching(identifier: "localVideoRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let pause = app.buttons["暂停"]
        XCTAssertTrue(pause.waitForExistence(timeout: 8))
        pause.tap()
        let lock = app.buttons["playerOrientationLock"]
        app.buttons["playerRotate"].tap()
        XCTAssertTrue(lock.waitForExistence(timeout: 5))
        switchAwayAndReturn(app)
        XCTAssertTrue(lock.waitForExistence(timeout: 4))
        verifyOrientationLock(app, captureName: "after-return-locked")
        rotate(app, to: .landscapeLeft)
        rotate(app, to: .portrait)
        XCTAssertTrue(lock.waitForNonExistence(timeout: 4))
        switchAwayAndReturn(app)
        XCTAssertLessThan(app.frame.width, app.frame.height, "已自动转回竖屏，不应再恢复旧的横屏")
        XCTAssertTrue(app.buttons["播放"].isHittable)
    }

    @MainActor func testFullPlayerLock() {
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = launch(localFiles: true)
        app.tabBars.buttons["本地"].tap()
        let row = app.buttons.matching(identifier: "localVideoRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let pause = app.buttons["暂停"]
        XCTAssertTrue(pause.waitForExistence(timeout: 8))
        pause.tap()
        rotate(app, to: .landscapeLeft)
        let lock = app.buttons["playerOrientationLock"]
        let play = app.buttons["播放"]
        let queue = app.buttons["localPlaylist"]
        let close = app.buttons["关闭本地播放"]
        XCTAssertTrue(lock.waitForExistence(timeout: 4))
        XCTAssertEqual(lock.value as? String, "未锁定")
        lock.tap()
        XCTAssertEqual(lock.value as? String, "仅限横屏")
        XCTAssertFalse(app.buttons["playerRotate"].exists)
        XCTAssertTrue(play.isHittable && queue.isHittable && close.isHittable)
        let elapsed = app.staticTexts["playerElapsed"].label
        capture("lock-landscape-only")
        lock.tap()
        XCTAssertEqual(lock.value as? String, "操作锁定")
        XCTAssertFalse(play.exists || queue.exists || close.exists)
        XCTAssertTrue(app.staticTexts["playerClock"].exists)
        capture("lock-controls-blocked")
        XCTAssertTrue(lock.waitForNonExistence(timeout: 5), "暂停时解锁按钮没有自动收起")
        XCTAssertFalse(app.staticTexts["playerClock"].exists)
        capture("lock-controls-hidden")

        func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
            app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
        }
        point(0.22, 0.45).press(forDuration: 0.05, thenDragTo: point(0.64, 0.45))
        XCTAssertFalse(app.descendants(matching: .any)["playerSeek"].exists)
        for x: CGFloat in [0.18, 0.82] {
            point(x, 0.68).press(forDuration: 0.05, thenDragTo: point(x, 0.32))
            XCTAssertFalse(app.descendants(matching: .any)["playerAdjustment"].exists)
        }
        app.pinch(withScale: 1.7, velocity: 1)
        XCTAssertFalse(app.descendants(matching: .any)["playerZoom"].exists)
        edgeSwipeBack(app)
        XCTAssertFalse(row.exists && row.isHittable, "操作锁定时侧滑退出了播放器")
        XCTAssertFalse(lock.exists)
        let blank = point(0.3, 0.35)
        blank.tap()
        XCTAssertTrue(lock.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["playerClock"].exists)
        blank.doubleTap()
        XCTAssertFalse(play.exists || pause.exists || queue.exists || close.exists)
        XCTAssertEqual(lock.value as? String, "操作锁定")
        capture("lock-unlock-visible")
        lock.tap()
        XCTAssertEqual(lock.value as? String, "未锁定")
        XCTAssertTrue(app.buttons["playerRotate"].isHittable)
        XCTAssertTrue(play.isHittable && queue.isHittable && close.isHittable)
        XCTAssertEqual(app.staticTexts["playerElapsed"].label, elapsed)
        XCTAssertFalse(app.buttons["还原画面"].exists)
        capture("lock-controls-restored")
    }

    @MainActor func testLandscapeControlsAndVisibleAutoNext() {
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = launch(localFiles: true)
        app.tabBars.buttons["本地"].tap()
        let row = app.buttons.matching(identifier: "localVideoRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let pause = app.buttons["暂停"]
        XCTAssertTrue(pause.waitForExistence(timeout: 8))
        pause.tap()
        let play = app.buttons["播放"]
        let battery = app.descendants(matching: .any)["playerBattery"]
        let clock = app.staticTexts["playerClock"]
        XCTAssertTrue(play.waitForExistence(timeout: 4))
        XCTAssertFalse(battery.exists || clock.exists)
        XCTAssertEqual(play.frame.midX, app.frame.midX, accuracy: 2)
        capture("portrait-system-time")

        rotate(app, to: .landscapeLeft)
        XCTAssertTrue(battery.waitForExistence(timeout: 4))
        XCTAssertEqual(battery.label, "电池电量")
        XCTAssertTrue(clock.exists)
        XCTAssertFalse(clock.label.isEmpty)
        XCTAssertGreaterThan(clock.frame.minX, app.buttons["playerOrientationLock"].frame.maxX)
        XCTAssertGreaterThan(battery.frame.minX, clock.frame.maxX)
        XCTAssertLessThan(battery.frame.maxX, app.frame.maxX)
        let previous = app.buttons["上一个"].frame
        let next = app.buttons["下一个"].frame
        XCTAssertEqual(play.frame.midX, app.frame.midX, accuracy: 2)
        XCTAssertLessThan(previous.maxX, play.frame.minX)
        XCTAssertGreaterThan(next.minX, play.frame.maxX)
        XCTAssertEqual((previous.midX + next.midX) / 2, play.frame.midX, accuracy: 2)
        for name in ["播放速度", "localPlaylist"] {
            let button = app.buttons[name]
            XCTAssertGreaterThan(button.frame.midX, app.frame.midX, "\(name) 没有靠右")
            XCTAssertLessThan(button.frame.maxX, app.frame.maxX)
        }
        capture("landscape-centered-controls")
        app.sliders["播放进度"].adjust(toNormalizedSliderPosition: 0.96)
        let video = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.4))
        video.tap()
        XCTAssertTrue(battery.waitForNonExistence(timeout: 4))
        XCTAssertFalse(clock.exists)
        video.tap()
        XCTAssertTrue(play.waitForExistence(timeout: 4))
        XCTAssertTrue(clock.exists)
        XCTAssertTrue(app.buttons["localPlaylist"].label.contains("1 / 2"))
        play.tap()
        XCTAssertTrue(app.staticTexts["Sample-02.mp4"].waitForExistence(timeout: 6),
                      "自动切集时已唤出的控件应当保留")
        XCTAssertTrue(pause.waitForExistence(timeout: 2))
        XCTAssertTrue(battery.exists)
        capture("auto-next-still-visible")
        XCTAssertTrue(battery.waitForNonExistence(timeout: 5), "新一集未恢复自动收起")
        XCTAssertFalse(clock.exists)
        XCTAssertFalse(app.buttons["关闭本地播放"].exists)
        capture("auto-next-controls-faded")
    }

    @MainActor func testAutoNextEpisodeKeepsControlsHidden() throws {
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = launch(localFiles: true)
        app.tabBars.buttons["本地"].tap()
        let row = app.buttons.matching(identifier: "localVideoRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.buttons["暂停"].waitForExistence(timeout: 8))

        let videoArea = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        videoArea.tap()
        XCTAssertTrue(app.buttons["关闭本地播放"].waitForNonExistence(timeout: 4))

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.45))
            .press(
                forDuration: 0.05,
                thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.45))
            )
        let seekHUD = app.descendants(matching: .any)["playerSeek"]
        XCTAssertTrue(seekHUD.waitForExistence(timeout: 2), "没有定位到片尾附近")
        func clock(_ raw: String) -> Int {
            let values = raw.split(separator: ":").compactMap { Int($0) }
            return values.count == 2 ? values[0] * 60 + values[1] : 0
        }
        let parts = try XCTUnwrap((seekHUD.value as? String)?.components(separatedBy: " / "))
        let target = clock(parts[0])
        let duration = clock(parts[1])
        XCTAssertGreaterThan(target, 20)
        XCTAssertTrue(seekHUD.waitForNonExistence(timeout: 3))

        XCTAssertFalse(app.buttons["关闭本地播放"].waitForExistence(timeout: Double(max(0, duration - target)) + 2),
                       "自然播完并切到下一集后，播放器控件仍然弹出")
        capture("auto-next-hidden")
        videoArea.tap()
        XCTAssertTrue(app.buttons["localPlaylist"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["localPlaylist"].label.contains("2 / 2"))
        capture("auto-next-episode-ready")
    }

    @MainActor func testHorizontalSeekGesture() throws {
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = launch(localFiles: true)
        app.tabBars.buttons["本地"].tap()
        let row = app.buttons.matching(identifier: "localVideoRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let pause = app.buttons["暂停"]
        XCTAssertTrue(pause.waitForExistence(timeout: 8))
        pause.tap()
        XCTAssertTrue(app.buttons["播放"].waitForExistence(timeout: 5))

        let hud = app.descendants(matching: .any)["playerSeek"]
        let elapsed = app.staticTexts["playerElapsed"]

        func drag(fromX: CGFloat, toX: CGFloat, y: CGFloat = 0.42) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: fromX, dy: y))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: toX, dy: y))
            start.press(forDuration: 0.05, thenDragTo: end)
        }

        func targetClock() throws -> String {
            let value = try XCTUnwrap(hud.value as? String)
            return try XCTUnwrap(value.components(separatedBy: " / ").first)
        }

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28)).tap()
        XCTAssertTrue(app.buttons["关闭本地播放"].waitForNonExistence(timeout: 4))

        drag(fromX: 0.25, toX: 0.75)
        XCTAssertTrue(hud.waitForExistence(timeout: 2), "右滑没有显示进度提示")
        XCTAssertEqual(hud.label, "快进")
        let forwardTarget = try targetClock()
        XCTAssertNotEqual(forwardTarget, "00:00")
        capture("portrait-seek-forward")
        XCTAssertTrue(hud.waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.buttons["关闭本地播放"].exists, "隐藏控制栏时滑动进度后不应自动弹出控制栏")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28)).tap()
        XCTAssertTrue(app.buttons["关闭本地播放"].waitForExistence(timeout: 4))
        waitUntil(NSPredicate(format: "label == %@", forwardTarget), for: elapsed,
                  timeout: 4, message: "右滑后播放器没有跳到目标时间")

        drag(fromX: 0.75, toX: 0.25)
        XCTAssertTrue(hud.waitForExistence(timeout: 2), "左滑没有显示进度提示")
        XCTAssertEqual(hud.label, "快退")
        let backwardTarget = try targetClock()
        capture("portrait-seek-backward")
        XCTAssertTrue(hud.waitForNonExistence(timeout: 3))
        waitUntil(NSPredicate(format: "label == %@", backwardTarget), for: elapsed,
                  timeout: 4, message: "左滑后播放器没有回到目标时间")

        rotate(app, to: .landscapeLeft)
        drag(fromX: 0.25, toX: 0.72, y: 0.42)
        XCTAssertTrue(hud.waitForExistence(timeout: 2), "横屏右滑没有显示进度提示")
        XCTAssertEqual(hud.label, "快进")
        let landscapeTarget = try targetClock()
        capture("landscape-seek-forward")
        XCTAssertTrue(hud.waitForNonExistence(timeout: 3))
        waitUntil(NSPredicate(format: "label == %@", landscapeTarget), for: elapsed,
                  timeout: 4, message: "横屏右滑后播放器没有跳到目标时间")
    }

    @MainActor func testInteractivePlayerReturn() {
        let app = launch(localFiles: true)
        defer { rotate(app, to: .portrait) }
        app.tabBars.buttons["本地"].tap()
        let row = app.buttons["localVideoRow"].firstMatch
        let close = app.buttons["关闭本地播放"]
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            row.tap()
            let pause = app.buttons["暂停"]
            XCTAssertTrue(pause.waitForExistence(timeout: 10))
            pause.tap()
            rotate(app, to: orientation)
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.012, dy: 0.45))
            let short = start.withOffset(CGVector(dx: 46, dy: 0))
            start.press(forDuration: 0.05, thenDragTo: short, withVelocity: .slow, thenHoldForDuration: 0.3)
            XCTAssertTrue(close.isHittable)
            XCTAssertLessThan(close.frame.midX, app.frame.width * 0.15)
            XCTAssertFalse(app.descendants(matching: .any)["playerSeek"].exists)
            let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.45))
            start.press(forDuration: 0.05, thenDragTo: middle, withVelocity: .slow, thenHoldForDuration: 0.7)
            XCTAssertTrue(close.waitForNonExistence(timeout: 3))
            XCTAssertTrue(row.waitForExistence(timeout: 3))
            XCTAssertTrue(row.isHittable)
        }
    }

    @MainActor func testLocalPlaylistAndPlayer() throws {
        let app = launch(localFiles: true)
        app.tabBars.buttons["本地"].tap()
        XCTAssertTrue(app.staticTexts["localTitle"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.otherElements["phoneSearchBar"].exists)
        let rows = app.buttons.matching(identifier: "localVideoRow")
        XCTAssertEqual(rows.count, 2)
        capture("local-filled")
        rows.firstMatch.tap()
        XCTAssertTrue(app.buttons["关闭本地播放"].waitForExistence(timeout: 10))
        let playlist = app.buttons["localPlaylist"]
        XCTAssertTrue(playlist.waitForExistence(timeout: 10))
        capture("local-player")

        playlist.tap()
        XCTAssertTrue(app.staticTexts["播放列表"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "localQueueRow").count, 2)
        capture("local-playlist")
        app.buttons["完成"].tap()
        XCTAssertTrue(app.buttons["完成"].waitForNonExistence(timeout: 5))

        playlist.tap()
        XCTAssertTrue(app.staticTexts["播放列表"].waitForExistence(timeout: 5))
        app.buttons.matching(identifier: "localQueueRow").element(boundBy: 1).tap()
        XCTAssertTrue(app.buttons["playerPanelDone"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["关闭本地播放"].exists)
        waitUntil(NSPredicate(format: "label CONTAINS %@", "2 / 2"), for: playlist,
                  timeout: 5, message: "切换播放列表项目后没有更新序号")
        app.buttons["上一个"].tap()
        XCTAssertTrue(app.buttons["关闭本地播放"].exists)
        waitUntil(NSPredicate(format: "label CONTAINS %@", "1 / 2"), for: playlist,
                  timeout: 5, message: "上一个按钮没有切回第一项")
        capture("local-player-second")
        app.buttons["关闭本地播放"].tap()
        XCTAssertTrue(app.staticTexts["localTitle"].waitForExistence(timeout: 5))
        rows.firstMatch.tap()
        XCTAssertTrue(app.buttons["关闭本地播放"].waitForExistence(timeout: 10))
        edgeSwipeBack(app)
        XCTAssertTrue(app.staticTexts["localTitle"].waitForExistence(timeout: 5),
                      "本地播放器不支持左边缘右滑退出")
    }

    @MainActor func testPausedMacHandoffWhenConfigured() throws {
        guard let value = ProcessInfo.processInfo.environment["GUOGUO_HANDOFF_PORT"],
              let port = UInt16(value), port > 0 else { throw XCTSkip("需要进度接力测试服务") }
        let app = launch(fixturePort: port)
        app.tabBars.buttons["本地"].tap()
        app.buttons["localFromMac"].tap()
        let rows = app.buttons.matching(identifier: "lanMediaRow")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
        rows.firstMatch.tap()
        let elapsed = app.staticTexts["playerElapsed"]
        let pause = app.buttons["暂停"]
        let keep = app.buttons["保留手机进度"]
        XCTAssertTrue(pause.waitForExistence(timeout: 10))
        waitUntil(NSPredicate(format: "label >= %@", "00:15"), for: elapsed,
                  timeout: 2, message: "没有从 Mac 刚暂停的位置续播")
        capture("handoff-resume")
        XCTAssertFalse(keep.waitForExistence(timeout: 11), "暂停的 Mac 不应反复抢回播放进度")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28)).tap()
        XCTAssertTrue(pause.waitForExistence(timeout: 4))
        pause.tap()
        XCTAssertTrue(app.buttons["播放"].waitForExistence(timeout: 4))
        XCTAssertGreaterThanOrEqual(elapsed.label, "00:25")
        app.buttons["播放"].tap()
        waitUntil(NSPredicate(format: "label >= %@", "00:35"), for: elapsed,
                  timeout: 3, message: "暂停后继续播放没有接上 Mac 的新位置")
        XCTAssertFalse(keep.exists)
        edgeSwipeBack(app)
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        rows.element(boundBy: 1).tap()
        XCTAssertTrue(pause.waitForExistence(timeout: 8))
        pause.tap()
        XCTAssertTrue(keep.waitForExistence(timeout: 4))
        keep.tap()
        let updated = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "00:20")).firstMatch
        XCTAssertTrue(updated.waitForExistence(timeout: 4), "再次冲突时应显示最新 Mac 位置")
        capture("handoff-new-conflict")
        keep.tap()
        XCTAssertTrue(keep.waitForNonExistence(timeout: 5), "确认后仍使用旧进度版本")
        XCTAssertTrue(pause.waitForExistence(timeout: 3))
        pause.tap()
        let useMac = app.buttons["使用 Mac 进度"]
        XCTAssertTrue(useMac.waitForExistence(timeout: 5))
        useMac.tap()
        waitUntil(NSPredicate(format: "label >= %@", "00:30"), for: elapsed,
                  timeout: 3, message: "选择使用 Mac 进度后没有跳转")
        XCTAssertTrue(pause.waitForExistence(timeout: 3))
        edgeSwipeBack(app)
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor func testLoopbackPlayerWhenConfigured() throws {
        guard let value = ProcessInfo.processInfo.environment["GUOGUO_LAN_TEST_PORT"],
              let port = UInt16(value), port > 0 else { throw XCTSkip("需要本机测试视频服务") }
        let app = launch(fixturePort: port)
        app.tabBars.buttons["本地"].tap()
        XCTAssertTrue(app.buttons["localOpenFolder"].waitForExistence(timeout: 4))
        capture("local-empty-before-mac")
        app.buttons["localFromMac"].tap()
        let media = app.buttons["lanMediaRow"].firstMatch
        XCTAssertTrue(media.waitForExistence(timeout: 10))
        media.tap()
        let pause = app.buttons["暂停"]
        XCTAssertTrue(pause.waitForExistence(timeout: 15))
        pause.tap()
        let playlist = app.buttons["lanPlaylist"]
        XCTAssertTrue(playlist.waitForExistence(timeout: 5))
        XCTAssertTrue(playlist.label.contains("1 / 2"))
        playlist.tap()
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "选集 ·")
        ).firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "remoteQueueButton").count, 2)
        capture("remote-queue")
        app.buttons.matching(identifier: "remoteQueueButton").element(boundBy: 1).tap()
        XCTAssertTrue(app.buttons["playerPanelDone"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["播放速度"].exists)
        XCTAssertTrue(app.staticTexts["Demo-2.mp4"].exists)
        waitUntil(NSPredicate(format: "label CONTAINS %@", "2 / 2"), for: playlist,
                  timeout: 5, message: "共享选集没有切到第二个视频")
        app.buttons["上一个"].tap()
        XCTAssertTrue(app.buttons["播放速度"].exists)
        waitUntil(NSPredicate(format: "label CONTAINS %@", "1 / 2"), for: playlist,
                  timeout: 5, message: "共享播放器没有切回第一个视频")
        XCTAssertTrue(pause.waitForExistence(timeout: 4))
        pause.tap()
        let speed = app.buttons["播放速度"]
        speed.tap()
        let choice = app.buttons["1.5×"]
        waitUntil(NSPredicate(format: "isHittable == YES"), for: choice,
                  timeout: 4, message: "共享播放器倍速面板未就绪")
        capture("remote-choices")
        choice.tap()
        XCTAssertTrue(app.buttons["播放"].waitForExistence(timeout: 5))
        XCTAssertEqual(speed.value as? String, "1.5×")
        capture("remote-speed")
        app.buttons["播放"].tap()
        let surface = app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.38))
        surface.press(forDuration: 1.3)
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        pause.tap()
        XCTAssertEqual(speed.value as? String, "1.5×")

        app.buttons["playerRotate"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["playerBattery"].waitForExistence(timeout: 5))
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        XCTAssertGreaterThan(playlist.frame.midX, app.frame.midX)
        verifyOrientationLock(app, captureName: "remote-landscape-locked")

        edgeSwipeBack(app)
        XCTAssertTrue(media.waitForExistence(timeout: 5))
        capture("remote-after-exit")
    }

    @MainActor func testLoopbackDeleteWhenConfigured() throws {
        guard let value = ProcessInfo.processInfo.environment["GUOGUO_LAN_TEST_PORT"],
              let port = UInt16(value), port > 0 else { throw XCTSkip("需要本机测试视频服务") }
        let app = launch(fixturePort: port)
        app.tabBars.buttons["本地"].tap()
        app.buttons["localFromMac"].tap()
        XCTAssertTrue(app.buttons["lanMediaRow"].firstMatch.waitForExistence(timeout: 10))
        let demo = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "Demo.mp4")
        ).firstMatch
        XCTAssertTrue(demo.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "lanMediaRow").count, 2)
        demo.swipeLeft()
        let delete = app.buttons["删除"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "共享视频左滑后没有显示删除操作")
        capture("remote-delete-action")
        delete.tap()

        let deleteTitle = app.staticTexts["永久删除这个视频？"]
        XCTAssertTrue(deleteTitle.waitForExistence(timeout: 5), "删除前没有显示二次确认")
        let warning = app.staticTexts.matching(
            NSPredicate(
                format: "label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@",
                "彻底删除", "不会进入废纸篓", "无法恢复"
            )
        ).firstMatch
        XCTAssertTrue(warning.exists, "确认提示没有明确说明永久删除且不进废纸篓")
        capture("remote-delete-confirmation")

        app.buttons["取消"].tap()
        XCTAssertTrue(deleteTitle.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "lanMediaRow").count, 2,
                       "取消删除后视频不应从列表消失")
        if !delete.isHittable {
            demo.swipeLeft()
        }
        waitUntil(NSPredicate(format: "isHittable == YES"), for: delete,
                  timeout: 5, message: "取消后无法再次打开删除操作")
        delete.tap()
        XCTAssertTrue(deleteTitle.waitForExistence(timeout: 5))
        app.buttons["永久删除"].tap()

        XCTAssertTrue(demo.waitForNonExistence(timeout: 10), "永久删除后视频仍在列表中")
        XCTAssertEqual(app.buttons.matching(identifier: "lanMediaRow").count, 1)
        XCTAssertTrue(app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "Demo-2.mp4")
        ).firstMatch.waitForExistence(timeout: 5))
        capture("remote-after-delete")
    }

    @MainActor func testTrustAndAutomaticSyncWithoutVideos() throws {
        guard let value = ProcessInfo.processInfo.environment["GUOGUO_TRUST_TEST_PORT"],
              let port = UInt16(value), port > 0 else { throw XCTSkip("需要一次信任测试服务") }
        let app = launch(lanSync: true, fixturePort: port)
        app.tabBars.buttons["本地"].tap()
        app.buttons["localFromMac"].tap()
        let server = app.buttons["lanServerRow"].firstMatch
        XCTAssertTrue(server.waitForExistence(timeout: 8))
        capture("trust-new")
        server.tap()
        XCTAssertTrue(app.staticTexts["lanConfirmation"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.staticTexts["lanConfirmation"].label, "5732")
        capture("trust-waiting")
        XCTAssertTrue(app.staticTexts["Mac 上没有共享视频"].waitForExistence(timeout: 10))
        let sync = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "最近同步")).firstMatch
        XCTAssertTrue(sync.waitForExistence(timeout: 5))
        capture("trust-empty")
        app.terminate()
        let relaunched = launch(lanSync: true, fixturePort: port)
        relaunched.tabBars.buttons["我的"].tap()
        let row = relaunched.buttons["historyRow"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertTrue(row.label.contains("接力测试"))
        capture("trust-automatic-sync")
    }

    @MainActor func testTrustedMacRelaunchWhenConfigured() throws {
        guard ProcessInfo.processInfo.environment["GUOGUO_LAN_TEST_SERVER_ID"] != nil else {
            throw XCTSkip("需要临时 Mac 共享实例和样片")
        }
        let app = launch(lanSync: true)
        app.tabBars.buttons["本地"].tap()
        app.buttons["localFromMac"].tap()
        let first = app.buttons["lanMediaRow"].firstMatch
        if !first.waitForExistence(timeout: 3) {
            let nearby = app.buttons["lanServerRow"].firstMatch
            XCTAssertTrue(nearby.waitForExistence(timeout: 12))
            nearby.tap()
            XCTAssertTrue(app.staticTexts["lanConfirmation"].waitForExistence(timeout: 8))
            capture("native-waiting")
        }
        XCTAssertTrue(first.waitForExistence(timeout: 100))
        XCTAssertEqual(app.buttons.matching(identifier: "lanMediaRow").count, 6)
        capture("native-connected")
        let disconnected = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "正在查找")).firstMatch
        XCTAssertTrue(disconnected.waitForExistence(timeout: 100), "请重启临时 Mac 实例")
        XCTAssertTrue(first.waitForExistence(timeout: 90), "端口变化后没有自动连接")
        XCTAssertFalse(app.staticTexts["lanConfirmation"].exists)
        capture("native-reconnected")
    }

    @MainActor func testLANRemotePlaybackWhenConfigured() throws {
        guard ProcessInfo.processInfo.environment["GUOGUO_LAN_DIRECT_CONNECT"] == "1" else {
            throw XCTSkip("需要先启动 Mac 局域网共享，并设置 GUOGUO_LAN_DIRECT_CONNECT=1")
        }
        let app = launch(lanSync: true)
        app.tabBars.buttons["本地"].tap()
        XCTAssertTrue(app.staticTexts["localTitle"].waitForExistence(timeout: 5))
        app.buttons["localFromMac"].tap()
        XCTAssertTrue(app.navigationBars["来自 Mac"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.textFields["lanPairingCode"].exists, "界面不应再要求配对码")
        XCTAssertFalse(app.buttons["lanConnect"].exists)
        let server = app.buttons["lanServerRow"].firstMatch
        if server.waitForExistence(timeout: 3) { server.tap() }
        let media = app.buttons["lanMediaRow"].firstMatch
        XCTAssertTrue(media.waitForExistence(timeout: 90), "请在 Mac 轻果中确认首次信任请求")
        capture("lan-media-list")
        media.tap()
        XCTAssertTrue(app.buttons["关闭"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["暂停"].waitForExistence(timeout: 60))
        Thread.sleep(forTimeInterval: 4)
        XCTAssertFalse(app.buttons["关闭"].exists, "远程播放控制栏应自动隐藏")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["关闭"].waitForExistence(timeout: 5), "点击画面后无法唤回远程播放控制栏")
        app.buttons["暂停"].tap()
        XCTAssertTrue(app.buttons["播放"].waitForExistence(timeout: 5))
        capture("lan-remote-player")
        edgeSwipeBack(app)
        XCTAssertTrue(app.navigationBars["来自 Mac"].waitForExistence(timeout: 10),
                      "远程播放器不支持左边缘右滑退出")
        XCTAssertTrue(app.buttons["lanMediaRow"].firstMatch.waitForExistence(timeout: 10))
        capture("lan-after-playback")

        let e04 = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "S01E04")).firstMatch
        XCTAssertTrue(e04.waitForExistence(timeout: 10))
        e04.tap()
        XCTAssertTrue(app.buttons["关闭"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["暂停"].waitForExistence(timeout: 45),
                      "hev1 标记的 S01E04 没有进入播放状态")
        capture("lan-e04-player")
        app.buttons["暂停"].tap()
        XCTAssertTrue(app.buttons["播放"].waitForExistence(timeout: 5))
        edgeSwipeBack(app)
        XCTAssertTrue(app.navigationBars["来自 Mac"].waitForExistence(timeout: 10))

        app.navigationBars["来自 Mac"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["localTitle"].waitForExistence(timeout: 5))
        app.tabBars.buttons["我的"].tap()
        XCTAssertTrue(app.staticTexts["myTitle"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["historyRow"].firstMatch.waitForExistence(timeout: 10),
                      "Mac 的观看历史没有同步到手机")
        capture("lan-synced-library")
        app.buttons["我的系列"].tap()
        XCTAssertTrue(app.navigationBars["我的系列"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["followedAlbum"].firstMatch.waitForExistence(timeout: 10),
                      "Mac 的追更数据没有同步到手机")
    }
}
