import XCTest
import MidasCore

final class WindowMCPTests: XCTestCase {
    func testInitializeAgreesProtocolAndNamesTheWindowScope() {
        let route = WindowMCP.route([
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": ["protocolVersion": "2025-03-26"],
        ], version: "0.1.1")
        guard case .reply(let reply) = route else { return XCTFail("expected a reply") }
        let result = reply["result"] as? [String: Any]
        XCTAssertEqual(result?["protocolVersion"] as? String, "2025-03-26")
        let instructions = result?["instructions"] as? String ?? ""
        XCTAssertTrue(instructions.contains("one attached macOS window"))
    }

    func testToolsStayOnOneWindow() {
        let names = Set(WindowMCP.tools().compactMap { $0["name"] as? String })
        XCTAssertEqual(names, WindowMCP.allTools)
        XCTAssertFalse(names.contains("bash"))
        XCTAssertNil(WindowMCP.validate(name: "click", arguments: ["id": 4]))
        XCTAssertEqual(WindowMCP.validate(name: "click", arguments: [:]), "click needs id.")
        XCTAssertEqual(WindowMCP.validate(name: "attach_window", arguments: [:]),
                       "attach_window needs window_id, or under_cursor true.")
        XCTAssertNil(WindowMCP.validate(name: "attach_window", arguments: ["under_cursor": true]))
        XCTAssertNil(WindowMCP.validate(name: "menu", arguments: ["path": ["File", "New Folder"]]))
        XCTAssertEqual(WindowMCP.validate(name: "menu", arguments: ["path": []]),
                       "menu needs a path of titles.")
    }

    func testJSONArgumentsKeepWindowIdsAndMenuPaths() throws {
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 3,
            "method": "tools/call",
            "params": [
                "name": "attach_window",
                "arguments": ["window_id": 42],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let message = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        guard case .call(_, let name, let arguments) = WindowMCP.route(message, version: "0.1.1") else {
            return XCTFail("expected a tool call")
        }
        XCTAssertEqual(name, "attach_window")
        XCTAssertEqual(WindowMCP.intValue(arguments["window_id"]), 42)

        let menu: [String: Any] = ["path": ["File", "Move to Trash"]]
        let menuData = try JSONSerialization.data(withJSONObject: menu)
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: menuData) as? [String: Any])
        XCTAssertEqual(WindowMCP.stringList(decoded["path"]), ["File", "Move to Trash"])
        XCTAssertNil(WindowMCP.validate(name: "menu", arguments: decoded))
    }

    func testUnknownToolAndMethodAreRejected() {
        XCTAssertEqual(WindowMCP.validate(name: "screenshot_desktop", arguments: [:]),
                       "Unknown tool screenshot_desktop.")
        let route = WindowMCP.route([
            "jsonrpc": "2.0", "id": "a", "method": "resources/list",
        ], version: "0.1.1")
        guard case .error(_, let code, let message) = route else { return XCTFail("expected an error") }
        XCTAssertEqual(code, -32601)
        XCTAssertTrue(message.contains("resources/list"))
    }

    func testFramingRoundTripAndPartialBuffer() throws {
        let message: [String: Any] = ["jsonrpc": "2.0", "id": 7, "method": "ping"]
        let encoded = try MCPFraming.encode(message)
        let partial = encoded.prefix(12)
        var buffer = Data(partial)
        XCTAssertNil(MCPFraming.decode(from: &buffer))
        buffer.append(encoded.dropFirst(12))
        let decoded = MCPFraming.decode(from: &buffer)
        XCTAssertEqual(decoded?["method"] as? String, "ping")
        XCTAssertTrue(buffer.isEmpty)

        var line = Data("{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"ping\"}\n".utf8)
        let ndjson = MCPFraming.decode(from: &line)
        XCTAssertEqual(ndjson?["method"] as? String, "ping")
        XCTAssertTrue(line.isEmpty)
    }

    func testNotificationIsIgnored() {
        let route = WindowMCP.route([
            "jsonrpc": "2.0", "method": "notifications/initialized",
        ], version: "0.1.1")
        XCTAssertEqual(route, .ignore)
    }
}
