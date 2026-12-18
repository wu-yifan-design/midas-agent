import Carbon
import Foundation
import Security

struct HotKeyPreset {
    let title: String
    let keyCode: Int
    let modifiers: Int
}

enum Config {
    static let version = "0.1"

    // MARK: Hotkeys

    /// Choices for the hold-to-talk key, picked in Settings.
    static let hotKeyPresets: [HotKeyPreset] = [
        HotKeyPreset(title: "⌃⌥Space", keyCode: kVK_Space, modifiers: controlKey | optionKey),
        HotKeyPreset(title: "⌥Space", keyCode: kVK_Space, modifiers: optionKey),
        HotKeyPreset(title: "⌃Space", keyCode: kVK_Space, modifiers: controlKey),
        HotKeyPreset(title: "⌘⇧Space", keyCode: kVK_Space, modifiers: cmdKey | shiftKey),
        HotKeyPreset(title: "F5", keyCode: kVK_F5, modifiers: 0),
    ]

    static var hotKeyIndex: Int {
        get { min(max(UserDefaults.standard.integer(forKey: "hotKey"), 0), hotKeyPresets.count - 1) }
        set { UserDefaults.standard.set(newValue, forKey: "hotKey") }
    }

    static var talkHotKey: HotKeyPreset { hotKeyPresets[hotKeyIndex] }

    /// Tap to type a command for the window under the cursor (no mic needed).
    static let typeKeyCode = kVK_ANSI_T
    static let typeModifiers = controlKey | optionKey

    // MARK: Limits

    /// Max model round-trips per command.
    static let maxSteps = 12
    /// Max UI elements sent to the model per snapshot.
    static let maxNodes = 400
    /// Each window keeps its own conversation for this many seconds after its last command,
    /// so "no, the other one" works even after you have been to another window and back.
    static let followUpWindow: TimeInterval = 300
    /// How many windows' conversations are remembered at once.
    static let maxConversations = 6
    /// A conversation longer than this many messages starts over, to keep requests small.
    static let maxConversationMessages = 30

    // MARK: Behaviour

    /// Ask before risky actions (delete, send, pay, quit…). On by default.
    static var confirmRisky: Bool {
        get { (UserDefaults.standard.object(forKey: "confirmRisky") as? Bool) ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "confirmRisky") }
    }

    /// Speech language as a locale id such as "en-US" or "zh-CN". Empty means the system language.
    static var speechLocale: String {
        get { UserDefaults.standard.string(forKey: "speechLocale") ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespaces), forKey: "speechLocale") }
    }

    static let defaultExcludedApps = "1Password, Bitwarden, LastPass, Dashlane, Keychain Access, Passwords, Terminal, iTerm2, Warp"

    /// App names Midas refuses to touch, as one comma-separated string.
    static var excludedAppsText: String {
        get { UserDefaults.standard.string(forKey: "excludedApps") ?? defaultExcludedApps }
        set { UserDefaults.standard.set(newValue, forKey: "excludedApps") }
    }

    static var excludedApps: [String] {
        excludedAppsText.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
    }

    /// "Always allow" choices, as "<bundle id>|<kind of action>".
    static var grants: [String] {
        get { UserDefaults.standard.stringArray(forKey: "grants") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "grants") }
    }

    // MARK: Auto-pilot

    /// An auto-pilot stops itself after this long.
    static let autopilotMaxSeconds: TimeInterval = 30 * 60
    /// ...or after this many model calls, whichever comes first.
    static let autopilotMaxModelCalls = 40
    /// An auto-pilot's conversation restarts with a fresh outline past this many messages.
    static let autopilotMaxHistory = 20
    /// How many windows can be on auto-pilot at once.
    static let maxAutopilots = 3

    /// Forces the classic speech recognizer even where the new engine is available:
    /// `defaults write com.midas.prototype classicSpeech -bool YES`
    static var classicSpeech: Bool { UserDefaults.standard.bool(forKey: "classicSpeech") }

    static var setupDone: Bool {
        get { UserDefaults.standard.bool(forKey: "setupDone") }
        set { UserDefaults.standard.set(newValue, forKey: "setupDone") }
    }

    // MARK: Connection

    /// The model used when nothing else chooses one. Override with `MIDAS_MODEL` or in Settings.
    static let defaultModel = "claude-haiku-5-5"

    /// Override with `MIDAS_MODEL=...` or in Settings.
    static var model: String {
        if let override = ProcessInfo.processInfo.environment["MIDAS_MODEL"], !override.isEmpty {
            return override
        }
        if let saved = UserDefaults.standard.string(forKey: "model"), !saved.isEmpty {
            return saved
        }
        return defaultModel
    }

    static let defaultBaseURL = "https://api.anthropic.com"

    /// Where requests go: Anthropic's API by default, or any endpoint that speaks the Anthropic
    /// Messages format at `<base>/v1/messages`, such as a LiteLLM proxy. Override with
    /// `MIDAS_BASE_URL=...` or in Settings.
    static var baseURL: String {
        normalize(ProcessInfo.processInfo.environment["MIDAS_BASE_URL"]
            ?? UserDefaults.standard.string(forKey: "baseURL")
            ?? defaultBaseURL)
    }

    /// The address saved in Settings, before `MIDAS_BASE_URL` replaces it.
    static var savedBaseURL: String {
        normalize(UserDefaults.standard.string(forKey: "baseURL") ?? defaultBaseURL)
    }

    /// Preset chosen in Settings (`Providers`). Empty on installs from before presets existed;
    /// the address is what identifies the provider then.
    static var providerID: String {
        get { UserDefaults.standard.string(forKey: "provider") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "provider") }
    }

    static var baseURLOverridden: Bool {
        !(ProcessInfo.processInfo.environment["MIDAS_BASE_URL"] ?? "").isEmpty
    }

    static var modelOverridden: Bool {
        !(ProcessInfo.processInfo.environment["MIDAS_MODEL"] ?? "").isEmpty
    }

    static var keyOverridden: Bool {
        !(ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"] ?? "").isEmpty
    }

    /// Accepts whatever the user pasted: trailing slashes, `/v1`, or the full `/v1/messages` path.
    static func normalize(_ url: String) -> String {
        var base = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        for suffix in ["/v1/messages", "/v1"] where base.hasSuffix(suffix) {
            base.removeLast(suffix.count)
        }
        return base.isEmpty ? defaultBaseURL : base
    }

    static func save(baseURL: String, providerID: String) {
        UserDefaults.standard.set(normalize(baseURL), forKey: "baseURL")
        self.providerID = providerID
    }

    static func save(model: String) {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !model.isEmpty { UserDefaults.standard.set(model, forKey: "model") }
    }

    /// The provider a key saved before per-provider accounts belongs to. An install from before
    /// presets existed has no id, so the saved address decides, the same way the form does.
    static func legacyKeyOwner() -> String {
        if !providerID.isEmpty { return providerID }
        return Providers.resolve(savedID: "", baseURL: savedBaseURL).id
    }

    /// A pasted key: trim whitespace, strip surrounding quotes, and drop a leading `Bearer` scheme.
    /// The key itself is not rewritten. A value that is only the scheme comes back empty.
    /// One key per provider, so a paste is not split into several keys.
    static func normalizeAPIKey(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        text = stripKeyQuotes(text)
        while let rest = strippingBearerPrefix(text) {
            text = stripKeyQuotes(rest.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return text
    }

    private static let keyQuoteCharacters = CharacterSet(charactersIn: "\"'`")

    private static func stripKeyQuotes(_ text: String) -> String {
        text.trimmingCharacters(in: keyQuoteCharacters)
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

    /// Key lookup order: `ANTHROPIC_API_KEY`, then the Keychain item for the saved provider.
    /// The environment variable still wins for every provider when it is set.
    static var apiKey: String? {
        if let key = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"] {
            let clean = normalizeAPIKey(key)
            if !clean.isEmpty { return clean }
        }
        let id = providerID.isEmpty ? legacyKeyOwner() : providerID
        return Keychain.load(providerID: id)
    }
}

struct MidasError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum Keychain {
    private static let service = "com.midas.prototype"
    /// The single account used before each provider kept its own key. Still read, and only for
    /// the provider that key was saved with (`Config.legacyKeyOwner`). It is not deleted, so an
    /// older build can still find it.
    static let legacyAccount = "anthropic-api-key"

    private static func account(forProvider id: String) -> String {
        let id = id.isEmpty ? Providers.anthropicID : id
        return "api-key." + id
    }

    private static func query(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func read(account: String) -> String? {
        var query = query(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func write(account: String, _ key: String) {
        let query = query(account: account)
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(key.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }

    /// The key saved for `providerID`, or the legacy key when this provider is the one it was
    /// saved for. A legacy key is copied into that provider's own item the first time it is read.
    /// Another provider does not see it: switching providers never reuses a key the user did not
    /// paste for that provider.
    static func load(providerID: String) -> String? {
        let id = providerID.isEmpty ? Providers.anthropicID : providerID
        if let own = cleaned(read(account: account(forProvider: id))) { return own }
        guard id == Config.legacyKeyOwner() else { return nil }
        guard let legacy = cleaned(read(account: legacyAccount)) else { return nil }
        write(account: account(forProvider: id), legacy)
        return legacy
    }

    static func load() -> String? {
        let id = Config.providerID.isEmpty ? Config.legacyKeyOwner() : Config.providerID
        return load(providerID: id)
    }

    static func save(_ key: String, providerID: String) {
        let clean = Config.normalizeAPIKey(key)
        guard !clean.isEmpty else { return }
        write(account: account(forProvider: providerID), clean)
    }

    static func save(_ key: String) {
        let id = Config.providerID.isEmpty ? Config.legacyKeyOwner() : Config.providerID
        save(key, providerID: id)
    }

    private static func cleaned(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let clean = Config.normalizeAPIKey(raw)
        return clean.isEmpty ? nil : clean
    }
}
