import XCTest
import MidasCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class SafetyAndCommandTests: XCTestCase {
    func testEnglishRiskyPhrasesRespectWordBoundaries() {
        XCTAssertEqual(SafetyRules.riskyPhrase(in: "Delete Draft"), "delete")
        XCTAssertEqual(SafetyRules.riskyPhrase(in: "Don’t Save"), "don't save")
        XCTAssertEqual(SafetyRules.riskyPhrase(in: "Log out"), "log out")
        XCTAssertNil(SafetyRules.riskyPhrase(in: "Sender"))
        XCTAssertNil(SafetyRules.riskyPhrase(in: "Resetting view"))
        XCTAssertNil(SafetyRules.riskyPhrase(in: "Open Settings"))
    }

    func testChineseRiskyAndMoneyPhrases() {
        XCTAssertEqual(SafetyRules.riskyPhrase(in: "删除邮件"), "删除")
        XCTAssertEqual(SafetyRules.riskyPhrase(in: "移到废纸篓"), "移到废纸篓")
        XCTAssertEqual(SafetyRules.riskyPhrase(in: "发送消息"), "发送")
        XCTAssertEqual(SafetyRules.riskyPhrase(in: "退出登录"), "退出登录")

        let payRisk = SafetyRules.evaluate(
            tool: "click",
            input: ["id": 3],
            label: "立即支付",
            appName: "Shop",
            bundleID: "com.example.shop",
            grants: []
        )
        XCTAssertNotNil(payRisk)
        XCTAssertEqual(payRisk?.canRemember, false)
    }

    func testMoneyPhrasesTakePriorityOverGeneralRiskyPhrases() {
        let english = SafetyRules.evaluate(
            tool: "click",
            input: ["id": 1],
            label: "Confirm Purchase",
            appName: "Store",
            bundleID: "com.example.store",
            grants: ["com.example.store|confirm"]
        )
        XCTAssertNotNil(english)
        XCTAssertEqual(english?.grantKey, "com.example.store|purchase")
        XCTAssertEqual(english?.canRemember, false)

        let submitPayment = SafetyRules.evaluate(
            tool: "click",
            input: ["id": 2],
            label: "Submit Payment",
            appName: "Store",
            bundleID: "com.example.store",
            grants: ["com.example.store|submit"]
        )
        XCTAssertNotNil(submitPayment)
        XCTAssertEqual(submitPayment?.canRemember, false)

        let chinese = SafetyRules.evaluate(
            tool: "click",
            input: ["id": 3],
            label: "确认支付",
            appName: "Store",
            bundleID: "com.example.store",
            grants: ["com.example.store|确认"]
        )
        XCTAssertNotNil(chinese)
        XCTAssertEqual(chinese?.grantKey, "com.example.store|支付")
        XCTAssertEqual(chinese?.canRemember, false)
    }

    func testGrantsAndShortcutsAndMessagingApps() {
        let allowed = SafetyRules.evaluate(
            tool: "click",
            input: ["id": 1],
            label: "Delete",
            appName: "Finder",
            bundleID: "com.apple.finder",
            grants: ["com.apple.finder|delete"]
        )
        XCTAssertNil(allowed)

        XCTAssertEqual(SafetyRules.canonicalCombo("Shift+Command+Q"), "cmd+shift+q")
        XCTAssertEqual(SafetyRules.canonicalCombo("⌘+backspace"), "cmd+delete")

        let quitKey = SafetyRules.evaluate(
            tool: "key",
            input: ["combo": "Command+Q"],
            label: nil,
            appName: "Notes",
            bundleID: "com.apple.Notes",
            grants: []
        )
        XCTAssertEqual(quitKey?.grantKey, "com.apple.Notes|key cmd+q")
        XCTAssertEqual(quitKey?.canRemember, true)

        let wechatReturn = SafetyRules.evaluate(
            tool: "key",
            input: ["combo": "enter"],
            label: nil,
            appName: "WeChat",
            bundleID: "com.tencent.xinWeChat",
            grants: []
        )
        XCTAssertEqual(wechatReturn?.grantKey, "com.tencent.xinWeChat|send")

        let slackNewline = SafetyRules.evaluate(
            tool: "type_text",
            input: ["text": "hello\n"],
            label: nil,
            appName: "Slack",
            bundleID: "com.tinyspeck.slackmacgap",
            grants: []
        )
        XCTAssertNotNil(slackNewline)

        let notesReturn = SafetyRules.evaluate(
            tool: "key",
            input: ["combo": "return"],
            label: nil,
            appName: "Notes",
            bundleID: "com.apple.Notes",
            grants: []
        )
        XCTAssertNil(notesReturn)
    }

    func testExcludedAppsMatchLocalizedNamesViaBundleID() {
        let defaults = ["1password", "bitwarden", "keychain access", "passwords", "terminal", "iterm2", "warp"]

        // Localized Chinese names are still protected when their default English names are listed.
        XCTAssertTrue(SafetyRules.isExcluded(appName: "终端", bundleID: "com.apple.Terminal", excludedEntries: defaults))
        XCTAssertTrue(SafetyRules.isExcluded(appName: "密码", bundleID: "com.apple.Passwords", excludedEntries: defaults))
        XCTAssertTrue(SafetyRules.isExcluded(appName: "钥匙串访问", bundleID: "com.apple.keychainaccess", excludedEntries: defaults))

        // Removing Terminal from Settings allows controlling Terminal again.
        let withoutTerminal = defaults.filter { $0 != "terminal" }
        XCTAssertFalse(SafetyRules.isExcluded(appName: "终端", bundleID: "com.apple.Terminal", excludedEntries: withoutTerminal))

        // Direct bundle ID entry works too.
        XCTAssertTrue(SafetyRules.isExcluded(appName: "MyApp", bundleID: "com.example.secret", excludedEntries: ["com.example.secret"]))
    }

    func testSpokenChoiceEnglishAndChinese() {
        // Permission: "no" always wins over "yes".
        XCTAssertEqual(SpokenChoice.match(text: "don't do it", isPermission: true, buttonCount: 3, options: []), 2)
        XCTAssertEqual(SpokenChoice.match(text: "不同意", isPermission: true, buttonCount: 3, options: []), 2)
        XCTAssertEqual(SpokenChoice.match(text: "不要允许", isPermission: true, buttonCount: 3, options: []), 2)
        XCTAssertEqual(SpokenChoice.match(text: "always allow", isPermission: true, buttonCount: 3, options: []), 1)
        XCTAssertEqual(SpokenChoice.match(text: "总是允许", isPermission: true, buttonCount: 3, options: []), 1)
        // Two-button permission (e.g. money): "always" only maps to index 0 (Allow once).
        XCTAssertEqual(SpokenChoice.match(text: "always", isPermission: true, buttonCount: 2, options: []), 0)
        XCTAssertEqual(SpokenChoice.match(text: "好的", isPermission: true, buttonCount: 3, options: []), 0)
        // Ordinary Chinese phrases containing 是/好/行 must never accidentally approve.
        XCTAssertNil(SpokenChoice.match(text: "但是", isPermission: true, buttonCount: 3, options: []))
        XCTAssertNil(SpokenChoice.match(text: "还是", isPermission: true, buttonCount: 3, options: []))
        XCTAssertNil(SpokenChoice.match(text: "是吗", isPermission: true, buttonCount: 3, options: []))
        XCTAssertNil(SpokenChoice.match(text: "我是说等一下", isPermission: true, buttonCount: 3, options: []))

        // Questions with choices.
        let options = ["Save to Desktop", "Save to Downloads", "Cancel"]
        XCTAssertEqual(SpokenChoice.match(text: "second", isPermission: false, buttonCount: 3, options: options), 1)
        XCTAssertEqual(SpokenChoice.match(text: "第三个", isPermission: false, buttonCount: 3, options: options), 2)
        XCTAssertEqual(SpokenChoice.match(text: "Save to Desktop", isPermission: false, buttonCount: 3, options: options), 0)
        XCTAssertNil(SpokenChoice.match(text: "put it in Documents instead", isPermission: false, buttonCount: 3, options: options))
        // Ordinary Chinese phrases containing numerals must remain free-form answers.
        XCTAssertNil(SpokenChoice.match(text: "一下", isPermission: false, buttonCount: 3, options: options))
        XCTAssertNil(SpokenChoice.match(text: "一起", isPermission: false, buttonCount: 3, options: options))
        XCTAssertNil(SpokenChoice.match(text: "不要第一个", isPermission: false, buttonCount: 3, options: options))
    }

    func testLocalCommandMatching() {
        XCTAssertEqual(LocalCommand.match("left half"), .left)
        XCTAssertEqual(LocalCommand.match("snap window right"), .right)
        XCTAssertEqual(LocalCommand.match("fill the screen"), .fill)
        XCTAssertEqual(LocalCommand.match("center this window"), .center)
        XCTAssertEqual(LocalCommand.match("minimize"), .minimize)
        XCTAssertEqual(LocalCommand.match("scroll down a little"), .scroll("down"))
        XCTAssertEqual(LocalCommand.match("scroll up"), .scroll("up"))
        XCTAssertEqual(LocalCommand.match("stop autopilot"), .stopAutopilot)

        // Must NOT swallow ambiguous or non-window commands.
        XCTAssertNil(LocalCommand.match("put the left column in bold"))
        XCTAssertNil(LocalCommand.match("go left"))
        XCTAssertNil(LocalCommand.match("delete this window"))
    }

    func testRetryPolicy() {
        XCTAssertTrue(RetryPolicy.isRetryableStatus(429))
        XCTAssertTrue(RetryPolicy.isRetryableStatus(500))
        XCTAssertTrue(RetryPolicy.isRetryableStatus(503))
        XCTAssertFalse(RetryPolicy.isRetryableStatus(400))
        XCTAssertFalse(RetryPolicy.isRetryableStatus(401))
        XCTAssertFalse(RetryPolicy.isRetryableStatus(404))

        XCTAssertTrue(RetryPolicy.isRetryableError(URLError(.timedOut)))
        XCTAssertTrue(RetryPolicy.isRetryableError(URLError(.networkConnectionLost)))
        XCTAssertFalse(RetryPolicy.isRetryableError(URLError(.notConnectedToInternet)))
        XCTAssertFalse(RetryPolicy.isRetryableError(URLError(.badURL)))

        XCTAssertEqual(RetryPolicy.delay(retryAfterHeader: nil), 1.0)
        XCTAssertEqual(RetryPolicy.delay(retryAfterHeader: "3.5"), 3.5)
        XCTAssertEqual(RetryPolicy.delay(retryAfterHeader: "0"), 0.2)
        XCTAssertEqual(RetryPolicy.delay(retryAfterHeader: "99"), 10.0)
        XCTAssertEqual(RetryPolicy.delay(retryAfterHeader: "not-a-date"), 1.0)

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let header = formatter.string(from: now.addingTimeInterval(4))
        XCTAssertEqual(RetryPolicy.delay(retryAfterHeader: header, now: now), 4.0, accuracy: 0.1)
    }
}
