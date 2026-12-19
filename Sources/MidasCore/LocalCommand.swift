import Foundation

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
}
