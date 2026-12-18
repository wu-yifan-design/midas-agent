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
        let resolved = ProviderKeyStore.load(
            environment: "Bearer \"env-key\"",
            providerID: "openai",
            legacyOwner: "openai",
            read: { store[$0] },
            write: { store[$0] = $1 }
        )
        XCTAssertEqual(resolved, "env-key")

        let blank = ProviderKeyStore.load(
            environment: "Bearer ",
            providerID: "openai",
            legacyOwner: "openai",
            read: { store[$0] },
            write: { store[$0] = $1 }
        )
        XCTAssertEqual(blank, "stored-key")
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
