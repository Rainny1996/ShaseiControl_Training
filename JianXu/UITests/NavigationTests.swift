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

        let settings = app.tabBars.buttons["设置"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        let configuration = app.textFields["configuration-name"]
        XCTAssertTrue(configuration.waitForExistence(timeout: 5))
        configuration.tap()
        configuration.typeText("V01")
        let expected = configuration.value as? String
        XCTAssertTrue(expected?.contains("V01") == true)
        app.buttons["保存配置"].tap()
        XCTAssertTrue(app.staticTexts["配置已保存。"].waitForExistence(timeout: 5))
        app.buttons["进入演示"].tap()
        XCTAssertTrue(app.staticTexts["演示资料"].waitForExistence(timeout: 5))
        app.tabBars.buttons["历史"].tap()
        XCTAssertTrue(app.staticTexts["个人训练"].waitForExistence(timeout: 5))
        app.buttons["退出演示"].tap()
        settings.tap()
        XCTAssertEqual(configuration.value as? String, expected)

        app.terminate()
        app.launch()
        XCTAssertTrue(password.waitForExistence(timeout: 10))
        password.tap()
        password.typeText("Testpass123")
        app.buttons["解锁"].tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        XCTAssertTrue(configuration.waitForExistence(timeout: 5))
        XCTAssertEqual(configuration.value as? String, expected)
    }
}
