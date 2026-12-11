import XCTest

@MainActor
final class JobFailureReviewUITests: XCTestCase {
    func testFailedJobsCanBeReviewedIndividuallyInAScrollableSheet() throws {
        continueAfterFailure = false
        let directory = FileManager.default.temporaryDirectory.appending(path: "OctoRunner-failures-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try writeFailures(to: directory)
        let app = XCUIApplication()
        app.launchEnvironment["OCTORUNNER_WORKFLOW_UI_TEST_DIRECTORY"] = directory.path
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-preferences.language", "en"]
        app.launch()
        defer { app.terminate() }

        let review = app.buttons.matching(NSPredicate(format: "label IN %@",
            ["Mark these failures as reviewed", "Review failed jobs"])).firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 15))
        review.click()

        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), "Reviewing failures should open a dialog.")
        let list = sheet.scrollViews["JobFailureReviewList"]
        let close = sheet.buttons["Close"]
        let first = sheet.buttons["ReviewJobFailure-115"]
        let next = sheet.buttons["ReviewJobFailure-114"]
        let last = sheet.buttons["ReviewJobFailure-101"]
        let lastRowIsVisible = NSPredicate { _, _ in
            last.exists && last.isHittable && list.frame.contains(last.frame.midpoint)
        }
        XCTAssertTrue(list.exists)
        XCTAssertTrue(first.isHittable)
        XCTAssertTrue(next.isHittable)
        XCTAssertTrue(close.isHittable)
        XCTAssertFalse(lastRowIsVisible.evaluate(with: nil))
        first.click()
        XCTAssertTrue(first.waitForNonExistence(timeout: 5))
        XCTAssertTrue(next.isHittable, "Other failures must stay in the open dialog.")

        var reachedLastRow = false
        for _ in 0..<3 {
            list.scroll(byDeltaX: 0, deltaY: -1200)
            let visible = XCTNSPredicateExpectation(predicate: lastRowIsVisible, object: nil)
            if XCTWaiter.wait(for: [visible], timeout: 3) == .completed {
                reachedLastRow = true
                break
            }
        }
        XCTAssertTrue(reachedLastRow, "Scrolling should bring the last failure into view and make it hittable.")
        XCTAssertTrue(close.isHittable, "Closing must remain available while the list scrolls.")
        close.click()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        XCTAssertTrue(review.exists, "Closing the dialog must leave the other failures unreviewed.")
    }

    private func writeFailures(to directory: URL) throws {
        let formatter = ISO8601DateFormatter()
        let now = Date.now
        let jobs: [[String: Any]] = (1...15).map { number in
            let completedAt = formatter.string(from: now.addingTimeInterval(Double(number - 30)))
            return ["id": 100 + number, "run_id": 10, "name": "Fixture Failure \(number)", "status": "completed",
                    "conclusion": "failure", "completed_at": completedAt, "runner_id": 31, "runner_name": "Fixture Runner"]
        }
        let run: [String: Any] = ["id": 10, "run_attempt": 1, "name": "Fixture CI", "status": "completed",
                                   "conclusion": "failure", "head_branch": "main", "head_sha": "abc123"]
        try JSONSerialization.data(withJSONObject: [["run": run, "jobs": jobs]])
            .write(to: directory.appending(path: "history.json"))
    }
}

private extension CGRect {
    var midpoint: CGPoint { CGPoint(x: midX, y: midY) }
}
