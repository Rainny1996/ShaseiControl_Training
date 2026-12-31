import XCTest

final class NavigationTests: XCTestCase {
    func testUnlockedTabsAndConfigurationSurviveRestart() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        let password = app.secureTextFields["application-password"]
        XCTAssertTrue(password.waitForExistence(timeout: 10))
        password.tap()
        password.typeText("Testpass123")
        let confirmation = app.secureTextFields["confirm-password"]
        XCTAssertTrue(confirmation.exists)
        confirmation.tap()
        confirmation.typeText("Testpass123")
        app.buttons["下一步"].tap()
        app.switches["recovery-code-recorded"].tap()
        app.buttons["确认并打开资料库"].tap()

        let homeReady = app.staticTexts["library-home-ready"]
        XCTAssertTrue(homeReady.waitForExistence(timeout: 30), "解锁后未出现首页资料库")
        let settings = app.buttons["tab-settings"]
        XCTAssertTrue(settings.isHittable, "首页已出现，但设置入口不可点击")
        settings.tap()
        let configuration = app.textFields["configuration-name"]
        XCTAssertTrue(configuration.waitForExistence(timeout: 5))
        configuration.tap()
        configuration.typeText("V01")
        let expected = configuration.value as? String
        XCTAssertTrue(expected?.contains("V01") == true)
        app.buttons["保存配置"].tap()
        XCTAssertTrue(app.staticTexts["配置已保存。"].waitForExistence(timeout: 5))
        let demo = app.buttons["toggle-demo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 10), "保存后未找到演示入口")
        if !demo.isHittable { app.swipeUp() }
        XCTAssertTrue(demo.isHittable, "保存后演示入口不可点击")
        demo.tap()
        XCTAssertTrue(app.staticTexts["演示资料"].waitForExistence(timeout: 5))
        app.buttons["tab-history"].tap()
        let trainingTitle = app.descendants(matching: .any)["history-title-个人训练"].firstMatch
        XCTAssertTrue(trainingTitle.waitForExistence(timeout: 10))
        app.buttons["退出演示"].tap()
        settings.tap()
        XCTAssertEqual(configuration.value as? String, expected)

        app.terminate()
        app.launch()
        XCTAssertTrue(password.waitForExistence(timeout: 10))
        password.tap()
        password.typeText("Testpass123")
        app.buttons["解锁"].tap()
        XCTAssertTrue(homeReady.waitForExistence(timeout: 30), "重启解锁后未出现首页资料库")
        XCTAssertTrue(settings.isHittable, "重启解锁后设置入口不可点击")
        settings.tap()
        XCTAssertTrue(configuration.waitForExistence(timeout: 5))
        XCTAssertEqual(configuration.value as? String, expected)

        let preferences = app.buttons["training-preferences"]
        XCTAssertTrue(preferences.waitForExistence(timeout: 5))
        preferences.tap()
        let preview = app.buttons["preview-voice"]
        if !preview.waitForExistence(timeout: 3) || !preview.isHittable { app.swipeUp() }
        XCTAssertTrue(preview.waitForExistence(timeout: 5), "设置展开后没有试听按钮")
        XCTAssertTrue(preview.isHittable, "试听按钮不可点击")
        preview.tap()

        app.buttons["tab-home"].tap()
        let openTraining = app.buttons["开始停动训练"]
        XCTAssertTrue(openTraining.waitForExistence(timeout: 5))
        openTraining.tap()
        app.buttons["开始第一轮"].tap()
        XCTAssertTrue(app.buttons["停下来"].waitForExistence(timeout: 5))
        app.buttons["停下来"].tap()
        XCTAssertTrue(app.staticTexts["调节与观察"].waitForExistence(timeout: 5))
        app.buttons["继续"].tap()
        app.buttons["pause-training"].tap()
        let resume = app.buttons["继续练习"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        resume.tap()
        app.buttons["end-training"].tap()
        let save = app.buttons["保存并退出"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        XCTAssertTrue(trainingTitle.waitForExistence(timeout: 10))
        app.buttons["tab-home"].tap()
        app.buttons["open-private"].tap()
        app.buttons["private-solo"].tap()
        app.buttons["private-backfill"].tap()
        let add = app.buttons["add-private-event"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let saveJournal = app.buttons["save-journal"]
        if !saveJournal.isHittable { app.swipeUp() }
        XCTAssertTrue(saveJournal.waitForExistence(timeout: 5))
        saveJournal.tap()
        let activityTitle = app.descendants(matching: .any)["history-title-个人活动"].firstMatch
        XCTAssertTrue(activityTitle.waitForExistence(timeout: 10))
    }
}
