import Foundation

/// A risky action waiting for the user's OK.
public struct SafetyRisk: Equatable, Sendable {
    /// Shown to the user, e.g. "Click “Delete” in Finder?".
    public let question: String
    /// Identifies this kind of action in this app, for "always allow".
    public let grantKey: String
    /// False for anything involving money, which is asked every time.
    public let canRemember: Bool

    public init(question: String, grantKey: String, canRemember: Bool) {
        self.question = question
        self.grantKey = grantKey
        self.canRemember = canRemember
    }
}

/// Pure safety evaluation logic shared with tests. Enforced in code, independent of the model.
public enum SafetyRules {
    /// Never offered "always allow". Checked before general risky phrases so a label like
    /// "Confirm Purchase" or "确认支付" is classified as money rather than "confirm".
    private static let moneyWordPhrases = [
        "place order", "buy", "purchase", "pay", "payment", "checkout", "transfer",
    ]
    private static let moneyCJKPhrases = [
        "购买", "支付", "付款", "下单", "结算", "结账", "转账",
    ]
    public static let moneyPhrases: Set<String> = Set(moneyWordPhrases + moneyCJKPhrases)

    /// A control whose label contains one of these (whole words for Latin, substring for CJK)
    /// needs the user's OK first.
    private static let generalWordPhrases = [
        "delete", "remove", "erase", "trash", "discard", "don't save", "send", "post", "publish",
        "submit", "quit", "sign out", "log out", "uninstall", "reset", "merge", "deploy",
        "approve", "confirm",
    ]
    private static let generalCJKPhrases = [
        "移到废纸篓", "废纸篓", "退出登录", "不保存", "删除", "移除", "抹掉", "清空", "丢弃",
        "发送", "发布", "提交", "退出", "注销", "卸载", "重置", "合并", "部署", "批准", "确认",
    ]

    /// Shortcuts that destroy or quit, written as modifiers in cmd, ctrl, opt, shift order.
    private static let riskyKeys: Set<String> = [
        "cmd+q", "cmd+shift+q", "cmd+opt+shift+q", "cmd+delete", "cmd+shift+delete", "cmd+opt+delete",
        "cmd+opt+shift+delete",
    ]

    /// Apps where Return sends something to another person.
    public static let messagingApps: Set<String> = [
        "com.tinyspeck.slackmacgap", "com.apple.mail", "com.apple.MobileSMS", "com.microsoft.Outlook",
        "com.microsoft.teams", "com.microsoft.teams2", "net.whatsapp.WhatsApp", "ru.keepcoder.Telegram",
        "com.hnc.Discord", "us.zoom.xos", "com.readdle.smartemail-Mac", "com.tencent.xinWeChat",
        "com.alibaba.DingTalkMac", "com.electron.lark",
    ]

    /// Maps default excluded English app names to their bundle identifiers, so localized macOS
    /// app names (e.g. "终端" for Terminal, "密码" for Passwords) remain excluded unless the user
    /// removes that entry from Settings.
    private static let knownExcludedBundleIDs: [String: [String]] = [
        "1password": ["com.1password.1password", "com.agilebits.onepassword7"],
        "bitwarden": ["com.bitwarden.desktop"],
        "lastpass": ["com.lastpass.LastPass"],
        "dashlane": ["com.dashlane.Dashlane"],
        "keychain access": ["com.apple.keychainaccess"],
        "passwords": ["com.apple.Passwords"],
        "terminal": ["com.apple.Terminal"],
        "iterm2": ["com.googlecode.iterm2"],
        "warp": ["dev.warp.Warp-Stable"],
    ]

    /// Matches an app against the user's excluded list by localized name, bundle id, or known
    /// bundle id corresponding to an excluded default name.
    public static func isExcluded(appName: String, bundleID: String, excludedEntries: [String]) -> Bool {
        let lowerName = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let entries = Set(excludedEntries.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty })
        if !lowerName.isEmpty, entries.contains(lowerName) { return true }
        if !lowerBundle.isEmpty, entries.contains(lowerBundle) { return true }
        if !lowerBundle.isEmpty {
            for entry in entries {
                if let bundles = knownExcludedBundleIDs[entry],
                   bundles.contains(where: { $0.lowercased() == lowerBundle }) {
                    return true
                }
            }
        }
        return false
    }

    /// Returns the risk when this tool call needs the user's OK, or nil when it can just run
    /// (harmless, or the user chose "always allow" for it in this app).
    /// `label` is the real visible text of the element or menu item being acted on, when known.
    public static func evaluate(
        tool: String,
        input: [String: Any],
        label: String?,
        appName: String,
        bundleID: String,
        grants: [String]
    ) -> SafetyRisk? {
        let messaging = messagingApps.contains(bundleID)

        switch tool {
        case "click", "click_at":
            guard let label, let phrase = riskyPhrase(in: label) else { return nil }
            return make("Click “\(short(label))” in \(appName)?", kind: phrase, bundleID: bundleID, grants: grants)

        case "menu":
            let path = (input["path"] as? [String]) ?? []
            // The item's real title as the app reports it, plus the model's own wording.
            let titles = [label, path.last].compactMap { $0 }
            let phrases = titles.compactMap { riskyPhrase(in: $0) }
            // Prefer a money phrase if either title mentions money so "always allow" is never offered.
            guard let phrase = phrases.first(where: { moneyPhrases.contains($0) }) ?? phrases.first else { return nil }
            return make("Choose \(path.joined(separator: " → ")) in \(appName)?", kind: phrase,
                        bundleID: bundleID, grants: grants)

        case "key":
            let combo = canonicalCombo((input["combo"] as? String) ?? "")
            if riskyKeys.contains(combo) {
                return make("Press \(combo) in \(appName)?", kind: "key " + combo, bundleID: bundleID, grants: grants)
            }
            if messaging, combo == "return" || combo == "cmd+return" {
                return make("Press Return in \(appName)? This may send a message.", kind: "send",
                            bundleID: bundleID, grants: grants)
            }
            return nil

        case "type_text":
            let text = (input["text"] as? String) ?? ""
            guard messaging, text.contains("\n") else { return nil }
            return make("Type and send “\(short(text))” in \(appName)?", kind: "send",
                        bundleID: bundleID, grants: grants)

        default:
            return nil
        }
    }

    public static func riskyPhrase(in text: String) -> String? {
        let padded = words(text)
        if let money = moneyWordPhrases.first(where: { padded.contains(" " + $0 + " ") }) {
            return money
        }
        if let moneyCJK = moneyCJKPhrases.first(where: { text.contains($0) }) {
            return moneyCJK
        }
        if let general = generalWordPhrases.first(where: { padded.contains(" " + $0 + " ") }) {
            return general
        }
        if let generalCJK = generalCJKPhrases.first(where: { text.contains($0) }) {
            return generalCJK
        }
        return nil
    }

    /// "Command+Shift+Q" and "shift+cmd+q" both become "cmd+shift+q".
    public static func canonicalCombo(_ combo: String) -> String {
        var modifiers: Set<String> = []
        var key = ""
        for raw in combo.lowercased().split(separator: "+") {
            switch raw.trimmingCharacters(in: .whitespaces) {
            case "cmd", "command", "⌘": modifiers.insert("cmd")
            case "ctrl", "control", "⌃": modifiers.insert("ctrl")
            case "opt", "option", "alt", "⌥": modifiers.insert("opt")
            case "shift", "⇧": modifiers.insert("shift")
            case "enter": key = "return"
            case "backspace": key = "delete"
            case let other: key = other
            }
        }
        let ordered = ["cmd", "ctrl", "opt", "shift"].filter { modifiers.contains($0) }
        return (ordered + [key]).joined(separator: "+")
    }

    private static func make(_ question: String, kind: String, bundleID: String, grants: [String]) -> SafetyRisk? {
        let key = bundleID + "|" + kind
        if !bundleID.isEmpty, grants.contains(key) { return nil }
        let canRemember = !bundleID.isEmpty && !moneyPhrases.contains(kind)
        return SafetyRisk(question: question, grantKey: key, canRemember: canRemember)
    }

    /// Lowercased words separated by single spaces, with a space at each end, so that
    /// `contains(" send ")` is a whole-word test.
    private static func words(_ text: String) -> String {
        let lowered = text.lowercased().replacingOccurrences(of: "’", with: "'")
        let cleaned = lowered.map { character -> Character in
            (character.isLetter || character.isNumber || character == "'") ? character : " "
        }
        return " " + String(cleaned).split(separator: " ").joined(separator: " ") + " "
    }

    private static func short(_ text: String) -> String {
        let oneLine = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return oneLine.count > 40 ? String(oneLine.prefix(40)) + "…" : oneLine
    }
}

/// Maps a spoken answer to a prompt button index, or nil when it is a free-form answer.
public enum SpokenChoice {
    private static let noWords: Set<String> = [
        "no", "nope", "not", "don", "skip", "cancel", "stop", "deny", "never",
    ]
    private static let noCJK = [
        "不要", "不行", "不同意", "不允许", "不确认", "拒绝", "取消", "跳过", "算了", "停止", "别", "不",
    ]
    private static let alwaysWords: Set<String> = ["always"]
    private static let alwaysCJKExact: Set<String> = [
        "总是", "总是允许", "始终", "始终允许", "一直", "一直允许",
    ]
    private static let yesWords: Set<String> = [
        "yes", "yeah", "yep", "sure", "ok", "okay", "allow", "confirm", "proceed", "do", "go",
    ]
    /// Matched only as the entire trimmed utterance so common words like "但是", "还是",
    /// "是吗", or "我是说等一下" can never accidentally approve a risky action.
    private static let yesCJKExact: Set<String> = [
        "好的", "是的", "可以", "允许", "允许一次", "同意", "确认", "继续", "好", "是", "行",
    ]

    public static func match(
        text: String,
        isPermission: Bool,
        buttonCount: Int,
        options: [String]
    ) -> Int? {
        let lowered = text.lowercased()
        let trimmed = lowered.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard !trimmed.isEmpty else { return nil }
        let words = Set(lowered.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))

        if isPermission {
            guard buttonCount > 0 else { return nil }
            // "No" wins over "yes": "don't do it" or "不同意" must never allow.
            if !words.isDisjoint(with: noWords) || noCJK.contains(where: { trimmed.contains($0) }) {
                return buttonCount - 1
            }
            if !words.isDisjoint(with: alwaysWords) || alwaysCJKExact.contains(trimmed) {
                return buttonCount == 3 ? 1 : 0
            }
            if !words.isDisjoint(with: yesWords) || yesCJKExact.contains(trimmed) {
                return 0
            }
            return nil
        }

        if let exact = options.firstIndex(where: { $0.lowercased() == trimmed }) { return exact }
        if words.count <= 3 {
            let ordinals: [Set<String>] = [
                ["1", "one", "first"],
                ["2", "two", "second"],
                ["3", "three", "third"],
                ["4", "four", "fourth"],
                ["5", "five", "fifth"],
            ]
            for (index, names) in ordinals.enumerated() where index < options.count {
                if !words.isDisjoint(with: names) { return index }
            }
            let cjkOrdinals: [Set<String>] = [
                ["一", "第一", "第一个", "选一", "选第一", "选第一个"],
                ["二", "第二", "第二个", "选二", "选第二", "选第二个"],
                ["三", "第三", "第三个", "选三", "选第三", "选第三个"],
                ["四", "第四", "第四个", "选四", "选第四", "选第四个"],
                ["五", "第五", "第五个", "选五", "选第五", "选第五个"],
            ]
            for (index, names) in cjkOrdinals.enumerated() where index < options.count {
                if names.contains(trimmed) { return index }
            }
        }
        return nil
    }
}
