import Foundation

/// The permission displayed on the consent card stays fixed for the entire session.
public enum AutopilotMode: String, Sendable {
    case watch, act

    public init(proposed: String?) {
        self = proposed == "act" ? .act : .watch
    }

    /// Applied both to the tool schema and to incoming calls, before any permission prompts.
    public func allows(_ tool: String) -> Bool {
        switch tool {
        case "look", "read", "screenshot": return true
        case "click", "click_at", "set_value", "key", "type_text", "menu", "scroll",
             "move_window", "ask_user": return self == .act
        default: return false
        }
    }
}

/// One budget per approved session, shared across tool turns and transport retries.
public struct WatchBudget: Sendable {
    public let deadline: Date
    public private(set) var remaining: Int

    public init(started: Date, duration: TimeInterval, requests: Int) {
        deadline = started.addingTimeInterval(duration)
        remaining = requests
    }

    public mutating func reserveRequest(at now: Date) -> Bool {
        guard now < deadline, remaining > 0 else { return false }
        remaining -= 1
        return true
    }
}

public enum WatchVerdict: Equatable, Sendable {
    case wait
    case done(String)
    case blocked(String)

    public init(_ reply: String) {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        switch text.uppercased() {
        case "WAIT", "WAIT.": self = .wait
        case "DONE", "DONE.": self = .done("")
        default:
            let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            let detail = parts.count == 2 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            switch parts.first?.uppercased() {
            case "DONE": self = .done(detail)
            case "BLOCKED" where !detail.isEmpty: self = .blocked(detail)
            default: self = .blocked("The model didn't return a clear result.")
            }
        }
    }
}

/// Keep results in Recent. User-initiated stops don't need a second notification.
public struct WatchSummary: Sendable {
    public let title: String
    public let detail: String
    public let needsAttention: Bool

    public init(app: String, result: String) {
        let done = result == "Done" || result.hasPrefix("Done: ")
        needsAttention = done || result.hasPrefix("Stopped:")
        let marker = done ? "✦" : (needsAttention ? "!" : "–")
        let compact = result.hasPrefix("Done: ") ? String(result.dropFirst(6)) : result
        let line = compact.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let preview = line.count > 72 ? String(line.prefix(71)) + "…" : line
        title = "\(marker) \(app) · \(preview)"
        detail = String(result.prefix(500))
    }
}

/// Only advance the baseline to a view that the model actually evaluated. The window
/// may already be showing something else when the network request returns.
public struct WatchProgress: Sendable {
    private let interval: TimeInterval
    private var baseline: Int?
    private var idleChecks = 0
    private var failures = 0
    public private(set) var delay: TimeInterval

    public init(interval: TimeInterval) {
        self.interval = interval
        self.delay = 0
    }

    public func needsCheck(_ signature: Int?) -> Bool {
        guard let signature else { return false }
        return signature != baseline
    }

    public mutating func waiting(after signature: Int?, acted: Bool) {
        let initial = baseline == nil
        baseline = signature
        failures = 0
        idleChecks = acted || initial ? 0 : min(idleChecks + 1, 5)
        delay = min(60, interval * pow(2, Double(idleChecks)))
    }

    /// A failed read can be retried on an unchanged window. Never replay a check that
    /// may already have changed the user's window.
    public mutating func shouldRetry(acted: Bool) -> Bool {
        failures += 1
        delay = 20
        return !acted && failures < 3
    }
}
