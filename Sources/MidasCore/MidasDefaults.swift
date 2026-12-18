import Foundation

/// Values the app and the wire share. The app's `Config` re-exports them.
public enum MidasDefaults {
    public static let baseURL = "https://api.anthropic.com"
    public static let model = "claude-haiku-5-5"
}

public struct MidasError: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Accepts whatever the user pasted: trailing slashes, `/v1`, or the full `/v1/messages` path.
/// OpenAI's preset is `https://api.openai.com/v1`; stripping `/v1` leaves the root, and the OpenAI
/// wire adds `/v1/chat/completions`. Gemini's `/v1beta` is not one of these suffixes, so it stays.
public enum EndpointURL {
    public static func normalize(_ url: String, fallback: String = MidasDefaults.baseURL) -> String {
        var base = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        for suffix in ["/v1/messages", "/v1"] where base.hasSuffix(suffix) {
            base.removeLast(suffix.count)
        }
        return base.isEmpty ? fallback : base
    }
}
