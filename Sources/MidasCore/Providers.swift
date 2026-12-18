import Foundation

/// One model a provider listed, as the picker shows it.
public struct ListedModel: Equatable, Sendable {
    public let id: String
    /// What the vendor calls it. Equals `id` when the list has no separate name.
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// A page of a model list. `hasMore` and `lastID` are Anthropic's cursor.
public struct ListedModelPage: Equatable, Sendable {
    public var models: [ListedModel]
    public var hasMore: Bool
    public var lastID: String?
    public var truncated: Bool

    public init(models: [ListedModel], hasMore: Bool, lastID: String?, truncated: Bool) {
        self.models = models
        self.hasMore = hasMore
        self.lastID = lastID
        self.truncated = truncated
    }
}

/// Whether a preset is the model's own maker or an aggregator.
public enum ProviderKind: String, Equatable, Sendable {
    /// The model's own maker.
    case vendor
    /// One key, many makers' models.
    case relay
    case custom
}

/// Which request shape a preset speaks. An address that matches no preset stays on Anthropic
/// Messages. Custom does not guess OpenAI or Gemini from an unknown host.
public enum ProviderAPI: String, Equatable, Sendable {
    case anthropic
    case openai
    case gemini
}

/// A provider the user can pick without typing an address.
///
/// The shape is the part of a provider preset this app actually uses: an id and a name, whether
/// it is a maker or a relay, which API it speaks, where that API lives, where its model list
/// lives, where a key comes from, and a one-line note. Anthropic, OpenAI, and Google Gemini are
/// spoken directly. The other presets, including Custom, speak the Anthropic Messages API.
///
/// `suggestedModel` is only a hint until the list arrives. The id to save and send is the one the
/// list returns. OpenRouter's Messages list does not contain `openrouter/auto`; that hint resolves
/// to `anthropic/openrouter/auto[1m]`.
public struct ProviderPreset: Equatable {
    public let id: String
    public let name: String
    public let kind: ProviderKind
    public let api: ProviderAPI
    /// API root. Nil for Custom, where the user types it. Anthropic and the compatible presets
    /// are Messages roots (`/v1/messages` is appended). OpenAI's root includes `/v1` because that
    /// is the vendor's base; saving it strips `/v1`, and the wire adds `/v1/chat/completions`.
    /// Gemini's root is `v1beta` and is not stripped.
    public let baseURL: String?
    /// Model list, when it is not `baseURL + /v1/models`.
    /// Kimi's Messages root serves `/v1/messages` and 404s on `/v1/models`; the list lives on the
    /// OpenAI-compatible path of the same host. Zhipu's list is that path too. Gemini's list is
    /// `v1beta/models`.
    public let modelsURL: String?
    /// Filled in when this preset is chosen, before the user picks from the fetched list.
    public let suggestedModel: String?
    /// Where the vendor hands out keys. Nil for Custom.
    public let keyPage: String?
    /// A GET that tells a real key from a missing one, when the model list answers either way.
    /// OpenRouter's list is public, so a 200 from it proves nothing about the key.
    public let keyCheckURL: String?
    public let detail: String

    public init(id: String, name: String, kind: ProviderKind, api: ProviderAPI, baseURL: String?,
                modelsURL: String?, suggestedModel: String?, keyPage: String?, keyCheckURL: String?,
                detail: String) {
        self.id = id
        self.name = name
        self.kind = kind
        self.api = api
        self.baseURL = baseURL
        self.modelsURL = modelsURL
        self.suggestedModel = suggestedModel
        self.keyPage = keyPage
        self.keyCheckURL = keyCheckURL
        self.detail = detail
    }
}

public enum Providers {
    public static let customID = "custom"
    public static let anthropicID = "anthropic"
    public static let openaiID = "openai"
    public static let geminiID = "gemini"

    public static let presets: [ProviderPreset] = [
        ProviderPreset(
            id: anthropicID,
            name: "Anthropic",
            kind: .vendor,
            api: .anthropic,
            baseURL: MidasDefaults.baseURL,
            modelsURL: nil,
            suggestedModel: MidasDefaults.model,
            keyPage: "https://platform.claude.com/keys/api-keys",
            keyCheckURL: nil,
            detail: "Claude models at api.anthropic.com."),
        ProviderPreset(
            id: openaiID,
            name: "OpenAI",
            kind: .vendor,
            api: .openai,
            baseURL: "https://api.openai.com/v1",
            modelsURL: nil,
            suggestedModel: "gpt-6.2-astra",
            keyPage: "https://platform.openai.com/api-keys",
            keyCheckURL: nil,
            detail: "OpenAI's own API. Tools and screenshots are translated."),
        ProviderPreset(
            id: geminiID,
            name: "Google Gemini",
            kind: .vendor,
            api: .gemini,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            modelsURL: "https://generativelanguage.googleapis.com/v1beta/models",
            suggestedModel: "gemini-3.8-flash",
            keyPage: "https://aistudio.google.com/apikey",
            keyCheckURL: nil,
            detail: "Google's own Gemini API. Tools and screenshots are translated."),
        ProviderPreset(
            id: "openrouter",
            name: "OpenRouter",
            kind: .relay,
            api: .anthropic,
            baseURL: "https://openrouter.ai/api",
            modelsURL: nil,
            suggestedModel: "openrouter/auto",
            keyPage: "https://openrouter.ai/keys",
            keyCheckURL: "https://openrouter.ai/api/v1/key",
            detail: "Many models, one key, through an Anthropic-compatible endpoint."),
        ProviderPreset(
            id: "deepseek",
            name: "DeepSeek",
            kind: .vendor,
            api: .anthropic,
            baseURL: "https://api.deepseek.com/anthropic",
            modelsURL: nil,
            suggestedModel: "deepseek-flash",
            keyPage: "https://platform.deepseek.com/api_keys",
            keyCheckURL: nil,
            detail: "DeepSeek's Anthropic-compatible API."),
        ProviderPreset(
            id: "kimi",
            name: "Kimi",
            kind: .vendor,
            api: .anthropic,
            baseURL: "https://api.moonshot.ai/anthropic",
            modelsURL: "https://api.moonshot.ai/v1/models",
            suggestedModel: "kimi-k3",
            keyPage: "https://platform.kimi.ai/console/api-keys",
            keyCheckURL: nil,
            detail: "Moonshot's global API. A key from the China site will not work here."),
        ProviderPreset(
            id: "kimi-cn",
            name: "Kimi (China)",
            kind: .vendor,
            api: .anthropic,
            baseURL: "https://api.moonshot.cn/anthropic",
            modelsURL: "https://api.moonshot.cn/v1/models",
            suggestedModel: "kimi-k3",
            keyPage: "https://platform.kimi.com/console/api-keys",
            keyCheckURL: nil,
            detail: "Moonshot's China API (api.moonshot.cn). Keys from this site only work here."),
        ProviderPreset(
            id: "zhipu",
            name: "Zhipu GLM",
            kind: .vendor,
            api: .anthropic,
            baseURL: "https://open.bigmodel.cn/api/anthropic",
            modelsURL: "https://open.bigmodel.cn/api/paas/v4/models",
            suggestedModel: "glm-5.4",
            keyPage: "https://open.bigmodel.cn/usercenter/apikeys",
            keyCheckURL: nil,
            detail: "Zhipu's Anthropic-compatible API."),
        ProviderPreset(
            id: "minimax",
            name: "MiniMax",
            kind: .vendor,
            api: .anthropic,
            baseURL: "https://api.minimax.io/anthropic",
            modelsURL: nil,
            suggestedModel: "MiniMax-M4",
            keyPage: "https://platform.minimax.io/console/keys",
            keyCheckURL: nil,
            detail: "MiniMax's Anthropic-compatible API."),
        ProviderPreset(
            id: customID,
            name: "Custom endpoint",
            kind: .custom,
            api: .anthropic,
            baseURL: nil,
            modelsURL: nil,
            suggestedModel: nil,
            keyPage: nil,
            keyCheckURL: nil,
            detail: "Any address that speaks the Anthropic Messages API, such as a LiteLLM proxy."),
    ]

    public static func preset(id: String) -> ProviderPreset? {
        presets.first { $0.id == id }
    }

    public static func preset(matchingBase baseURL: String) -> ProviderPreset? {
        let base = EndpointURL.normalize(baseURL)
        return presets.first { preset in
            guard let url = preset.baseURL else { return false }
            return EndpointURL.normalize(url) == base
        }
    }

    /// The wire for an address. A known preset root selects that preset's API. Anything else,
    /// including a Custom proxy, stays on Anthropic Messages.
    public static func api(forBase baseURL: String) -> ProviderAPI {
        preset(matchingBase: baseURL)?.api ?? .anthropic
    }

    /// Which preset the form should show. An id saved as Custom stays Custom. An install from
    /// before presets existed has no id, so the address decides: a known root selects that
    /// provider, and the Anthropic default stays Anthropic.
    public static func resolve(savedID: String, baseURL: String) -> ProviderPreset {
        if savedID == customID { return preset(id: customID)! }
        let base = EndpointURL.normalize(baseURL)
        if let saved = preset(id: savedID), let url = saved.baseURL, EndpointURL.normalize(url) == base {
            return saved
        }
        if let match = preset(matchingBase: base) { return match }
        if savedID.isEmpty && base == EndpointURL.normalize(MidasDefaults.baseURL) {
            return preset(id: anthropicID)!
        }
        return preset(id: customID)!
    }

    /// List endpoint for an address, when a preset knows the default path does not serve one.
    public static func modelsURL(forBase baseURL: String) -> String? {
        preset(matchingBase: baseURL)?.modelsURL
    }

    /// Key probe for an address, when a 200 from the model list would not mean the key is real.
    public static func keyCheckURL(forBase baseURL: String) -> String? {
        preset(matchingBase: baseURL)?.keyCheckURL
    }

    /// The id to send for `typed`, once `models` is the list the endpoint actually returned.
    ///
    /// An exact id wins. Otherwise the hint and the listed id are the same model when, apart from
    /// a leading `models/` or `anthropic/` and a trailing context marker such as `[1m]`, they are
    /// equal. OpenRouter's Messages list spells `openrouter/auto` as `anthropic/openrouter/auto[1m]`,
    /// and that longer id is the one a Messages request accepts. Gemini's list spells ids as
    /// `models/gemini-…`; the request sends the id without that prefix. Several matches prefer a
    /// context-tagged id, then the shortest.
    public static func listedID(matching typed: String, in models: [ListedModel]) -> String? {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return nil }
        if models.contains(where: { $0.id == typed }) { return typed }
        let want = coreModelID(typed)
        guard !want.isEmpty else { return nil }
        let matches = models.map(\.id).filter { coreModelID($0) == want }
        guard !matches.isEmpty else { return nil }
        if matches.count == 1 { return matches[0] }
        let tagged = matches.filter { $0.hasSuffix("]") }
        let pool = tagged.isEmpty ? matches : tagged
        return pool.min { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count < rhs.count }
            return lhs < rhs
        }
    }

    /// `anthropic/openrouter/auto[1m]` and `openrouter/auto` share this, and so do
    /// `models/gemini-3.8-flash` and `gemini-3.8-flash`.
    public static func coreModelID(_ id: String) -> String {
        var text = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix("]"), let open = text.lastIndex(of: "[") {
            let marker = text[text.index(after: open)..<text.index(before: text.endIndex)]
            if !marker.isEmpty, marker.allSatisfy({ $0.isLetter || $0.isNumber }) {
                text = String(text[..<open])
            }
        }
        let modelsPrefix = "models/"
        if text.lowercased().hasPrefix(modelsPrefix) {
            text = String(text.dropFirst(modelsPrefix.count))
        }
        let prefix = "anthropic/"
        if text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        return text
    }

    /// Every word must appear in the name or the id, so "claude haiku" finds `claude-haiku-5-5`.
    public static func filter(_ models: [ListedModel], query: String) -> [ListedModel] {
        let words = query.lowercased().split { $0.isWhitespace }.map(String.init)
        guard !words.isEmpty else { return models }
        return models.filter { model in
            let haystack = (model.name + " " + model.id).lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }
    }
}

public enum ModelListParser {
    /// Reads the shapes these lists actually return: Anthropic's `{data, has_more, last_id}`
    /// (with `display_name`) and the OpenAI-compatible `{data: [{id, name}]}` some vendors use
    /// for the same key. A bare array is accepted too.
    public static func parse(_ data: Data) -> ListedModelPage {
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            return ListedModelPage(models: [], hasMore: false, lastID: nil, truncated: false)
        }
        let rows: [[String: Any]]
        let hasMore: Bool
        let lastID: String?
        if let object = json as? [String: Any] {
            rows = (object["data"] as? [[String: Any]])
                ?? (object["models"] as? [[String: Any]])
                ?? []
            hasMore = (object["has_more"] as? Bool) ?? false
            lastID = object["last_id"] as? String
        } else if let array = json as? [[String: Any]] {
            rows = array
            hasMore = false
            lastID = nil
        } else {
            return ListedModelPage(models: [], hasMore: false, lastID: nil, truncated: false)
        }
        return ListedModelPage(models: models(from: rows), hasMore: hasMore, lastID: lastID, truncated: false)
    }

    /// Gemini's `models.list`: `{models: [{name: "models/…", displayName, supportedGenerationMethods}], nextPageToken}`.
    /// Ids are stored without the `models/` prefix, because `generateContent` adds it. Rows that
    /// cannot generate content (embeddings, for example) are left out. An empty methods list is
    /// kept, so a row that omits the field is not hidden.
    public static func parseGemini(_ data: Data) -> (models: [ListedModel], nextPageToken: String?) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ([], nil)
        }
        let rows = object["models"] as? [[String: Any]] ?? []
        var models: [ListedModel] = []
        var seen = Set<String>()
        let prefix = "models/"
        for row in rows {
            let methods = row["supportedGenerationMethods"] as? [String] ?? []
            if !methods.isEmpty && !methods.contains("generateContent") { continue }
            guard var name = row["name"] as? String else { continue }
            name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.lowercased().hasPrefix(prefix) { name = String(name.dropFirst(prefix.count)) }
            guard !name.isEmpty, seen.insert(name).inserted else { continue }
            let display = ((row["displayName"] as? String) ?? (row["display_name"] as? String) ?? name)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            models.append(ListedModel(id: name, name: display.isEmpty ? name : display))
        }
        let token = (object["nextPageToken"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return (models, token)
    }

    /// A 200 body that is an error envelope rather than a list. Zhipu answers that way, with
    /// `success: false`, when the key is missing. Nil for a real list, including an empty one.
    public static func failureMessage(in json: [String: Any]) -> String? {
        let intCodeIsError = ((json["code"] as? Int).map { $0 != 0 && $0 != 200 }) ?? false
        let stringCodeIsError = ((json["code"] as? String).map { $0 != "0" && $0 != "200" }) ?? false
        let codeIsError = intCodeIsError || stringCodeIsError
        let failed = (json["success"] as? Bool) == false || json["error"] != nil || codeIsError
        guard failed else { return nil }
        if let message = (json["error"] as? [String: Any])?["message"] as? String, !message.isEmpty {
            return message
        }
        if let message = json["error"] as? String, !message.isEmpty { return message }
        if let message = json["msg"] as? String, !message.isEmpty { return message }
        if let message = json["message"] as? String, !message.isEmpty { return message }
        return "The endpoint returned an error instead of a model list."
    }

    /// 401 is a rejected key for every provider. Gemini often answers a bad key with HTTP 400
    /// and "API key not valid" instead, including on a live `generateContent` call. Other
    /// providers' 400s stay ordinary failures.
    public static func rejectedKeyMessage(status: Int, detail: String, api: ProviderAPI) -> String? {
        let rejected = status == 401 || (api == .gemini && status == 400 && looksLikeAuthFailure(detail))
        guard rejected else { return nil }
        return "Key rejected. Check the API key in Settings. (HTTP \(status): \(detail))"
    }

    public static func looksLikeAuthFailure(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("auth") || lower.contains("api key") || lower.contains("api-key")
            || lower.contains("unauthorized") || lower.contains("身份验证") || lower.contains("login fail")
    }

    private static func models(from rows: [[String: Any]]) -> [ListedModel] {
        var models: [ListedModel] = []
        var seen = Set<String>()
        for row in rows {
            let rawID = (row["id"] as? String) ?? (row["name"] as? String) ?? ""
            let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            let rawName = (row["display_name"] as? String) ?? (row["name"] as? String) ?? id
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            models.append(ListedModel(id: id, name: name.isEmpty ? id : name))
        }
        return models
    }
}
