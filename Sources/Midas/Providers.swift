import Foundation

/// One model a provider listed, as the picker shows it.
struct ListedModel: Equatable, Sendable {
    let id: String
    /// What the vendor calls it. Equals `id` when the list has no separate name.
    let name: String
}

/// A page of a model list. `hasMore` and `lastID` are Anthropic's cursor.
struct ListedModelPage: Equatable, Sendable {
    var models: [ListedModel]
    var hasMore: Bool
    var lastID: String?
    var truncated: Bool
}

/// Whether a preset is the model's own maker or an aggregator.
enum ProviderKind: String, Equatable, Sendable {
    /// The model's own maker.
    case vendor
    /// One key, many makers' models.
    case relay
    case custom
}

/// A provider the user can pick without typing an address.
///
/// The shape is the part of a provider preset this app actually uses: an id and a name, whether
/// it is a maker or a relay, the Anthropic Messages root, where its model list lives, where a key
/// comes from, and a one-line note. Midas speaks that Messages API and nothing else, so a vendor
/// that only speaks OpenAI's API is left out. Custom still accepts any Messages-compatible
/// address, including a proxy that translates.
///
/// `suggestedModel` is only a hint until the list arrives. The id to save and send is the one the
/// list returns. OpenRouter's Messages list does not contain `openrouter/auto`; that hint resolves
/// to `anthropic/openrouter/auto[1m]`.
struct ProviderPreset: Equatable {
    let id: String
    let name: String
    let kind: ProviderKind
    /// Messages API root. Midas appends `/v1/messages`. Nil for Custom, where the user types it.
    let baseURL: String?
    /// Model list, when it is not `baseURL + /v1/models`.
    /// Kimi's Messages root serves `/v1/messages` and 404s on `/v1/models`; the list lives on the
    /// OpenAI-compatible path of the same host. Zhipu's list is that path too.
    let modelsURL: String?
    /// Filled in when this preset is chosen, before the user picks from the fetched list.
    let suggestedModel: String?
    /// Where the vendor hands out keys. Nil for Custom.
    let keyPage: String?
    /// A GET that tells a real key from a missing one, when the model list answers either way.
    /// OpenRouter's list is public, so a 200 from it proves nothing about the key.
    let keyCheckURL: String?
    let detail: String
}

enum Providers {
    static let customID = "custom"
    static let anthropicID = "anthropic"

    static let presets: [ProviderPreset] = [
        ProviderPreset(
            id: anthropicID,
            name: "Anthropic",
            kind: .vendor,
            baseURL: Config.defaultBaseURL,
            modelsURL: nil,
            suggestedModel: Config.defaultModel,
            keyPage: "https://platform.claude.com/keys/api-keys",
            keyCheckURL: nil,
            detail: "Claude models at api.anthropic.com."),
        ProviderPreset(
            id: "openrouter",
            name: "OpenRouter",
            kind: .relay,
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
            baseURL: nil,
            modelsURL: nil,
            suggestedModel: nil,
            keyPage: nil,
            keyCheckURL: nil,
            detail: "Any address that speaks the Anthropic Messages API, such as a LiteLLM proxy."),
    ]

    static func preset(id: String) -> ProviderPreset? {
        presets.first { $0.id == id }
    }

    static func preset(matchingBase baseURL: String) -> ProviderPreset? {
        let base = Config.normalize(baseURL)
        return presets.first { preset in
            guard let url = preset.baseURL else { return false }
            return Config.normalize(url) == base
        }
    }

    /// Which preset the form should show. An id saved as Custom stays Custom. An install from
    /// before presets existed has no id, so the address decides: a known root selects that
    /// provider, and the Anthropic default stays Anthropic.
    static func resolve(savedID: String, baseURL: String) -> ProviderPreset {
        if savedID == customID { return preset(id: customID)! }
        let base = Config.normalize(baseURL)
        if let saved = preset(id: savedID), let url = saved.baseURL, Config.normalize(url) == base {
            return saved
        }
        if let match = preset(matchingBase: base) { return match }
        if savedID.isEmpty && base == Config.normalize(Config.defaultBaseURL) {
            return preset(id: anthropicID)!
        }
        return preset(id: customID)!
    }

    /// List endpoint for an address, when a preset knows the Messages root does not serve one.
    static func modelsURL(forBase baseURL: String) -> String? {
        preset(matchingBase: baseURL)?.modelsURL
    }

    /// Key probe for an address, when a 200 from the model list would not mean the key is real.
    static func keyCheckURL(forBase baseURL: String) -> String? {
        preset(matchingBase: baseURL)?.keyCheckURL
    }

    /// The id to send for `typed`, once `models` is the list the endpoint actually returned.
    ///
    /// An exact id wins. Otherwise the hint and the listed id are the same model when, apart from
    /// a leading `anthropic/` and a trailing context marker such as `[1m]`, they are equal.
    /// OpenRouter's Messages list spells `openrouter/auto` as `anthropic/openrouter/auto[1m]`, and
    /// that longer id is the one a Messages request accepts. Several matches prefer a
    /// context-tagged id, then the shortest.
    static func listedID(matching typed: String, in models: [ListedModel]) -> String? {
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

    /// `anthropic/openrouter/auto[1m]` and `openrouter/auto` share this.
    static func coreModelID(_ id: String) -> String {
        var text = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix("]"), let open = text.lastIndex(of: "[") {
            let marker = text[text.index(after: open)..<text.index(before: text.endIndex)]
            if !marker.isEmpty, marker.allSatisfy({ $0.isLetter || $0.isNumber }) {
                text = String(text[..<open])
            }
        }
        let prefix = "anthropic/"
        if text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        return text
    }

    /// Every word must appear in the name or the id, so "claude haiku" finds `claude-haiku-5-5`.
    static func filter(_ models: [ListedModel], query: String) -> [ListedModel] {
        let words = query.lowercased().split { $0.isWhitespace }.map(String.init)
        guard !words.isEmpty else { return models }
        return models.filter { model in
            let haystack = (model.name + " " + model.id).lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }
    }
}

enum ModelListParser {
    /// Reads the shapes these lists actually return: Anthropic's `{data, has_more, last_id}`
    /// (with `display_name`) and the OpenAI-compatible `{data: [{id, name}]}` some vendors use
    /// for the same key. A bare array is accepted too.
    static func parse(_ data: Data) -> ListedModelPage {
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

    /// A 200 body that is an error envelope rather than a list. Zhipu answers that way, with
    /// `success: false`, when the key is missing. Nil for a real list, including an empty one.
    static func failureMessage(in json: [String: Any]) -> String? {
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

    static func looksLikeAuthFailure(_ message: String) -> Bool {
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
