import XCTest
import MidasCore

final class AutopilotTests: XCTestCase {
    func testOnlyExplicitActModeCanRequestControl() {
        XCTAssertEqual(AutopilotMode(proposed: "act"), .act)
        for value in [nil, "watch", "true", " ACT ", "watch and act", ""] {
            XCTAssertEqual(AutopilotMode(proposed: value), .watch)
        }
    }

    func testWatchOnlyDoesNotDriveTheMacOrAskQuestions() {
        for tool in ["look", "read", "screenshot"] {
            XCTAssertTrue(AutopilotMode.watch.allows(tool))
            XCTAssertTrue(AutopilotMode.act.allows(tool))
        }
        for tool in ["click", "click_at", "key", "type_text", "set_value", "move_window",
                     "menu", "scroll", "ask_user"] {
            XCTAssertFalse(AutopilotMode.watch.allows(tool))
            XCTAssertTrue(AutopilotMode.act.allows(tool))
        }
        for mode in [AutopilotMode.watch, .act] {
            for tool in ["", "start_autopilot", "stop_autopilot", "unknown"] {
                XCTAssertFalse(mode.allows(tool))
            }
        }
    }

    func testWindowChangesDuringRequestAreStillVisible() {
        var progress = WatchProgress(interval: 5)
        XCTAssertFalse(progress.needsCheck(nil))
        XCTAssertTrue(progress.needsCheck(10))
        // The build changes from 10 to 11 before the model replies about 10.
        progress.waiting(after: 10, acted: false)
        XCTAssertTrue(progress.needsCheck(11))
        XCTAssertFalse(progress.needsCheck(nil))
        XCTAssertFalse(progress.needsCheck(10)) // fleeting change reverted
        progress.waiting(after: 11, acted: false)
        XCTAssertFalse(progress.needsCheck(11))
    }

    func testRequestBudgetAlsoAppliesToRetriesAndNestedTurns() {
        let start = Date(timeIntervalSince1970: 0)
        var budget = WatchBudget(started: start, duration: 1800, requests: 40)
        for _ in 1...40 { XCTAssertTrue(budget.reserveRequest(at: start)) }
        XCTAssertFalse(budget.reserveRequest(at: start))
        XCTAssertEqual(budget.remaining, 0)

        var timer = WatchBudget(started: start, duration: 1800, requests: 40)
        XCTAssertTrue(timer.reserveRequest(at: start.addingTimeInterval(1799)))
        XCTAssertFalse(timer.reserveRequest(at: start.addingTimeInterval(1800)))
        XCTAssertEqual(timer.remaining, 39)
    }

    func testBusyWindowBacksOffAndActionsResetTheDelay() {
        var progress = WatchProgress(interval: 5)
        for (index, seconds) in [5, 10, 20, 40, 60, 60, 60].enumerated() {
            progress.waiting(after: index, acted: false)
            XCTAssertEqual(progress.delay, Double(seconds))
        }
        progress.waiting(after: 10, acted: true)
        XCTAssertEqual(progress.delay, 5)
    }

    func testOnlyFailedReadsMayBeRetried() {
        var progress = WatchProgress(interval: 5)
        progress.waiting(after: 1, acted: false)
        XCTAssertTrue(progress.shouldRetry(acted: false))
        XCTAssertEqual(progress.delay, 20)
        XCTAssertTrue(progress.needsCheck(2))
        XCTAssertTrue(progress.shouldRetry(acted: false))
        XCTAssertFalse(progress.shouldRetry(acted: false))
        progress.waiting(after: 2, acted: false)
        XCTAssertTrue(progress.shouldRetry(acted: false))
        XCTAssertFalse(progress.shouldRetry(acted: true))
    }

    func testWatchRepliesHaveUnambiguousTerminalStates() {
        XCTAssertEqual(WatchVerdict(" Wait.\n"), .wait)
        XCTAssertEqual(WatchVerdict("DONE: Build failed: tests timed out."), .done("Build failed: tests timed out."))
        XCTAssertEqual(WatchVerdict("done: 完成"), .done("完成"))
        XCTAssertEqual(WatchVerdict("BLOCKED: No logs"), .blocked("No logs"))
        for reply in ["", "DONETODAY", "cannot WAIT", "BLOCKED:"] {
            guard case .blocked = WatchVerdict(reply) else { return XCTFail(reply) }
        }
    }

    func testMenuShowsTheResultAndOnlyMarksUnattendedOutcomes() {
        let result = WatchSummary(app: "Safari", result: "Done: Build failed\n  in tests.")
        XCTAssertEqual(result.title, "✦ Safari · Build failed in tests.")
        XCTAssertTrue(result.needsAttention)
        XCTAssertTrue(WatchSummary(app: "Safari", result: "Stopped: the window was closed").needsAttention)
        XCTAssertFalse(WatchSummary(app: "Safari", result: "Stopped by you").needsAttention)
        XCTAssertFalse(WatchSummary(app: "Safari", result: "Replaced by a new auto-pilot").needsAttention)
        let long = WatchSummary(app: "X", result: "Done: " + String(repeating: "中", count: 800))
        XCTAssertTrue(long.title.hasSuffix("…"))
        XCTAssertEqual(long.detail.count, 500)
    }
}
