import XCTest
import MidasCore

final class InteractionTests: XCTestCase {
    func testTapNeverStartsTheMicrophone() {
        var gesture = CommandGesture()
        XCTAssertTrue(gesture.press())
        XCTAssertFalse(gesture.press())
        XCTAssertEqual(gesture.release(), .type)
        XCTAssertFalse(gesture.hold())
        XCTAssertNil(gesture.release())
    }

    func testHoldDoesNotAlsoOpenAnEditor() {
        var gesture = CommandGesture()
        XCTAssertTrue(gesture.press())
        XCTAssertTrue(gesture.hold())
        XCTAssertFalse(gesture.hold())
        XCTAssertFalse(gesture.press())
        XCTAssertEqual(gesture.release(), .stopListening)
        XCTAssertNil(gesture.release())
        XCTAssertTrue(gesture.press())
        XCTAssertEqual(gesture.release(), .type)
    }

    func testCommandsInChinese() {
        XCTAssertEqual(LocalCommand.match("请把这个窗口放左边。"), .left)
        XCTAssertEqual(LocalCommand.match("帮我将窗口移到右边"), .right)
        XCTAssertEqual(LocalCommand.match("往下滚一点"), .scroll("down"))
        XCTAssertEqual(LocalCommand.match("向上滚动"), .scroll("up"))
        XCTAssertEqual(LocalCommand.match("窗口居中"), .center)
        XCTAssertEqual(LocalCommand.match("停止监控！"), .stopAutopilot)
        XCTAssertEqual(LocalCommand.match("最小化窗口"), .minimize)
        XCTAssertEqual(LocalCommand.match("把这个窗口铺满屏幕"), .fill)
        XCTAssertEqual(LocalCommand.match("stop watching"), .stopAutopilot)
    }

    func testAmbiguousCommandsStayOutOfLocalDispatch() {
        for text in ["不要最小化", "取消监控后再删除", "把左边的字居中", "上", "请帮我把发票放左边"] {
            XCTAssertNil(LocalCommand.match(text), text)
        }
    }

    func testTextAlertsKeepTheirLiteral() throws {
        for text in ["等出现「Build failed」提醒我", "看到 Build failed 就提醒我。", "等出现「Build failed」就提醒我",
                     "Notify me when ‘Build failed’ appears", "Notify me when 'Build failed' appears",
                     "Notify me when “Build failed” appears.", "Tell me when Build failed appears"] {
            let alert = try XCTUnwrap(TextAlert(text))
            XCTAssertEqual(alert.phrase, "Build failed")
            XCTAssertTrue(alert.matches("CI · BUILD FAILED on main"))
            XCTAssertFalse(alert.matches("Build started"))
        }
        let literal = try XCTUnwrap(TextAlert("当「v0.2」出现时提醒我"))
        XCTAssertFalse(literal.matches("v0x2"))
        XCTAssertTrue(literal.matches("Release v0.2"))
    }

    func testAlertsDoNotConsumeFollowUpActions() {
        for text in ["等出现「」提醒我", "看到「完成」就提醒我并点击", "Watch this build. If it fails, tell me why.",
                     "Tell me when \"failed\" appears, then retry", "notify me when “offline appears",
                     "看到失败，点击重试就提醒我", "notify me when " + String(repeating: "a", count: 81) + " appears"] {
            XCTAssertNil(TextAlert(text), text)
        }
    }
}
