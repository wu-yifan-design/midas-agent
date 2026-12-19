import Foundation

/// A pasted key: trim whitespace, strip surrounding quotes, and drop a leading `Bearer` scheme.
/// The key itself is not rewritten. A value that is only the scheme comes back empty.
/// One key per provider, so a paste is not split into several keys.
public enum APIKey {
    public static func normalize(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        text = stripQuotes(text)
        while let rest = strippingBearerPrefix(text) {
            text = stripQuotes(rest.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return text
    }

    private static let quoteCharacters = CharacterSet(charactersIn: "\"'`")

    private static func stripQuotes(_ text: String) -> String {
        text.trimmingCharacters(in: quoteCharacters)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `Bearer`, any capitalization, only when it is its own word in front of the key.
    /// The scheme alone (`Bearer` or `Bearer `) comes back empty so it is not sent as a key.
    private static func strippingBearerPrefix(_ text: String) -> String? {
        guard text.count >= 6, text.prefix(6).lowercased() == "bearer" else { return nil }
        let rest = text.dropFirst(6)
        if rest.isEmpty { return "" }
        guard let first = rest.first, first.isWhitespace else { return nil }
        return String(rest)
    }
}

/// The environment variable that supplied a key, after pasted-key cleanup.
public struct EnvironmentKey: Equatable, Sendable {
    public let name: String
    public let value: String
    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// Which Keychain account holds a provider's key, and which value to send.
/// The Keychain itself stays in the app. This is the decision the app applies.
public enum ProviderKeyStore {
    /// The single account used before each provider kept its own key.
    public static let legacyAccount = "anthropic-api-key"

    public static func account(forProvider id: String) -> String {
        let id = id.isEmpty ? Providers.anthropicID : id
        return "api-key." + id
    }

    /// Variables that may override this provider, first match wins. A blank value is skipped.
    /// OpenAI and Gemini do not read `ANTHROPIC_API_KEY`. Anthropic-compatible presets do not
    /// read `OPENAI_API_KEY` or the Google variables.
    public static func environmentNames(for api: ProviderAPI) -> [String] {
        switch api {
        case .openai:
            return ["OPENAI_API_KEY"]
        case .gemini:
            return ["GEMINI_API_KEY", "GOOGLE_API_KEY"]
        case .anthropic:
            return ["ANTHROPIC_API_KEY"]
        }
    }

    /// The first non-empty variable for `api`. Nil when every candidate is missing or blank,
    /// so the caller falls back to that provider's stored key.
    public static func environmentKey(for api: ProviderAPI, environment: [String: String]) -> EnvironmentKey? {
        for name in environmentNames(for: api) {
            guard let raw = environment[name] else { continue }
            let clean = APIKey.normalize(raw)
            if !clean.isEmpty { return EnvironmentKey(name: name, value: clean) }
        }
        return nil
    }

    /// What to show when Fetch or Test has nothing to send.
    public static func pastePrompt(for api: ProviderAPI) -> String {
        "Paste an API key first, or set \(environmentNames(for: api).joined(separator: " or "))."
    }

    /// What to show when a command or connection check has no key.
    public static func noKeyMessage(for api: ProviderAPI) -> String {
        "No API key yet. Set one up in Settings, or set \(environmentNames(for: api).joined(separator: " or "))."
    }

    /// The line under Settings. Names this provider's variable until one of `activeOverrides`
    /// is already in the environment, so a first launch does not read as Anthropic-only.
    public static func settingsFootnote(for api: ProviderAPI, activeOverrides: [String]) -> String {
        if activeOverrides.isEmpty {
            let names = environmentNames(for: api).joined(separator: " or ")
            return "\(names) overrides the Keychain key for this provider."
        }
        return "Overridden by " + activeOverrides.joined(separator: ", ") + "."
    }

    /// The key to send. A non-empty variable for this provider wins. Otherwise the provider's own
    /// item, or the legacy item when this provider is the one it was saved for. A legacy hit is
    /// copied into the provider's account through `write`.
    public static func load(
        api: ProviderAPI,
        environment: [String: String],
        providerID: String,
        legacyOwner: String,
        read: (String) -> String?,
        write: (String, String) -> Void
    ) -> String? {
        if let found = environmentKey(for: api, environment: environment) { return found.value }
        return loadStored(providerID: providerID, legacyOwner: legacyOwner, read: read, write: write)
    }

    public static func loadStored(
        providerID: String,
        legacyOwner: String,
        read: (String) -> String?,
        write: (String, String) -> Void
    ) -> String? {
        let id = providerID.isEmpty ? Providers.anthropicID : providerID
        let ownAccount = account(forProvider: id)
        if let own = cleaned(read(ownAccount)) { return own }
        let owner = legacyOwner.isEmpty ? Providers.anthropicID : legacyOwner
        guard id == owner else { return nil }
        guard let legacy = cleaned(read(legacyAccount)) else { return nil }
        write(ownAccount, legacy)
        return legacy
    }

    private static func cleaned(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let clean = APIKey.normalize(raw)
        return clean.isEmpty ? nil : clean
    }
}
