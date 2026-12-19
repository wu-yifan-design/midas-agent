import XCTest
import MidasCore

final class ProviderTests: XCTestCase {
    func testPresetsIncludeAnthropicOpenAIAndGemini() {
        let ids = Providers.presets.map(\.id)
        XCTAssertEqual(Array(ids.prefix(3)), ["anthropic", "openai", "gemini"])

        let anthropic = try! preset("anthropic")
        XCTAssertEqual(anthropic.name, "Anthropic")
        XCTAssertEqual(anthropic.api, .anthropic)
        XCTAssertEqual(anthropic.kind, .vendor)
        XCTAssertEqual(anthropic.baseURL, "https://api.anthropic.com")
        XCTAssertEqual(anthropic.suggestedModel, "claude-haiku-5-5")

        let openai = try! preset("openai")
        XCTAssertEqual(openai.name, "OpenAI")
        XCTAssertEqual(openai.api, .openai)
        XCTAssertEqual(openai.kind, .vendor)
        XCTAssertEqual(openai.baseURL, "https://api.openai.com/v1")
        XCTAssertEqual(openai.keyPage, "https://platform.openai.com/api-keys")
        XCTAssertNil(openai.modelsURL)

        let gemini = try! preset("gemini")
        XCTAssertEqual(gemini.name, "Google Gemini")
        XCTAssertEqual(gemini.api, .gemini)
        XCTAssertEqual(gemini.kind, .vendor)
        XCTAssertEqual(gemini.baseURL, "https://generativelanguage.googleapis.com/v1beta")
        XCTAssertEqual(gemini.modelsURL, "https://generativelanguage.googleapis.com/v1beta/models")
        XCTAssertEqual(gemini.keyPage, "https://aistudio.google.com/apikey")
        XCTAssertFalse(gemini.baseURL!.contains("/openai"))
    }

    func testAnthropicCompatiblePresetsRemain() {
        let expected = ["openrouter", "deepseek", "kimi", "kimi-cn", "zhipu", "minimax", "custom"]
        for id in expected {
            let preset = try! preset(id)
            XCTAssertEqual(preset.api, .anthropic, id)
        }
        XCTAssertEqual(try! preset("openrouter").keyCheckURL, "https://openrouter.ai/api/v1/key")
        XCTAssertEqual(try! preset("custom").kind, .custom)
        XCTAssertNil(try! preset("custom").baseURL)
    }

    func testDirectAPIsAreChosenFromTheAddress() {
        XCTAssertEqual(Providers.api(forBase: "https://api.anthropic.com"), .anthropic)
        XCTAssertEqual(Providers.api(forBase: "https://api.openai.com/v1"), .openai)
        XCTAssertEqual(Providers.api(forBase: "https://api.openai.com"), .openai)
        XCTAssertEqual(Providers.api(forBase: "https://generativelanguage.googleapis.com/v1beta"), .gemini)
        XCTAssertEqual(Providers.api(forBase: "https://generativelanguage.googleapis.com/v1beta/"), .gemini)
        XCTAssertEqual(Providers.api(forBase: "https://openrouter.ai/api"), .anthropic)
        XCTAssertEqual(Providers.api(forBase: "https://example.test/proxy"), .anthropic)
        XCTAssertEqual(
            Providers.api(forBase: "https://generativelanguage.googleapis.com/v1beta/openai"),
            .anthropic
        )
        XCTAssertEqual(EndpointURL.normalize("https://api.openai.com/v1"), "https://api.openai.com")
        XCTAssertEqual(EndpointURL.normalize("https://api.openai.com/v1/messages"), "https://api.openai.com")
        XCTAssertEqual(
            EndpointURL.normalize("https://generativelanguage.googleapis.com/v1beta/"),
            "https://generativelanguage.googleapis.com/v1beta"
        )
    }

    func testPastedKeyCleanup() {
        XCTAssertEqual(APIKey.normalize("  sk-abc  "), "sk-abc")
        XCTAssertEqual(APIKey.normalize("\"sk-abc\""), "sk-abc")
        XCTAssertEqual(APIKey.normalize("'sk-abc'"), "sk-abc")
        XCTAssertEqual(APIKey.normalize("Bearer sk-abc"), "sk-abc")
        XCTAssertEqual(APIKey.normalize("bearer   sk-abc"), "sk-abc")
        XCTAssertEqual(APIKey.normalize("Bearer \"sk-abc\""), "sk-abc")
        XCTAssertEqual(APIKey.normalize("\"Bearer sk-abc\""), "sk-abc")
        XCTAssertEqual(APIKey.normalize("\"'Bearer sk-abc'\""), "sk-abc")
        XCTAssertEqual(APIKey.normalize("Bearer Bearer sk-abc"), "sk-abc")
        XCTAssertEqual(APIKey.normalize("Bearer"), "")
        XCTAssertEqual(APIKey.normalize("Bearer "), "")
        XCTAssertEqual(APIKey.normalize("Bearersk-abc"), "Bearersk-abc")
        XCTAssertEqual(APIKey.normalize("`sk-abc`"), "sk-abc")
    }

    func testPerProviderKeyLookup() {
        var store = [
            "api-key.openai": "\"sk-openai\"",
            "api-key.gemini": "Bearer AIza-gemini",
            ProviderKeyStore.legacyAccount: "legacy-key",
        ]
        func read(_ account: String) -> String? { store[account] }
        func write(_ account: String, _ key: String) { store[account] = key }

        XCTAssertEqual(ProviderKeyStore.account(forProvider: "openai"), "api-key.openai")
        XCTAssertEqual(ProviderKeyStore.account(forProvider: "gemini"), "api-key.gemini")
        XCTAssertEqual(
            ProviderKeyStore.loadStored(providerID: "openai", legacyOwner: "anthropic", read: read, write: write),
            "sk-openai"
        )
        XCTAssertEqual(
            ProviderKeyStore.loadStored(providerID: "gemini", legacyOwner: "anthropic", read: read, write: write),
            "AIza-gemini"
        )
        XCTAssertNil(
            ProviderKeyStore.loadStored(providerID: "deepseek", legacyOwner: "anthropic", read: read, write: write)
        )
        XCTAssertNil(store["api-key.deepseek"])
    }

    func testLegacyKeyOnlyForItsOwner() {
        var store = [ProviderKeyStore.legacyAccount: "Bearer \"legacy-key\""]
        func read(_ account: String) -> String? { store[account] }
        func write(_ account: String, _ key: String) { store[account] = key }

        XCTAssertNil(
            ProviderKeyStore.loadStored(providerID: "openai", legacyOwner: "anthropic", read: read, write: write)
        )
        XCTAssertNil(store["api-key.openai"])
        XCTAssertEqual(
            ProviderKeyStore.loadStored(providerID: "anthropic", legacyOwner: "anthropic", read: read, write: write),
            "legacy-key"
        )
        XCTAssertEqual(store["api-key.anthropic"], "legacy-key")

        store["api-key.anthropic"] = "own-key"
        XCTAssertEqual(
            ProviderKeyStore.loadStored(providerID: "anthropic", legacyOwner: "anthropic", read: read, write: write),
            "own-key"
        )
    }

    func testEnvironmentKeyWins() {
        var store = ["api-key.openai": "stored-key"]
        func read(_ account: String) -> String? { store[account] }
        func write(_ account: String, _ key: String) { store[account] = key }

        let resolved = ProviderKeyStore.load(
            api: .openai,
            environment: ["OPENAI_API_KEY": "Bearer \"env-key\"", "ANTHROPIC_API_KEY": "anthropic-env"],
            providerID: "openai",
            legacyOwner: "openai",
            read: read,
            write: write
        )
        XCTAssertEqual(resolved, "env-key")

        let blank = ProviderKeyStore.load(
            api: .openai,
            environment: ["OPENAI_API_KEY": "Bearer ", "ANTHROPIC_API_KEY": "anthropic-env"],
            providerID: "openai",
            legacyOwner: "openai",
            read: read,
            write: write
        )
        XCTAssertEqual(blank, "stored-key")
    }

    func testEnvironmentKeyFollowsTheProvider() {
        var store = [
            "api-key.openai": "stored-openai",
            "api-key.gemini": "stored-gemini",
            "api-key.anthropic": "stored-anthropic",
            "api-key.openrouter": "stored-openrouter",
            "api-key.custom": "stored-custom",
        ]
        func load(_ api: ProviderAPI, _ id: String, _ environment: [String: String]) -> String? {
            ProviderKeyStore.load(
                api: api,
                environment: environment,
                providerID: id,
                legacyOwner: "anthropic",
                read: { store[$0] },
                write: { store[$0] = $1 }
            )
        }

        let all = [
            "ANTHROPIC_API_KEY": "anthropic-env",
            "OPENAI_API_KEY": "openai-env",
            "GEMINI_API_KEY": "gemini-env",
            "GOOGLE_API_KEY": "google-env",
        ]
        XCTAssertEqual(load(.openai, "openai", all), "openai-env")
        XCTAssertEqual(load(.gemini, "gemini", all), "gemini-env")
        XCTAssertEqual(load(.anthropic, "anthropic", all), "anthropic-env")
        XCTAssertEqual(load(.anthropic, "openrouter", all), "anthropic-env")
        XCTAssertEqual(load(.anthropic, "custom", all), "anthropic-env")

        let onlyAnthropic = ["ANTHROPIC_API_KEY": "anthropic-env"]
        XCTAssertEqual(load(.openai, "openai", onlyAnthropic), "stored-openai")
        XCTAssertEqual(load(.gemini, "gemini", onlyAnthropic), "stored-gemini")

        let foreign = [
            "OPENAI_API_KEY": "openai-env",
            "GEMINI_API_KEY": "gemini-env",
            "GOOGLE_API_KEY": "google-env",
        ]
        XCTAssertEqual(load(.anthropic, "anthropic", foreign), "stored-anthropic")
        XCTAssertEqual(load(.anthropic, "openrouter", foreign), "stored-openrouter")
        XCTAssertEqual(load(.anthropic, "custom", foreign), "stored-custom")

        XCTAssertEqual(
            load(.gemini, "gemini", [
                "GEMINI_API_KEY": "Bearer ",
                "GOOGLE_API_KEY": "\"google-env\"",
                "ANTHROPIC_API_KEY": "anthropic-env",
            ]),
            "google-env"
        )
        XCTAssertEqual(
            load(.gemini, "gemini", ["GEMINI_API_KEY": "  ", "GOOGLE_API_KEY": "Bearer"]),
            "stored-gemini"
        )
        XCTAssertEqual(load(.openai, "openai", ["OPENAI_API_KEY": ""]), "stored-openai")

        for preset in Providers.presets {
            let names = ProviderKeyStore.environmentNames(for: preset.api)
            switch preset.api {
            case .openai:
                XCTAssertEqual(names, ["OPENAI_API_KEY"])
            case .gemini:
                XCTAssertEqual(names, ["GEMINI_API_KEY", "GOOGLE_API_KEY"])
            case .anthropic:
                XCTAssertEqual(names, ["ANTHROPIC_API_KEY"])
            }
            let prompt = ProviderKeyStore.pastePrompt(for: preset.api)
            let missing = ProviderKeyStore.noKeyMessage(for: preset.api)
            if preset.api != .anthropic {
                XCTAssertFalse(prompt.contains("ANTHROPIC"))
                XCTAssertFalse(missing.contains("ANTHROPIC"))
            }
            XCTAssertTrue(prompt.contains(names[0]))
            XCTAssertTrue(missing.contains(names[0]))
        }
        XCTAssertEqual(Providers.api(forBase: "https://api.openai.com"), .openai)
        XCTAssertEqual(Providers.api(forBase: "https://generativelanguage.googleapis.com/v1beta"), .gemini)
        XCTAssertEqual(Providers.api(forBase: "https://openrouter.ai/api"), .anthropic)
    }

    func testSettingsFootnoteNamesTheProviderVariable() {
        XCTAssertEqual(
            ProviderKeyStore.settingsFootnote(for: .openai, activeOverrides: []),
            "OPENAI_API_KEY overrides the Keychain key for this provider."
        )
        XCTAssertEqual(
            ProviderKeyStore.settingsFootnote(for: .gemini, activeOverrides: []),
            "GEMINI_API_KEY or GOOGLE_API_KEY overrides the Keychain key for this provider."
        )
        XCTAssertEqual(
            ProviderKeyStore.settingsFootnote(for: .anthropic, activeOverrides: []),
            "ANTHROPIC_API_KEY overrides the Keychain key for this provider."
        )
        XCTAssertEqual(
            ProviderKeyStore.settingsFootnote(for: .anthropic, activeOverrides: ["ANTHROPIC_API_KEY", "MIDAS_MODEL"]),
            "Overridden by ANTHROPIC_API_KEY, MIDAS_MODEL."
        )
        XCTAssertFalse(ProviderKeyStore.settingsFootnote(for: .openai, activeOverrides: []).contains("ANTHROPIC"))
        XCTAssertFalse(ProviderKeyStore.settingsFootnote(for: .gemini, activeOverrides: []).contains("ANTHROPIC"))
    }

    func testGeminiAuthShaped400IsARejectedKey() {
        XCTAssertEqual(
            ModelListParser.rejectedKeyMessage(status: 400, detail: "API key not valid", api: .gemini),
            "Key rejected. Check the API key in Settings. (HTTP 400: API key not valid)"
        )
        XCTAssertNil(ModelListParser.rejectedKeyMessage(status: 400, detail: "API key not valid", api: .openai))
        XCTAssertNil(ModelListParser.rejectedKeyMessage(status: 400, detail: "API key not valid", api: .anthropic))
        XCTAssertNil(ModelListParser.rejectedKeyMessage(status: 400, detail: "invalid argument", api: .gemini))
        XCTAssertNil(ModelListParser.rejectedKeyMessage(status: 200, detail: "API key not valid", api: .gemini))
        XCTAssertEqual(
            ModelListParser.rejectedKeyMessage(status: 401, detail: "unauthorized", api: .openai),
            "Key rejected. Check the API key in Settings. (HTTP 401: unauthorized)"
        )
    }

    func testOpenRouterModelIDRewrite() {
        let models = [
            ListedModel(id: "anthropic/openrouter/auto[1m]", name: "Auto"),
            ListedModel(id: "anthropic/openrouter/auto-code[1m]", name: "Auto code"),
        ]
        XCTAssertEqual(
            Providers.listedID(matching: "openrouter/auto", in: models),
            "anthropic/openrouter/auto[1m]"
        )
        XCTAssertEqual(
            Providers.listedID(matching: "anthropic/openrouter/auto[1m]", in: models),
            "anthropic/openrouter/auto[1m]"
        )
        XCTAssertEqual(Providers.coreModelID("anthropic/openrouter/auto[1m]"), "openrouter/auto")
    }

    func testGeminiModelIDPrefix() {
        let models = [ListedModel(id: "gemini-3.8-flash", name: "Gemini 3.8 Flash")]
        XCTAssertEqual(Providers.listedID(matching: "models/gemini-3.8-flash", in: models), "gemini-3.8-flash")
        XCTAssertEqual(Providers.listedID(matching: "gemini-3.8-flash", in: models), "gemini-3.8-flash")
        XCTAssertNil(Providers.listedID(matching: "gemini-missing", in: models))
        XCTAssertEqual(ModelWire.geminiModelID("models/gemini-3.8-flash"), "gemini-3.8-flash")
    }

    func testModelListParsers() throws {
        let openai = #"{"data":[{"id":"gpt-6.2-astra","name":"Astra"}]}"#.data(using: .utf8)!
        let openaiPage = ModelListParser.parse(openai)
        XCTAssertEqual(openaiPage.models.map(\.id), ["gpt-6.2-astra"])

        let gemini = """
        {"models":[
          {"name":"models/gemini-3.8-flash","displayName":"Gemini 3.8 Flash","supportedGenerationMethods":["generateContent"]},
          {"name":"models/text-embedding-004","displayName":"Embedding","supportedGenerationMethods":["embedContent"]}
        ],"nextPageToken":"next"}
        """.data(using: .utf8)!
        let page = ModelListParser.parseGemini(gemini)
        XCTAssertEqual(page.models.map(\.id), ["gemini-3.8-flash"])
        XCTAssertEqual(page.models.map(\.name), ["Gemini 3.8 Flash"])
        XCTAssertEqual(page.nextPageToken, "next")
    }

    private func preset(_ id: String) throws -> ProviderPreset {
        try XCTUnwrap(Providers.preset(id: id))
    }
}
