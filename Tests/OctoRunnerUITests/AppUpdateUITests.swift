import XCTest

@MainActor
final class AppUpdateUITests: XCTestCase {
    func testUpdateResultStaysVisibleAcrossDashboardSections() throws {
        continueAfterFailure = false
        let (app, directory) = try launchFixture()
        let telemetry = app.outlines.staticTexts["Host Telemetry"].firstMatch
        XCTAssertTrue(telemetry.waitForExistence(timeout: 10), app.debugDescription)
        telemetry.click()
        checkForUpdates(in: app)

        let installButtons = app.buttons.matching(identifier: "Install & Relaunch")
        let install = installButtons.firstMatch
        XCTAssertTrue(install.waitForExistence(timeout: 5), "The update result must be visible from Host Telemetry.")
        for section in ["Jobs & Workflow Runs", "App Settings", "All Runners"] {
            app.outlines.staticTexts[section].firstMatch.click()
            XCTAssertEqual(installButtons.count, 1, section)
            XCTAssertTrue(install.isHittable, "The same update banner should remain visible in \(section).")
        }

        try Data().write(to: directory.appendingPathComponent("update-check-failure"))
        telemetry.click()
        checkForUpdates(in: app)
        let failurePrefix = "Update check failed:"
        let failure = app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@ OR value BEGINSWITH %@", failurePrefix, failurePrefix)).firstMatch
        XCTAssertTrue(failure.waitForExistence(timeout: 5), "A failed recheck should be visible over the prior update.")
        app.buttons["Dismiss"].firstMatch.click()
        XCTAssertTrue(install.isHittable, "Dismissing the error should reveal the previous release.")
    }

    func testDashboardAppearsAfterUpdateStartupFinishes() throws {
        continueAfterFailure = false
        let (app, directory) = try launchFixture(simulateUpdateStartup: true)
        XCTAssertTrue(app.windows["OctoRunner"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        let dashboard = app.outlines.staticTexts["All Runners"].firstMatch
        XCTAssertFalse(dashboard.exists, "The dashboard must wait for update startup.")
        try Data().write(to: directory.appendingPathComponent("startup-released"))
        XCTAssertTrue(dashboard.waitForExistence(timeout: 10), "The dashboard must appear after startup is released.")
    }

    private func checkForUpdates(in app: XCUIApplication) {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "@fixture")).firstMatch.click()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Check for Updates")).firstMatch.click()
    }

    private func launchFixture(simulateUpdateStartup: Bool = false) throws -> (XCUIApplication, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try Data("[]".utf8).write(to: directory.appendingPathComponent("history.json"))
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }

        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-preferences.language", "en"]
        app.launchEnvironment["OCTORUNNER_WORKFLOW_UI_TEST_DIRECTORY"] = directory.path
        if simulateUpdateStartup {
            app.launchEnvironment["OCTORUNNER_UPDATE_STARTUP_UI_TEST"] = "1"
        }
        app.launch()
        return (app, directory)
    }
}
