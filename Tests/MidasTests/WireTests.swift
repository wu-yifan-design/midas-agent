import XCTest
import MidasCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class WireTests: XCTestCase {
    private let tools: [[String: Any]] = [[
        "name": "click",
        "description": "Press an element.",
        "input_schema": [
            "type": "object",
            "properties": ["id": ["type": "integer"]],
            "required": ["id"],
        ] as [String: Any],
    ]]

    private var screenshot: [String: Any] {
        [
            "type": "image",
            "source": ["type": "base64", "media_type": "image/jpeg", "data": "QQ=="],
        ]
    }

    func testAnthropicRequestStaysMessages() throws {
        let messages: [[String: Any]] = [[
            "role": "user",
            "content": [
                ["type": "text", "text": "Look"],
                screenshot,
            ],
            "geminiParts": [["text": "should not be sent"]],
        ]]
        let request = try ModelWire.anthropicPOST(
            apiKey: "Bearer \"sk-ant\"",
            baseURL: "https://api.anthropic.com/",
            model: "claude-haiku-5-5",
            system: "Be brief.",
            tools: tools,
            messages: messages
        )
        XCTAssertEqual(request.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "sk-ant")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))

        let body = try bodyObject(request)
        XCTAssertEqual(body["model"] as? String, "claude-haiku-5-5")
        XCTAssertEqual(body["max_tokens"] as? Int, 1024)
        XCTAssertEqual(body["system"] as? String, "Be brief.")
        let sentTools = body["tools"] as? [[String: Any]]
        XCTAssertNotNil(sentTools?.first?["input_schema"])
        XCTAssertNil(sentTools?.first?["function"])
        let sent = (body["messages"] as? [[String: Any]])?.first
        XCTAssertNil(sent?["geminiParts"])
        let content = sent?["content"] as? [[String: Any]]
        XCTAssertEqual(content?.first?["text"] as? String, "Look")
        let source = content?.last?["source"] as? [String: Any]
        XCTAssertEqual(source?["data"] as? String, "QQ==")

        let proxy = try ModelWire.anthropicRequest(
            url: URL(string: "https://openrouter.ai/api/v1/messages")!,
            apiKey: "sk-or"
        )
        XCTAssertEqual(proxy.value(forHTTPHeaderField: "x-api-key"), "sk-or")
        XCTAssertEqual(proxy.value(forHTTPHeaderField: "Authorization"), "Bearer sk-or")
        XCTAssertEqual(proxy.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
    }

    func testOpenAITranslatesToolsAndImages() throws {
        let assistant: [String: Any] = [
            "role": "assistant",
            "content": [[
                "type": "tool_use",
                "id": "call_shot",
                "name": "screenshot",
                "input": [String: Any](),
            ]],
        ]
        let followUp: [String: Any] = [
            "role": "user",
            "content": [
                [
                    "type": "tool_result",
                    "tool_use_id": "call_shot",
                    "content": [
                        ["type": "text", "text": "Screenshot of the window, 20x10 pixels."],
                        screenshot,
                    ],
                ],
                ["type": "text", "text": "Changed: the button."],
            ],
        ]
        let opening: [String: Any] = [
            "role": "user",
            "content": [
                ["type": "text", "text": "Close the dialog."],
                screenshot,
            ],
        ]
        let request = try ModelWire.openAIPOST(
            apiKey: "Bearer sk-live",
            baseURL: "https://api.openai.com/v1",
            model: "gpt-6.2-astra",
            system: "Be brief.",
            tools: tools,
            messages: [opening, assistant, followUp]
        )
        XCTAssertEqual(request.url?.host, "api.openai.com")
        XCTAssertEqual(request.url?.path, "/v1/chat/completions")
        XCTAssertFalse(request.url!.absoluteString.contains("openrouter"))
        XCTAssertFalse(request.url!.absoluteString.contains("sk-live"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-live")
        XCTAssertNil(request.value(forHTTPHeaderField: "x-api-key"))
        XCTAssertNil(request.value(forHTTPHeaderField: "anthropic-version"))

        let body = try bodyObject(request)
        XCTAssertEqual(body["max_completion_tokens"] as? Int, 1024)
        XCTAssertNil(body["max_tokens"])
        let function = ((body["tools"] as? [[String: Any]])?.first?["function"] as? [String: Any])
        XCTAssertEqual(function?["name"] as? String, "click")
        XCTAssertNotNil(function?["parameters"])

        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.map { $0["role"] as? String }, ["system", "user", "assistant", "tool", "user"])
        let firstUser = try XCTUnwrap(messages[1]["content"] as? [[String: Any]])
        XCTAssertEqual(firstUser[0]["text"] as? String, "Close the dialog.")
        let firstImage = (firstUser[1]["image_url"] as? [String: Any])?["url"] as? String
        XCTAssertEqual(firstImage, "data:image/jpeg;base64,QQ==")

        let call = ((messages[2]["tool_calls"] as? [[String: Any]])?.first)
        XCTAssertEqual(call?["id"] as? String, "call_shot")
        XCTAssertTrue(messages[2]["content"] is NSNull)
        XCTAssertEqual(messages[3]["tool_call_id"] as? String, "call_shot")
        let toolText = try XCTUnwrap(messages[3]["content"] as? String)
        XCTAssertTrue(toolText.contains("Screenshot of the window"))
        XCTAssertTrue(toolText.contains("following user message"))

        let imageUser = try XCTUnwrap(messages[4]["content"] as? [[String: Any]])
        XCTAssertEqual(imageUser[0]["text"] as? String, "Changed: the button.")
        let shot = (imageUser[1]["image_url"] as? [String: Any])?["url"] as? String
        XCTAssertEqual(shot, "data:image/jpeg;base64,QQ==")
    }

    func testOpenAIReplyBecomesToolUse() throws {
        let json: [String: Any] = [
            "choices": [[
                "message": [
                    "role": "assistant",
                    "content": NSNull(),
                    "tool_calls": [[
                        "id": "call_abc",
                        "type": "function",
                        "function": [
                            "name": "click",
                            "arguments": "{\"id\":7}",
                        ],
                    ]],
                ] as [String: Any],
            ]],
        ]
        let reply = try ModelWire.openAIReply(json)
        let blocks = try XCTUnwrap(reply["content"] as? [[String: Any]])
        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual(blocks[0]["type"] as? String, "tool_use")
        XCTAssertEqual(blocks[0]["id"] as? String, "call_abc")
        XCTAssertEqual(blocks[0]["name"] as? String, "click")
        XCTAssertEqual((blocks[0]["input"] as? [String: Any])?["id"] as? Int, 7)
        XCTAssertNil(reply["geminiParts"])

        let stored = ModelWire.assistantMessage(from: reply)
        XCTAssertEqual(stored["role"] as? String, "assistant")
        XCTAssertNil(stored["geminiParts"])
    }

    func testGeminiTranslatesToolsImagesAndThoughtSignature() throws {
        let signature = "SIGDATA"
        let modelParts: [[String: Any]] = [[
            "functionCall": [
                "name": "screenshot",
                "id": "fn_1",
                "args": [String: Any](),
            ],
            "thoughtSignature": signature,
        ]]
        let assistant: [String: Any] = [
            "role": "assistant",
            "content": [[
                "type": "tool_use",
                "id": "fn_1",
                "name": "screenshot",
                "input": [String: Any](),
                "providerCallID": "fn_1",
            ]],
            "geminiParts": modelParts,
        ]
        let followUp: [String: Any] = [
            "role": "user",
            "content": [
                [
                    "type": "tool_result",
                    "tool_use_id": "fn_1",
                    "content": [
                        ["type": "text", "text": "Screenshot of the window, 20x10 pixels."],
                        screenshot,
                    ],
                ],
                ["type": "text", "text": "Changed: the button."],
            ],
        ]
        let opening: [String: Any] = [
            "role": "user",
            "content": [["type": "text", "text": "Close the dialog."], screenshot],
        ]
        let request = try ModelWire.geminiPOST(
            apiKey: "Bearer AIza-test",
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            model: "models/gemini-3.8-flash",
            system: "Be brief.",
            tools: tools,
            messages: [opening, assistant, followUp]
        )
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.host, "generativelanguage.googleapis.com")
        XCTAssertEqual(url.path, "/v1beta/models/gemini-3.8-flash:generateContent")
        XCTAssertFalse(url.absoluteString.contains("/openai"))
        XCTAssertFalse(url.absoluteString.contains("AIza-test"))
        XCTAssertFalse(url.absoluteString.contains("key="))
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "AIza-test")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "x-api-key"))

        let body = try bodyObject(request)
        let generation = body["generationConfig"] as? [String: Any]
        XCTAssertEqual(generation?["maxOutputTokens"] as? Int, 1024)
        let instruction = ((body["systemInstruction"] as? [String: Any])?["parts"] as? [[String: Any]])?.first
        XCTAssertEqual(instruction?["text"] as? String, "Be brief.")
        let declarations = ((body["tools"] as? [[String: Any]])?.first?["functionDeclarations"] as? [[String: Any]])
        XCTAssertEqual(declarations?.first?["name"] as? String, "click")

        let contents = try XCTUnwrap(body["contents"] as? [[String: Any]])
        XCTAssertEqual(contents.map { $0["role"] as? String }, ["user", "model", "user"])

        let openingParts = try XCTUnwrap(contents[0]["parts"] as? [[String: Any]])
        XCTAssertEqual(openingParts[0]["text"] as? String, "Close the dialog.")
        let openingImage = openingParts[1]["inlineData"] as? [String: Any]
        XCTAssertEqual(openingImage?["mimeType"] as? String, "image/jpeg")
        XCTAssertEqual(openingImage?["data"] as? String, "QQ==")

        let replayed = try XCTUnwrap(contents[1]["parts"] as? [[String: Any]])
        XCTAssertEqual(replayed[0]["thoughtSignature"] as? String, signature)
        XCTAssertNotEqual(replayed[0]["thoughtSignature"] as? String, ModelWire.skipThoughtSignature)

        let userParts = try XCTUnwrap(contents[2]["parts"] as? [[String: Any]])
        let functionResponse = try XCTUnwrap(userParts[0]["functionResponse"] as? [String: Any])
        XCTAssertEqual(functionResponse["name"] as? String, "screenshot")
        XCTAssertEqual(functionResponse["id"] as? String, "fn_1")
        let response = try XCTUnwrap(functionResponse["response"] as? [String: Any])
        XCTAssertTrue((response["result"] as? String)?.contains("Screenshot of the window") == true)
        let ref = response["screenshot"] as? [String: String]
        XCTAssertEqual(ref?["$ref"], "screenshot")
        let blobs = try XCTUnwrap(functionResponse["parts"] as? [[String: Any]])
        let blob = blobs[0]["inlineData"] as? [String: Any]
        XCTAssertEqual(blob?["mimeType"] as? String, "image/jpeg")
        XCTAssertEqual(blob?["data"] as? String, "QQ==")
        XCTAssertEqual(blob?["displayName"] as? String, "screenshot")
        XCTAssertEqual(userParts[1]["text"] as? String, "Changed: the button.")
    }

    func testGeminiReplyBecomesToolUseAndReplaysSignature() throws {
        let json: [String: Any] = [
            "candidates": [[
                "content": [
                    "role": "model",
                    "parts": [[
                        "text": "thinking out loud",
                        "thought": true,
                        "thoughtSignature": "hidden",
                    ], [
                        "functionCall": [
                            "name": "click",
                            "id": "fn_9",
                            "args": ["id": 4],
                        ],
                        "thoughtSignature": "VISIBLE-SIG",
                    ]],
                ] as [String: Any],
                "finishReason": "STOP",
            ]],
        ]
        let reply = try ModelWire.geminiReply(json)
        let blocks = try XCTUnwrap(reply["content"] as? [[String: Any]])
        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual(blocks[0]["type"] as? String, "tool_use")
        XCTAssertEqual(blocks[0]["id"] as? String, "fn_9")
        XCTAssertEqual(blocks[0]["name"] as? String, "click")
        XCTAssertEqual(blocks[0]["providerCallID"] as? String, "fn_9")
        XCTAssertEqual((blocks[0]["input"] as? [String: Any])?["id"] as? Int, 4)
        XCTAssertFalse(blocks.contains { ($0["text"] as? String) == "thinking out loud" })

        let stored = ModelWire.assistantMessage(from: reply)
        let user: [String: Any] = [
            "role": "user",
            "content": [["type": "tool_result", "tool_use_id": "fn_9", "content": "pressed"]],
        ]
        let body = ModelWire.geminiBody(model: "gemini-3.8-flash", system: "Be brief.", tools: tools,
                                         messages: [stored, user])
        let contents = try XCTUnwrap(body["contents"] as? [[String: Any]])
        let modelParts = try XCTUnwrap(contents[0]["parts"] as? [[String: Any]])
        XCTAssertEqual(modelParts[1]["thoughtSignature"] as? String, "VISIBLE-SIG")
        let functionResponse = (contents[1]["parts"] as? [[String: Any]])?.first?["functionResponse"] as? [String: Any]
        XCTAssertEqual(functionResponse?["name"] as? String, "click")
        XCTAssertEqual(functionResponse?["id"] as? String, "fn_9")
        XCTAssertEqual((functionResponse?["response"] as? [String: Any])?["result"] as? String, "pressed")
    }

    func testSynthesizedGeminiCallKeepsASignature() throws {
        let assistant: [String: Any] = [
            "role": "assistant",
            "content": [[
                "type": "tool_use",
                "id": "local",
                "name": "click",
                "input": ["id": 1],
            ]],
        ]
        let body = ModelWire.geminiBody(model: "gemini-3.8-flash", system: "Be brief.", tools: tools,
                                         messages: [assistant])
        let parts = ((body["contents"] as? [[String: Any]])?.first?["parts"] as? [[String: Any]])
        XCTAssertEqual(parts?.first?["thoughtSignature"] as? String, ModelWire.skipThoughtSignature)
        let call = parts?.first?["functionCall"] as? [String: Any]
        XCTAssertEqual(call?["name"] as? String, "click")
        XCTAssertNil(call?["id"])
    }

    func testModelListRequestsUseTheProviderAuth() throws {
        let openai = try ModelWire.modelListRequest(
            api: .openai,
            url: URL(string: "https://api.openai.com/v1/models")!,
            apiKey: "sk-list"
        )
        XCTAssertEqual(openai.httpMethod, "GET")
        XCTAssertEqual(openai.value(forHTTPHeaderField: "Authorization"), "Bearer sk-list")
        XCTAssertNil(openai.value(forHTTPHeaderField: "x-api-key"))
        XCTAssertNil(openai.value(forHTTPHeaderField: "anthropic-version"))

        let gemini = try ModelWire.modelListRequest(
            api: .gemini,
            url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models")!,
            apiKey: "AIza-list"
        )
        XCTAssertEqual(gemini.value(forHTTPHeaderField: "x-goog-api-key"), "AIza-list")
        XCTAssertNil(gemini.value(forHTTPHeaderField: "Authorization"))
        XCTAssertFalse(gemini.url!.absoluteString.contains("key="))
    }

    private func bodyObject(_ request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
