import Foundation

/// Safety rules enforced in code, independent of what the model decides.
enum Safety {
    /// A risky action waiting for the user's OK.
    struct Risk: Sendable {
        /// Shown to the user, e.g. "Click “Delete” in Finder?".
        let question: String
        /// Identifies this kind of action in this app, for "always allow".
        let grantKey: String
        /// False for anything involving money, which is asked every time.
        let canRemember: Bool
    }

    /// A control whose label contains one of these (as whole words) needs the user's OK first.
    private static let riskyPhrases = [
        "delete", "remove", "erase", "trash", "discard", "don't save", "send", "post", "publish",
        "submit", "buy", "purchase", "pay", "place order", "checkout", "transfer", "quit",
        "sign out", "log out", "uninstall", "reset", "merge", "deploy", "approve", "confirm",
    ]

    /// Never offered "always allow".
    private static let moneyPhrases: Set<String> = ["buy", "purchase", "pay", "place order", "checkout", "transfer"]

    /// Shortcuts that destroy or quit, written as modifiers in cmd, ctrl, opt, shift order.
    private static let riskyKeys: Set<String> = [
        "cmd+q", "cmd+shift+q", "cmd+opt+shift+q", "cmd+delete", "cmd+shift+delete", "cmd+opt+delete",
        "cmd+opt+shift+delete",
    ]

    /// Apps where Return sends something to another person.
    private static let messagingApps: Set<String> = [
        "com.tinyspeck.slackmacgap", "com.apple.mail", "com.apple.MobileSMS", "com.microsoft.Outlook",
        "com.microsoft.teams", "com.microsoft.teams2", "net.whatsapp.WhatsApp", "ru.keepcoder.Telegram",
        "com.hnc.Discord", "us.zoom.xos", "com.readdle.smartemail-Mac",
    ]

    /// Apps the user (or the default list) has put off limits.
    static func isExcluded(_ target: Target) -> Bool {
        Config.excludedApps.contains(target.appName.lowercased())
    }

    /// Returns the risk when this tool call needs the user's OK, or nil when it can just run
    /// (harmless, or the user chose "always allow" for it in this app).
    /// `label` is the real visible text of the element or menu item being acted on, when known.
    static func risk(tool: String, input: [String: Any], label: String?, target: Target) -> Risk? {
        let app = target.appName
        let messaging = messagingApps.contains(target.bundleID)

        switch tool {
        case "click", "click_at":
            guard let label, let phrase = riskyPhrase(in: label) else { return nil }
            return make("Click “\(short(label))” in \(app)?", kind: phrase, target)

        case "menu":
            let path = (input["path"] as? [String]) ?? []
            // The item's real title as the app reports it, plus the model's own wording.
            let titles = [label, path.last].compactMap { $0 }
            guard let phrase = titles.compactMap({ riskyPhrase(in: $0) }).first else { return nil }
            return make("Choose \(path.joined(separator: " → ")) in \(app)?", kind: phrase, target)

        case "key":
            let combo = canonical((input["combo"] as? String) ?? "")
            if riskyKeys.contains(combo) {
                return make("Press \(combo) in \(app)?", kind: "key " + combo, target)
            }
            if messaging, combo == "return" || combo == "cmd+return" {
                return make("Press Return in \(app)? This may send a message.", kind: "send", target)
            }
            return nil

        case "type_text":
            let text = (input["text"] as? String) ?? ""
            guard messaging, text.contains("\n") else { return nil }
            return make("Type and send “\(short(text))” in \(app)?", kind: "send", target)

        default:
            return nil
        }
    }

    /// Records "always allow" for this kind of action in this app.
    static func remember(_ risk: Risk) {
        guard risk.canRemember else { return }
        var grants = Config.grants
        if !grants.contains(risk.grantKey) {
            grants.append(risk.grantKey)
            Config.grants = grants
        }
    }

    private static func make(_ question: String, kind: String, _ target: Target) -> Risk? {
        let key = target.bundleID + "|" + kind
        if !target.bundleID.isEmpty, Config.grants.contains(key) { return nil }
        let canRemember = !target.bundleID.isEmpty && !moneyPhrases.contains(kind)
        return Risk(question: question, grantKey: key, canRemember: canRemember)
    }

    static func riskyPhrase(in text: String) -> String? {
        let padded = words(text)
        return riskyPhrases.first { padded.contains(" " + $0 + " ") }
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

    /// "Command+Shift+Q" and "shift+cmd+q" both become "cmd+shift+q".
    private static func canonical(_ combo: String) -> String {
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

    private static func short(_ text: String) -> String {
        let oneLine = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return oneLine.count > 40 ? String(oneLine.prefix(40)) + "…" : oneLine
    }
}
