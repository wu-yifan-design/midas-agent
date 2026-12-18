import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Translates Midas's Anthropic-shaped conversation to the provider that actually receives it,
/// and translates the reply back into the blocks the tool loop already understands.
///
/// The loop keeps `text`, `image`, `tool_use`, and `tool_result` blocks. OpenAI and Gemini never
/// see that shape. Anthropic and every compatible preset still receive it, minus bookkeeping
/// such as `geminiParts` that only the Gemini wire needs in order to send a thought signature
/// back unchanged.
public enum ModelWire {
    /// Google accepts this on a function call that was not produced by the model. A signature
    /// the model did send is replayed instead, and is never replaced with this.
    public static let skipThoughtSignature = "skip_thought_signature_validator"

    // MARK: Anthropic

    public static func anthropicBody(model: String, system: String, tools: [[String: Any]],
                                     messages: [[String: Any]]) -> [String: Any] {
        [
            "model": model,
            "max_tokens": 1024,
            "system": system,
            "tools": tools,
            "messages": messages.map { message in
                [
                    "role": message["role"] as? String ?? "user",
                    "content": message["content"] ?? [],
                ]
            },
        ]
    }

    /// Headers for Anthropic and for a compatible proxy. Proxies such as LiteLLM take the key as
    /// a Bearer token, so those hosts get both headers. api.anthropic.com gets `x-api-key` only.
    public static func anthropicRequest(url: URL, apiKey: String) throws -> URLRequest {
        guard let host = url.host, !host.isEmpty else {
            throw MidasError("Invalid base URL: \(url.absoluteString)")
        }
        let key = APIKey.normalize(apiKey)
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if host != "api.anthropic.com" {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    public static func anthropicPOST(apiKey: String, baseURL: String, model: String, system: String,
                                     tools: [[String: Any]], messages: [[String: Any]]) throws -> URLRequest {
        let base = EndpointURL.normalize(baseURL)
        guard let url = URL(string: base + "/v1/messages"), url.host != nil else {
            throw MidasError("Invalid base URL: \(base)")
        }
        var request = try anthropicRequest(url: url, apiKey: apiKey)
        request.httpMethod = "POST"
        request.httpBody = try encode(anthropicBody(model: model, system: system, tools: tools, messages: messages))
        return request
    }

    // MARK: OpenAI

    /// Chat Completions at `{root}/v1/chat/completions`. The saved root has had `/v1` stripped.
    /// Tool results may only carry text, so a screenshot rides in the following user message.
    public static func openAIBody(model: String, system: String, tools: [[String: Any]],
                                  messages: [[String: Any]]) -> [String: Any] {
        var wire: [[String: Any]] = [["role": "system", "content": system]]
        for message in messages {
            let blocks = message["content"] as? [[String: Any]] ?? []
            if (message["role"] as? String) == "assistant" {
                wire.append(openAIAssistant(blocks))
            } else {
                wire.append(contentsOf: openAIUser(blocks))
            }
        }
        return [
            "model": model,
            "max_completion_tokens": 1024,
            "messages": wire,
            "tools": openAITools(tools),
        ]
    }

    public static func openAIPOST(apiKey: String, baseURL: String, model: String, system: String,
                                  tools: [[String: Any]], messages: [[String: Any]]) throws -> URLRequest {
        let root = EndpointURL.normalize(baseURL)
        guard let url = URL(string: root + "/v1/chat/completions"), url.host != nil else {
            throw MidasError("Invalid base URL: \(root)")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.httpMethod = "POST"
        request.setValue("Bearer \(APIKey.normalize(apiKey))", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try encode(openAIBody(model: model, system: system, tools: tools, messages: messages))
        return request
    }

    public static func openAIReply(_ json: [String: Any]) throws -> [String: Any] {
        if let message = errorMessage(json) { throw MidasError("Model API: \(message)") }
        guard let choice = (json["choices"] as? [[String: Any]])?.first,
              let message = choice["message"] as? [String: Any] else {
            throw MidasError("Model API: OpenAI returned no reply.")
        }
        var blocks: [[String: Any]] = []
        if let text = message["content"] as? String, !text.isEmpty {
            blocks.append(["type": "text", "text": text])
        } else if let parts = message["content"] as? [[String: Any]] {
            for part in parts where (part["type"] as? String) == "text" {
                if let text = part["text"] as? String, !text.isEmpty {
                    blocks.append(["type": "text", "text": text])
                }
            }
        }
        if blocks.isEmpty, let refusal = message["refusal"] as? String, !refusal.isEmpty {
            blocks.append(["type": "text", "text": refusal])
        }
        let calls = message["tool_calls"] as? [[String: Any]] ?? []
        for (index, call) in calls.enumerated() {
            let id = nonEmpty(call["id"] as? String) ?? "call_\(index)"
            let function = call["function"] as? [String: Any]
            let custom = call["custom"] as? [String: Any]
            let name = (function?["name"] as? String) ?? (custom?["name"] as? String) ?? ""
            let arguments = function?["arguments"] ?? custom?["input"]
            var input = objectValue(arguments)
            if input.isEmpty, function == nil, let text = arguments as? String, !text.isEmpty {
                input = ["input": text]
            }
            blocks.append(["type": "tool_use", "id": id, "name": name, "input": input])
        }
        return ["content": blocks]
    }

    // MARK: Gemini

    /// Native `generateContent`. Not the OpenAI-compatible `/openai` shim.
    public static func geminiBody(model: String, system: String, tools: [[String: Any]],
                                  messages: [[String: Any]]) -> [String: Any] {
        var calls: [String: CallRef] = [:]
        var contents: [[String: Any]] = []
        for message in messages {
            let blocks = message["content"] as? [[String: Any]] ?? []
            if (message["role"] as? String) == "assistant" {
                let parts = geminiModelParts(message, blocks: blocks)
                if !parts.isEmpty { contents.append(["role": "model", "parts": parts]) }
                remember(blocks, in: &calls)
            } else {
                let parts = geminiUserParts(blocks, calls: calls)
                if !parts.isEmpty { contents.append(["role": "user", "parts": parts]) }
            }
        }
        return [
            "systemInstruction": ["parts": [["text": system]]],
            "contents": contents,
            "tools": [["functionDeclarations": geminiDeclarations(tools)]],
            "generationConfig": ["maxOutputTokens": 1024],
        ]
    }

    public static func geminiModelID(_ model: String) -> String {
        var id = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "models/"
        if id.lowercased().hasPrefix(prefix) { id = String(id.dropFirst(prefix.count)) }
        return id
    }

    public static func geminiGenerateURL(base: String, model: String) throws -> URL {
        let root = EndpointURL.normalize(base)
        let id = geminiModelID(model)
        guard !id.isEmpty else { throw MidasError("Choose a model in Settings.") }
        guard !id.contains("/"), !id.contains("?"), !id.contains("#"), !id.contains(":") else {
            throw MidasError("The model id is not valid for Gemini.")
        }
        guard let url = URL(string: root + "/models/" + id + ":generateContent"), url.host != nil else {
            throw MidasError("Invalid base URL: \(root)")
        }
        return url
    }

    public static func geminiPOST(apiKey: String, baseURL: String, model: String, system: String,
                                  tools: [[String: Any]], messages: [[String: Any]]) throws -> URLRequest {
        let url = try geminiGenerateURL(base: baseURL, model: model)
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.httpMethod = "POST"
        request.setValue(APIKey.normalize(apiKey), forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try encode(geminiBody(model: model, system: system, tools: tools, messages: messages))
        return request
    }

    public static func geminiReply(_ json: [String: Any]) throws -> [String: Any] {
        if let message = errorMessage(json) { throw MidasError("Model API: \(message)") }
        if let feedback = json["promptFeedback"] as? [String: Any],
           let reason = nonEmpty(feedback["blockReason"] as? String) {
            throw MidasError("Model API: Gemini blocked the request (\(reason)).")
        }
        guard let candidate = (json["candidates"] as? [[String: Any]])?.first,
              let content = candidate["content"] as? [String: Any] else {
            throw MidasError("Model API: Gemini returned no reply.")
        }
        let parts = content["parts"] as? [[String: Any]] ?? []
        if parts.isEmpty {
            let reason = (candidate["finishReason"] as? String) ?? "empty"
            throw MidasError("Model API: Gemini returned no reply (\(reason)).")
        }
        var blocks: [[String: Any]] = []
        var callIndex = 0
        for part in parts {
            let thought = (part["thought"] as? Bool) == true
            if !thought, let text = part["text"] as? String, !text.isEmpty {
                blocks.append(["type": "text", "text": text])
            }
            if let call = part["functionCall"] as? [String: Any] {
                let name = nonEmpty(call["name"] as? String) ?? "tool"
                let supplied = nonEmpty(call["id"] as? String)
                let id = supplied ?? "call_\(callIndex)"
                callIndex += 1
                var block: [String: Any] = [
                    "type": "tool_use",
                    "id": id,
                    "name": name,
                    "input": objectValue(call["args"]),
                ]
                if let supplied { block["providerCallID"] = supplied }
                blocks.append(block)
            }
        }
        return ["content": blocks, "geminiParts": parts]
    }

    /// What the loop stores. `geminiParts` is the model's content unchanged, thought signature
    /// included, so the next Gemini request can send that turn back as Google requires.
    public static func assistantMessage(from reply: [String: Any]) -> [String: Any] {
        var message: [String: Any] = [
            "role": "assistant",
            "content": (reply["content"] as? [[String: Any]]) ?? [],
        ]
        if let parts = reply["geminiParts"] as? [[String: Any]], !parts.isEmpty {
            message["geminiParts"] = parts
        }
        return message
    }

    // MARK: Model lists

    public static func modelListRequest(api: ProviderAPI, url: URL, apiKey: String) throws -> URLRequest {
        switch api {
        case .anthropic:
            var request = try anthropicRequest(url: url, apiKey: apiKey)
            request.httpMethod = "GET"
            request.timeoutInterval = 20
            return request
        case .openai:
            guard url.host != nil else { throw MidasError("Invalid model list URL: \(url.absoluteString)") }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 20
            request.setValue("Bearer \(APIKey.normalize(apiKey))", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "accept")
            return request
        case .gemini:
            guard url.host != nil else { throw MidasError("Invalid model list URL: \(url.absoluteString)") }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 20
            request.setValue(APIKey.normalize(apiKey), forHTTPHeaderField: "x-goog-api-key")
            request.setValue("application/json", forHTTPHeaderField: "accept")
            return request
        }
    }

    // MARK: Private translation

    private struct CallRef {
        var name: String
        var providerCallID: String?
    }

    private static func encode(_ body: [String: Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(body) else {
            throw MidasError("Could not encode the model request.")
        }
        return try JSONSerialization.data(withJSONObject: body)
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func errorMessage(_ json: [String: Any]) -> String? {
        if let message = (json["error"] as? [String: Any])?["message"] as? String, !message.isEmpty {
            return message
        }
        if let message = json["error"] as? String, !message.isEmpty { return message }
        return nil
    }

    private static func objectValue(_ value: Any?) -> [String: Any] {
        if let object = value as? [String: Any] { return object }
        guard let text = value as? String,
              let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }

    private static func objectString(_ object: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    private static func imagePayload(_ block: [String: Any]) -> (media: String, data: String)? {
        guard (block["type"] as? String) == "image",
              let source = block["source"] as? [String: Any],
              let data = source["data"] as? String, !data.isEmpty else { return nil }
        let media = nonEmpty(source["media_type"] as? String) ?? "image/jpeg"
        return (media, data)
    }

    private static func textAndImages(_ content: Any?) -> (text: String, images: [[String: Any]]) {
        if let text = content as? String { return (text, []) }
        guard let blocks = content as? [[String: Any]] else { return ("", []) }
        var lines: [String] = []
        var images: [[String: Any]] = []
        for block in blocks {
            switch block["type"] as? String {
            case "text":
                if let text = block["text"] as? String, !text.isEmpty { lines.append(text) }
            case "image":
                images.append(block)
            default:
                break
            }
        }
        return (lines.joined(separator: "\n"), images)
    }

    private static func openAITools(_ tools: [[String: Any]]) -> [[String: Any]] {
        tools.map { tool in
            [
                "type": "function",
                "function": [
                    "name": tool["name"] as? String ?? "",
                    "description": tool["description"] as? String ?? "",
                    "parameters": tool["input_schema"] as? [String: Any]
                        ?? ["type": "object", "properties": [String: Any]()],
                ],
            ]
        }
    }

    private static func openAIImagePart(_ block: [String: Any]) -> [String: Any]? {
        guard let image = imagePayload(block) else { return nil }
        return ["type": "image_url", "image_url": ["url": "data:\(image.media);base64,\(image.data)"]]
    }

    private static func openAIAssistant(_ blocks: [[String: Any]]) -> [String: Any] {
        let text = blocks.compactMap { block -> String? in
            guard (block["type"] as? String) == "text" else { return nil }
            let text = block["text"] as? String ?? ""
            return text.isEmpty ? nil : text
        }.joined(separator: "\n")
        var calls: [[String: Any]] = []
        for (index, block) in blocks.enumerated() where (block["type"] as? String) == "tool_use" {
            let id = nonEmpty(block["id"] as? String) ?? "call_\(index)"
            let name = (block["name"] as? String) ?? ""
            let input = block["input"] as? [String: Any] ?? [:]
            calls.append([
                "id": id,
                "type": "function",
                "function": ["name": name, "arguments": objectString(input)],
            ])
        }
        var message: [String: Any] = ["role": "assistant"]
        if calls.isEmpty {
            message["content"] = text
        } else {
            message["content"] = text.isEmpty ? NSNull() : text
            message["tool_calls"] = calls
        }
        return message
    }

    /// Tool messages have to follow the assistant turn immediately, and their content is text.
    /// Images from a tool result are attached to the user message after those tool messages.
    private static func openAIUser(_ blocks: [[String: Any]]) -> [[String: Any]] {
        var toolMessages: [[String: Any]] = []
        var userParts: [[String: Any]] = []
        var toolImages: [[String: Any]] = []
        for block in blocks {
            switch block["type"] as? String {
            case "text":
                if let text = block["text"] as? String, !text.isEmpty {
                    userParts.append(["type": "text", "text": text])
                }
            case "image":
                if let part = openAIImagePart(block) { userParts.append(part) }
            case "tool_result":
                let id = (block["tool_use_id"] as? String) ?? ""
                let pieces = textAndImages(block["content"])
                var toolText = pieces.text
                if !pieces.images.isEmpty {
                    let note = "Image result attached in the following user message."
                    toolText = toolText.isEmpty ? note : toolText + "\n" + note
                    for image in pieces.images {
                        if let part = openAIImagePart(image) { toolImages.append(part) }
                    }
                }
                if toolText.isEmpty { toolText = "ok" }
                toolMessages.append(["role": "tool", "tool_call_id": id, "content": toolText])
            default:
                break
            }
        }
        var messages = toolMessages
        if !toolImages.isEmpty && !userParts.contains(where: { ($0["type"] as? String) == "text" }) {
            userParts.insert(["type": "text", "text": "Image from the tool result."], at: 0)
        }
        userParts.append(contentsOf: toolImages)
        if !userParts.isEmpty { messages.append(["role": "user", "content": userParts]) }
        return messages
    }

    private static func geminiDeclarations(_ tools: [[String: Any]]) -> [[String: Any]] {
        tools.map { tool in
            [
                "name": tool["name"] as? String ?? "",
                "description": tool["description"] as? String ?? "",
                "parameters": tool["input_schema"] as? [String: Any]
                    ?? ["type": "object", "properties": [String: Any]()],
            ]
        }
    }

    private static func geminiInline(_ block: [String: Any], displayName: String? = nil) -> [String: Any]? {
        guard let image = imagePayload(block) else { return nil }
        var blob: [String: Any] = ["mimeType": image.media, "data": image.data]
        if let displayName { blob["displayName"] = displayName }
        return ["inlineData": blob]
    }

    private static func remember(_ blocks: [[String: Any]], in calls: inout [String: CallRef]) {
        for block in blocks where (block["type"] as? String) == "tool_use" {
            guard let id = nonEmpty(block["id"] as? String) else { continue }
            calls[id] = CallRef(
                name: nonEmpty(block["name"] as? String) ?? "tool",
                providerCallID: nonEmpty(block["providerCallID"] as? String)
            )
        }
    }

    private static func geminiModelParts(_ message: [String: Any], blocks: [[String: Any]]) -> [[String: Any]] {
        if let parts = message["geminiParts"] as? [[String: Any]], !parts.isEmpty { return parts }
        var parts: [[String: Any]] = []
        let text = blocks.compactMap { block -> String? in
            guard (block["type"] as? String) == "text", let text = block["text"] as? String, !text.isEmpty else {
                return nil
            }
            return text
        }.joined(separator: "\n")
        if !text.isEmpty { parts.append(["text": text]) }
        let uses = blocks.filter { ($0["type"] as? String) == "tool_use" }
        for (index, block) in uses.enumerated() {
            var call: [String: Any] = [
                "name": nonEmpty(block["name"] as? String) ?? "tool",
                "args": block["input"] as? [String: Any] ?? [:],
            ]
            if let id = nonEmpty(block["providerCallID"] as? String) { call["id"] = id }
            var part: [String: Any] = ["functionCall": call]
            if index == 0 { part["thoughtSignature"] = skipThoughtSignature }
            parts.append(part)
        }
        return parts
    }

    private static func geminiUserParts(_ blocks: [[String: Any]], calls: [String: CallRef]) -> [[String: Any]] {
        var parts: [[String: Any]] = []
        for block in blocks {
            switch block["type"] as? String {
            case "text":
                if let text = block["text"] as? String, !text.isEmpty {
                    parts.append(["text": text])
                }
            case "image":
                if let inline = geminiInline(block) { parts.append(inline) }
            case "tool_result":
                let id = (block["tool_use_id"] as? String) ?? ""
                let ref = calls[id]
                let pieces = textAndImages(block["content"])
                var result = pieces.text
                if result.isEmpty { result = pieces.images.isEmpty ? "ok" : "Screenshot attached." }
                var response: [String: Any] = ["result": result]
                var blobs: [[String: Any]] = []
                for (index, image) in pieces.images.enumerated() {
                    let label = pieces.images.count == 1 ? "screenshot" : "screenshot-\(index + 1)"
                    guard let inline = geminiInline(image, displayName: label),
                          let blob = inline["inlineData"] as? [String: Any] else { continue }
                    blobs.append(["inlineData": blob])
                    response[label] = ["$ref": label]
                }
                var functionResponse: [String: Any] = [
                    "name": ref?.name ?? "tool",
                    "response": response,
                ]
                if let providerID = ref?.providerCallID { functionResponse["id"] = providerID }
                if !blobs.isEmpty { functionResponse["parts"] = blobs }
                parts.append(["functionResponse": functionResponse])
            default:
                break
            }
        }
        return parts
    }
}
