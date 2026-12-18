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

/// Which Keychain account holds a provider's key, and which value to send.
/// The Keychain itself stays in the app. This is the decision the app applies.
public enum ProviderKeyStore {
    /// The single account used before each provider kept its own key.
    public static let legacyAccount = "anthropic-api-key"

    public static func account(forProvider id: String) -> String {
        let id = id.isEmpty ? Providers.anthropicID : id
        return "api-key." + id
    }

    /// The key to send. A non-empty environment value wins for every provider. Otherwise the
    /// provider's own item, or the legacy item when this provider is the one it was saved for.
    /// A legacy hit is copied into the provider's account through `write`.
    public static func load(
        environment: String?,
        providerID: String,
        legacyOwner: String,
        read: (String) -> String?,
        write: (String, String) -> Void
    ) -> String? {
        if let environment {
            let clean = APIKey.normalize(environment)
            if !clean.isEmpty { return clean }
        }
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
