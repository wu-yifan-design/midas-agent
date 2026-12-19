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

/// Retry heuristics for transient model API errors.
public enum RetryPolicy {
    public static func isRetryableStatus(_ status: Int) -> Bool {
        status == 429 || status >= 500
    }

    public static func isRetryableError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed:
            return true
        default:
            return false
        }
    }

    /// Computes retry delay in seconds from an HTTP `Retry-After` header (seconds or HTTP-date),
    /// clamped to `[0.2, maxSeconds]`.
    public static func delay(
        retryAfterHeader: String?,
        now: Date = Date(),
        defaultSeconds: Double = 1.0,
        maxSeconds: Double = 10.0
    ) -> Double {
        guard let raw = retryAfterHeader?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return min(maxSeconds, max(0.2, defaultSeconds))
        }
        if let seconds = Double(raw), seconds.isFinite {
            return min(maxSeconds, max(0.2, seconds))
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: raw) {
            let delta = date.timeIntervalSince(now)
            return min(maxSeconds, max(0.2, delta))
        }
        return min(maxSeconds, max(0.2, defaultSeconds))
    }
}
