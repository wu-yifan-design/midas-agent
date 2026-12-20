import Foundation

/// A press has exactly one outcome. Ignore key repeats and late releases after Esc.
public struct CommandGesture: Sendable {
    public enum Release: Equatable { case type, stopListening }
    private enum Phase { case idle, pressed, holding }
    private var phase = Phase.idle

    public init() {}

    public mutating func press() -> Bool {
        guard phase == .idle else { return false }
        phase = .pressed
        return true
    }

    public mutating func hold() -> Bool {
        guard phase == .pressed else { return false }
        phase = .holding
        return true
    }

    public mutating func release() -> Release? {
        defer { phase = .idle }
        switch phase {
        case .idle: return nil
        case .pressed: return .type
        case .holding: return .stopListening
        }
    }
}

/// A literal alert has no action or completion clause. Complex requests go to the
/// normal agent instead of silently turning into a substring search.
public struct TextAlert: Equatable, Sendable {
    public let phrase: String

    public init?(_ command: String) {
        var text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if let last = text.last, ".!。！".contains(last) { text.removeLast() }
        let forms = [("notify me when ", " appears"), ("tell me when ", " appears"),
                     ("alert me when ", " appears"), ("等出现", "就提醒我"), ("等出现", "提醒我"),
                     ("看到", "就提醒我"), ("出现", "时提醒我"), ("当", "出现时提醒我")]
        let lower = text.lowercased()
        guard let (start, end) = forms.first(where: { lower.hasPrefix($0.0) && lower.hasSuffix($0.1) }) else {
            return nil
        }
        var value = text.dropFirst(start.count).dropLast(end.count)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，")))
        for (left, right) in [("\"", "\""), ("“", "”"), ("「", "」"), ("‘", "’"), ("'", "'")] {
            if value.hasPrefix(left), value.hasSuffix(right), value.count >= 2 {
                value = String(value.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        guard (1...80).contains(value.count),
              value.rangeOfCharacter(from: CharacterSet(charactersIn: "\"“”「」‘’，,;；\n\r")) == nil else { return nil }
        phrase = value
    }

    public func matches(_ text: String) -> Bool {
        text.range(of: phrase, options: .caseInsensitive) != nil
    }
}

/// Commands simple enough to run instantly on this Mac, without a model call.
/// Matching is deliberately strict: every word must be either filler or part of the command,
/// so "put the left column in bold" still goes to the model.
public enum LocalCommand: Equatable, Sendable {
    case left, right, top, bottom, fill, center, minimize
    case scroll(String)
    case stopAutopilot

    private static let filler: Set<String> = [
        "please", "can", "could", "you", "just", "make", "move", "put", "snap", "resize", "take", "go",
        "this", "that", "the", "a", "it", "window", "app", "to", "on", "of", "in", "into", "up",
        "screen", "display", "side", "half", "whole", "entire", "hand", "fill",
    ]

    public static func match(_ transcript: String) -> LocalCommand? {
        if let command = chinese(transcript) { return command }
        let cleaned = transcript.lowercased().map { character -> Character in
            (character.isLetter || character.isNumber) ? character : " "
        }
        let words = String(cleaned).split(separator: " ").map(String.init)
        guard !words.isEmpty, words.count <= 10 else { return nil }
        let said = Set(words)

        /// True when the utterance uses at least one of `keys` and nothing outside filler + keys.
        func only(_ keys: Set<String>) -> Bool {
            !said.isDisjoint(with: keys) && said.isSubset(of: filler.union(keys))
        }

        if said.contains("scroll"), only(["scroll", "down", "page", "more", "bit", "little"]) {
            return .scroll(said.contains("up") ? "up" : "down")
        }
        let pilotWords: Set<String> = ["autopilot", "auto", "pilot", "piloting", "watching"]
        let stopWords: Set<String> = ["stop", "cancel", "end", "quit"]
        if !said.isDisjoint(with: pilotWords.subtracting(["auto"])), !said.isDisjoint(with: stopWords),
           said.isSubset(of: filler.union(pilotWords).union(stopWords)) {
            return .stopAutopilot
        }
        if only(["minimize", "minimise"]) { return .minimize }
        if only(["center", "centre"]) { return .center }

        // Directions need a window-ish word too, so a bare "go left" is not swallowed.
        let aboutWindow = !said.isDisjoint(with: ["half", "side", "window", "screen", "snap"])
        if aboutWindow {
            if only(["left"]) { return .left }
            if only(["right"]) { return .right }
            if only(["top", "upper"]) { return .top }
            if only(["bottom", "lower"]) { return .bottom }
        }

        if only(["maximize", "maximise", "full", "fullscreen"]) { return .fill }
        if said.contains("fill"), said.contains("screen"), said.isSubset(of: filler) { return .fill }
        return nil
    }

    /// Only match a complete request. Modifiers like “不要” and follow-up clauses must survive.
    private static func chinese(_ text: String) -> LocalCommand? {
        var phrase = text.filter { !$0.isWhitespace }
        if let last = phrase.last, "。！.!".contains(last) { phrase.removeLast() }
        for prefix in ["请帮我", "请", "帮我"] where phrase.hasPrefix(prefix) {
            phrase.removeFirst(prefix.count)
            break
        }
        switch phrase {
        case "停止监控", "停止监看", "停止观察", "停止自动驾驶", "取消监控", "停止监听", "停止提醒": return .stopAutopilot
        case "向下滚动", "向下滚", "往下滚动", "往下滚", "往下滚一点", "往下滚动一点", "向下滚一点": return .scroll("down")
        case "向上滚动", "向上滚", "往上滚动", "往上滚", "往上滚一点", "往上滚动一点", "向上滚一点": return .scroll("up")
        default: break
        }
        for prefix in ["把这个窗口", "将这个窗口", "把窗口", "将窗口", "这个窗口", "窗口"] where phrase.hasPrefix(prefix) {
            phrase.removeFirst(prefix.count)
            break
        }
        switch phrase {
        case "最大化", "最大化窗口", "铺满屏幕", "填满屏幕", "放大到全屏": return .fill
        case "最小化", "最小化窗口": return .minimize
        case "居中", "居中显示", "放中间", "移到中间": return .center
        case "左半屏", "左半边", "放左边", "放到左边", "移到左边", "移到左半屏": return .left
        case "右半屏", "右半边", "放右边", "放到右边", "移到右边", "移到右半屏": return .right
        case "上半屏", "上半边", "放上面", "移到上半屏": return .top
        case "下半屏", "下半边", "放下面", "移到下半屏": return .bottom
        default: return nil
        }
    }
}
