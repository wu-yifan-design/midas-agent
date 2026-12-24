import Foundation

/// MCP surface for local agents. The tools stay inside one attached window; the app
/// still decides whether an action may run.
public enum WindowMCP {
    public static let protocolVersion = "2024-11-05"
    public static let serverName = "midas"

    public static let attachTools: Set<String> = [
        "list_windows", "window_under_cursor", "attach_window", "detach_window",
    ]

    public static let windowTools: Set<String> = [
        "look", "read", "screenshot", "click", "set_value", "type_text", "key",
        "menu", "move_window", "scroll", "click_at",
    ]

    public static var allTools: Set<String> { attachTools.union(windowTools) }

    /// JSON-RPC methods this server answers. Notifications have no reply.
    public enum Route: Equatable {
        case reply([String: Any])
        case call(id: Any, name: String, arguments: [String: Any])
        case ignore
        case error(id: Any?, code: Int, message: String)

        public static func == (lhs: Route, rhs: Route) -> Bool {
            switch (lhs, rhs) {
            case (.ignore, .ignore): return true
            case let (.error(lid, lc, lm), .error(rid, rc, rm)):
                return String(describing: lid) == String(describing: rid) && lc == rc && lm == rm
            case let (.call(lid, ln, _), .call(rid, rn, _)):
                return String(describing: lid) == String(describing: rid) && ln == rn
            case (.reply, .reply): return true
            default: return false
            }
        }
    }

    public static func route(_ message: [String: Any], version: String) -> Route {
        let method = message["method"] as? String ?? ""
        let id = message["id"]
        let params = message["params"] as? [String: Any] ?? [:]

        if id == nil {
            return .ignore
        }

        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? protocolVersion
            let agreed = requested.isEmpty ? protocolVersion : requested
            return .reply(result(id: id, [
                "protocolVersion": agreed,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": serverName, "version": version],
                "instructions": "Midas operates one attached macOS window. Call attach_window first, with window_id or under_cursor true. window_under_cursor only describes the window. Risky actions ask the person at the Mac.",
            ]))
        case "ping":
            return .reply(result(id: id, [:]))
        case "tools/list":
            return .reply(result(id: id, ["tools": tools()]))
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            if let problem = validate(name: name, arguments: arguments) {
                return .reply(toolResult(id: id, text: problem, isError: true))
            }
            return .call(id: id as Any, name: name, arguments: arguments)
        default:
            return .error(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    public static func tools() -> [[String: Any]] {
        [
            tool("list_windows", "List on-screen windows Midas can attach to. Each row has window_id, app, title and frame.", [:]),
            tool("window_under_cursor", "Describe the window under the pointer, without attaching.", [:]),
            tool("attach_window", "Attach to one window. Later tools act only on that window. Pass window_id, or under_cursor true.",
                 ["window_id": ["type": "integer", "description": "Window-server id from list_windows"],
                  "under_cursor": ["type": "boolean", "description": "Attach to the window under the pointer"]]),
            tool("detach_window", "Release the attached window.", [:]),
            tool("look", "Return the attached window's accessibility outline with element ids.", [:]),
            tool("read", "Return the full text of one element.",
                 ["id": ["type": "integer"]], required: ["id"]),
            tool("screenshot", "Capture the attached window. Use click_at with coordinates in this image.", [:]),
            tool("click", "Click an element in the attached window.",
                 ["id": ["type": "integer"], "double": ["type": "boolean"]], required: ["id"]),
            tool("set_value", "Set an element's value.",
                 ["id": ["type": "integer"], "value": ["type": "string"]], required: ["id", "value"]),
            tool("type_text", "Type text at the current keyboard focus in the attached window.",
                 ["text": ["type": "string"]], required: ["text"]),
            tool("key", "Press a key or shortcut in the attached window, e.g. \"cmd+s\".",
                 ["combo": ["type": "string"]], required: ["combo"]),
            tool("menu", "Choose a menu-bar command by its path of titles.",
                 ["path": ["type": "array", "items": ["type": "string"]]], required: ["path"]),
            tool("move_window", "Move or resize the attached window. Coordinates are screen points, top-left origin.",
                 ["x": ["type": "number"], "y": ["type": "number"],
                  "width": ["type": "number"], "height": ["type": "number"]]),
            tool("scroll", "Scroll inside the attached window.",
                 ["direction": ["type": "string", "enum": ["up", "down", "left", "right"]],
                  "id": ["type": "integer"], "amount": ["type": "integer"]], required: ["direction"]),
            tool("click_at", "Click at pixel coordinates in the latest screenshot of the attached window.",
                 ["x": ["type": "number"], "y": ["type": "number"], "double": ["type": "boolean"]],
                 required: ["x", "y"]),
        ]
    }

    public static func validate(name: String, arguments: [String: Any]) -> String? {
        guard allTools.contains(name) else { return "Unknown tool \(name)." }
        switch name {
        case "attach_window":
            if boolValue(arguments["under_cursor"]) { return nil }
            if int(arguments["window_id"]) == nil {
                return "attach_window needs window_id, or under_cursor true."
            }
            return nil
        case "read", "click":
            return int(arguments["id"]) == nil ? "\(name) needs id." : nil
        case "set_value":
            if int(arguments["id"]) == nil { return "set_value needs id." }
            if string(arguments["value"]) == nil { return "set_value needs value." }
            return nil
        case "type_text":
            return string(arguments["text"]) == nil ? "type_text needs text." : nil
        case "key":
            return string(arguments["combo"]) == nil ? "key needs combo." : nil
        case "menu":
            return stringList(arguments["path"]).isEmpty ? "menu needs a path of titles." : nil
        case "scroll":
            let direction = string(arguments["direction"]) ?? ""
            return ["up", "down", "left", "right"].contains(direction) ? nil : "scroll needs direction up, down, left or right."
        case "click_at":
            if number(arguments["x"]) == nil || number(arguments["y"]) == nil {
                return "click_at needs x and y in the latest screenshot."
            }
            return nil
        default:
            return nil
        }
    }

    public static func result(id: Any?, _ value: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id ?? NSNull(), "result": value]
    }

    public static func error(id: Any?, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]]
    }

    public static func toolResult(id: Any?, text: String, isError: Bool = false,
                                  imageJPEGBase64: String? = nil) -> [String: Any] {
        var content: [[String: Any]] = [["type": "text", "text": text]]
        if let imageJPEGBase64 {
            content.append(["type": "image", "data": imageJPEGBase64, "mimeType": "image/jpeg"])
        }
        return result(id: id, ["content": content, "isError": isError])
    }

    private static func tool(_ name: String, _ description: String, _ properties: [String: Any],
                             required: [String] = []) -> [String: Any] {
        [
            "name": name,
            "description": description,
            "inputSchema": [
                "type": "object",
                "properties": properties,
                "required": required,
            ] as [String: Any],
        ]
    }

    public static func intValue(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        if let double = value as? Double, double.isFinite { return Int(double) }
        if let string = value as? String { return Int(string) }
        return nil
    }

    public static func boolValue(_ value: Any?) -> Bool {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String {
            return ["1", "true", "yes"].contains(string.lowercased())
        }
        return false
    }

    public static func stringList(_ value: Any?) -> [String] {
        if let path = value as? [String] { return path }
        if let path = value as? [Any] { return path.compactMap { string($0) } }
        return []
    }

    /// Screenshot pixels are 0..<width and 0..<height. A point outside that image is not on the window.
    public static func screenshotContains(x: Double, y: Double, width: Int, height: Int) -> Bool {
        x.isFinite && y.isFinite && width > 0 && height > 0
            && x >= 0 && y >= 0 && x < Double(width) && y < Double(height)
    }

    private static func int(_ value: Any?) -> Int? { intValue(value) }

    private static func number(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
    }

    private static func string(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }
}

/// MCP stdio uses Content-Length frames. A leftover buffer holds a partial frame.
public enum MCPFraming {
    /// Screenshots travel as base64 in the reply, so a frame can be large, but not unbounded.
    public static let maxFrameBytes = 16 * 1024 * 1024

    public static func encode(_ object: [String: Any]) throws -> Data {
        let body = try JSONSerialization.data(withJSONObject: object)
        var header = Data("Content-Length: \(body.count)\r\n\r\n".utf8)
        header.append(body)
        return header
    }

    /// Pulls one complete JSON object out of `buffer`, if a full frame is present.
    public static func decode(from buffer: inout Data) -> [String: Any]? {
        if looksLikeJSON(buffer) { return decodeLine(from: &buffer) }
        return decodeFramed(from: &buffer)
    }

    /// A complete header with a negative or huge length cannot be recovered by reading more.
    public static func hasInvalidFrame(_ buffer: Data) -> Bool {
        if looksLikeJSON(buffer) { return false }
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { return false }
        let header = String(data: buffer.subdata(in: buffer.startIndex..<headerEnd.lowerBound), encoding: .utf8) ?? ""
        guard let length = contentLength(in: header) else { return true }
        return length < 0 || length > maxFrameBytes
    }

    private static func decodeFramed(from buffer: inout Data) -> [String: Any]? {
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let header = String(data: buffer.subdata(in: buffer.startIndex..<headerEnd.lowerBound), encoding: .utf8) ?? ""
        guard let length = contentLength(in: header), length >= 0, length <= maxFrameBytes else { return nil }
        let bodyStart = headerEnd.upperBound
        guard buffer.distance(from: bodyStart, to: buffer.endIndex) >= length else { return nil }
        let bodyEnd = buffer.index(bodyStart, offsetBy: length)
        let body = buffer.subdata(in: bodyStart..<bodyEnd)
        buffer.removeSubrange(buffer.startIndex..<bodyEnd)
        return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    }

    /// Some local clients still write one JSON object per line.
    private static func decodeLine(from buffer: inout Data) -> [String: Any]? {
        guard let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) else { return nil }
        let line = buffer.subdata(in: buffer.startIndex..<newline)
        buffer.removeSubrange(buffer.startIndex...newline)
        let trimmed = line.trimmingASCII
        guard !trimmed.isEmpty else { return decode(from: &buffer) }
        return (try? JSONSerialization.jsonObject(with: trimmed)) as? [String: Any]
    }

    /// Header frames start with a field name. NDJSON starts with `{`. Anything else waits.
    private static func looksLikeJSON(_ buffer: Data) -> Bool {
        for byte in buffer {
            if byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t")
                || byte == UInt8(ascii: "\r") || byte == UInt8(ascii: "\n") { continue }
            return byte == UInt8(ascii: "{")
        }
        return false
    }

    private static func contentLength(in header: String) -> Int? {
        for raw in header.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, parts[0].lowercased() == "content-length" else { continue }
            return Int(parts[1].trimmingCharacters(in: .whitespaces))
        }
        return nil
    }
}

private extension Data {
    var trimmingASCII: Data {
        var start = startIndex
        var end = endIndex
        while start < end, self[start] == UInt8(ascii: " ") || self[start] == UInt8(ascii: "\r") {
            start = index(after: start)
        }
        while end > start {
            let previous = index(before: end)
            if self[previous] == UInt8(ascii: " ") || self[previous] == UInt8(ascii: "\r") {
                end = previous
            } else {
                break
            }
        }
        return subdata(in: start..<end)
    }
}
