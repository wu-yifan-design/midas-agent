import AppKit
import ApplicationServices

// All coordinates in this file are global, top-left origin (Accessibility / CGWindowList / CGEvent).

/// The window the user pointed at.
struct Target: @unchecked Sendable {
    let pid: pid_t
    let appName: String
    let bundleID: String
    /// Window-server id, used to screenshot exactly this window.
    let windowID: CGWindowID
    let app: AXUIElement
    let window: AXUIElement
    var frame: CGRect
}

// MARK: - Small AX helpers

func axAttr(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

func axString(_ element: AXUIElement, _ name: String) -> String? {
    axAttr(element, name) as? String
}

func axChildren(_ element: AXUIElement) -> [AXUIElement] {
    (axAttr(element, "AXChildren") as? [AXUIElement]) ?? []
}

func axElement(_ element: AXUIElement, _ name: String) -> AXUIElement? {
    guard let value = axAttr(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
}

func cgPoint(_ value: AnyObject?) -> CGPoint? {
    guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero
    return AXValueGetValue(value as! AXValue, .cgPoint, &point) ? point : nil
}

func cgSize(_ value: AnyObject?) -> CGSize? {
    guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var size = CGSize.zero
    return AXValueGetValue(value as! AXValue, .cgSize, &size) ? size : nil
}

func axFrame(_ element: AXUIElement) -> CGRect? {
    guard let origin = cgPoint(axAttr(element, "AXPosition")),
          let size = cgSize(axAttr(element, "AXSize")) else { return nil }
    return CGRect(origin: origin, size: size)
}

@discardableResult
func axSet(_ element: AXUIElement, _ name: String, _ value: CFTypeRef) -> Bool {
    AXUIElementSetAttributeValue(element, name as CFString, value) == .success
}

// MARK: - Picking the window under the cursor

enum WindowPicker {
    static func cursor() -> CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    /// Topmost normal window under the cursor that isn't ours.
    /// Returns `current` unchanged when it is still the one under the cursor, or when the cursor is over
    /// the desktop / Dock / menu bar (so the lock survives a drifting hand).
    static func underCursor(reusing current: Target?) -> Target? {
        let point = cursor()
        let me = getpid()
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return current
        }
        for info in list { // front to back
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != me,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.width > 40, bounds.height > 40,
                  bounds.contains(point) else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha < 0.05 { continue }
            let windowID = CGWindowID((info[kCGWindowNumber as String] as? Int) ?? 0)
            if let current, current.pid == pid, current.windowID == windowID, current.frame == bounds {
                return current
            }
            return makeTarget(pid: pid, bounds: bounds, windowID: windowID, exact: false)
        }
        return current
    }

    /// Where a window is right now, straight from the window server (no call into its app, so it
    /// is cheap enough to ask many times a second). Nil when the window is gone.
    static func place(of windowID: CGWindowID) -> (frame: CGRect, onScreen: Bool)? {
        guard windowID != 0,
              let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let info = list.first,
              let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else { return nil }
        return (bounds, (info[kCGWindowIsOnscreen as String] as? Bool) ?? false)
    }

    /// The target for a window found some other way than under the cursor.
    static func target(pid: pid_t, bounds: CGRect, windowID: CGWindowID) -> Target? {
        makeTarget(pid: pid, bounds: bounds, windowID: windowID, exact: false)
    }

    /// The accessibility window whose frame matches `bounds`. No fallback to another window.
    static func exactTarget(pid: pid_t, bounds: CGRect, windowID: CGWindowID) -> Target? {
        makeTarget(pid: pid, bounds: bounds, windowID: windowID, exact: true)
    }

    private static func makeTarget(pid: pid_t, bounds: CGRect, windowID: CGWindowID, exact: Bool) -> Target? {
        let app = AXUIElementCreateApplication(pid)
        let windows = (axAttr(app, "AXWindows") as? [AXUIElement]) ?? []

        func matches(_ window: AXUIElement) -> Bool {
            guard let frame = axFrame(window) else { return false }
            return abs(frame.minX - bounds.minX) < 4 && abs(frame.minY - bounds.minY) < 4
                && abs(frame.width - bounds.width) < 4 && abs(frame.height - bounds.height) < 4
        }

        let window: AXUIElement?
        if exact {
            window = windows.first(where: matches)
        } else {
            window = windows.first(where: matches)
                ?? axElement(app, "AXFocusedWindow")
                ?? axElement(app, "AXMainWindow")
                ?? windows.first
        }
        guard let window else { return nil }

        // Electron apps only build their accessibility tree when asked. Ask now, so it is ready
        // by the time the user has finished talking.
        axSet(app, "AXManualAccessibility", kCFBooleanTrue)

        let running = NSRunningApplication(processIdentifier: pid)
        return Target(pid: pid,
                      appName: running?.localizedName ?? "App",
                      bundleID: running?.bundleIdentifier ?? "",
                      windowID: windowID,
                      app: app,
                      window: window,
                      frame: bounds)
    }
}

// MARK: - Reading and driving a window

/// Turns a window's accessibility tree into a compact outline with stable numeric ids,
/// and executes the model's tool calls against those ids. Used from one background task at a time.
final class AXController: @unchecked Sendable {
    private struct Key: Hashable {
        let element: AXUIElement
        static func == (a: Key, b: Key) -> Bool { CFEqual(a.element, b.element) }
        func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
    }

    private struct Node {
        var role = ""
        var subrole = ""
        var title = ""
        var desc = ""
        var placeholder = ""
        var value: AnyObject?
        var enabled = true
        var focused = false
        var selected = false
        var children: [AXUIElement] = []
        var frame: CGRect?
    }

    private static let attributes = [
        "AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXPlaceholderValue", "AXValue",
        "AXEnabled", "AXFocused", "AXSelected", "AXChildren", "AXPosition", "AXSize",
    ]
    /// Always listed, even without a label.
    private static let actionable: Set<String> = [
        "AXButton", "AXTextField", "AXTextArea", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
        "AXMenuButton", "AXComboBox", "AXSlider", "AXLink", "AXIncrementor", "AXDisclosureTriangle",
        "AXRow", "AXMenuItem", "AXColorWell", "AXDateField",
    ]
    private static let toggles: Set<String> = ["AXCheckBox", "AXRadioButton"]
    private static let titleBarButtons: Set<String> = [
        "AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton",
    ]
    private static let numeric: Set<String> = ["AXSlider", "AXIncrementor", "AXLevelIndicator", "AXProgressIndicator"]

    private struct Entry {
        let id: Int
        let indent: Int
        let text: String
        /// Role and label only: what makes the element "the same one" to the model.
        let identity: String
        /// True for the window's own text and controls; false for the window itself, its
        /// title-bar buttons and bare containers.
        let content: Bool
    }

    /// How one element reads in the outline, before its id is attached.
    private struct Summary {
        var kind = ""
        var label = ""
        var value = ""
        var flags: [String] = []
        var isText = false
    }

    private var elements: [Int: AXUIElement] = [:]
    private var ids: [Key: Int] = [:]
    private var nextID = 1
    private var boosted = false
    /// When this controller last asked an app to build its tree, so a window that really is
    /// nearly empty does not make every read wait.
    private var lastAsk = Date.distantPast
    private var targetPID: pid_t?
    /// Auto-pilot mode: the window is not brought forward up front. Actions that need the keyboard
    /// or the mouse borrow focus first, and `returnFocus()` hands it back.
    var background = false
    private var currentTarget: Target?
    private var focusBorrowed = false
    private var borrowedFrom: NSRunningApplication?
    /// What the model last saw, by element id, so later updates can be sent as changes only.
    private var baseline: [Int: String] = [:]
    /// Role and label of each element as the model last saw it. Some apps reuse one element for new
    /// content (list rows, tabs), so an id can stay valid while it comes to mean something else.
    private var identities: [Int: String] = [:]
    /// Number of elements in the most recent outline. A tiny number means the app exposes almost nothing.
    private(set) var lastCount = 0
    /// Local-agent stop: checked between steps so a detach can end an action already in flight.
    var shouldAbort: (() -> Bool)?

    func reset() {
        elements = [:]
        ids = [:]
        nextID = 1
        boosted = false
        baseline = [:]
        identities = [:]
        lastCount = 0
    }

    // MARK: Snapshot

    /// Header + outline sent with the user's command.
    func context(_ target: Target, screen: String) -> String {
        let frame = axFrame(target.window) ?? target.frame
        let title = axString(target.window, "AXTitle") ?? ""
        let menus = menuBarItems(target).compactMap { axString($0, "AXTitle") }.filter { !$0.isEmpty }
        return """
        App: \(target.appName)
        Window: "\(title)" at x=\(Int(frame.minX)) y=\(Int(frame.minY)) width=\(Int(frame.width)) height=\(Int(frame.height))
        Usable screen area: \(screen)
        Menu bar: \(menus.joined(separator: ", "))

        Window elements:
        \(snapshot(target))
        """
    }

    /// Full outline of the window. Becomes the baseline for `changes`.
    func snapshot(_ target: Target) -> String {
        let entries = collect(target)
        remember(entries)
        return render(entries)
    }

    /// What changed since the model last saw the window. Also the self-check: when nothing changed,
    /// it says so, which tells the model its action probably did not work.
    func changes(_ target: Target) -> String {
        let entries = collect(target)
        let previous = baseline
        remember(entries)

        let fresh = entries.filter { previous[$0.id] != $0.text }
        let gone = previous.keys.filter { baseline[$0] == nil }.sorted()
        if fresh.isEmpty && gone.isEmpty {
            return "No visible change in the window. If you expected one, the action may not have worked."
        }
        if fresh.count > max(40, entries.count / 2) {
            return "Window now:\n" + render(entries)
        }
        var text = "Window changes (call look for the full outline):"
        if !fresh.isEmpty {
            text += "\nNew or changed:\n" + fresh.map { "  " + $0.text }.joined(separator: "\n")
        }
        if !gone.isEmpty {
            text += "\nGone: " + gone.map(String.init).joined(separator: ", ")
        }
        return text
    }

    /// A fingerprint of what the window shows, ignoring element ids. Auto-pilot compares these
    /// to notice changes without calling the model. Does not affect what `changes` reports.
    /// Nil when the window cannot be read right now.
    func signature(_ target: Target) -> Int? {
        let entries = build(target)
        // A view whose tree is not there right now cannot be compared. Reading it is what makes
        // the app build it again, so say "nothing to compare" and let the next look see it.
        // Reporting the empty window as a change would wake the model to look at nothing.
        guard !isHollow(entries) else { return nil }
        var hasher = Hasher()
        for entry in entries {
            // Entry text looks like `[12] button "Save"`; skip the id so re-created elements match.
            hasher.combine(String(entry.text.drop(while: { $0 != "]" })))
        }
        return hasher.finalize()
    }

    /// A report on how this window reads to Midas, for working out why a control cannot be found
    /// or pressed. It gives counts, and the role, label and available actions of each control;
    /// it leaves out the window's text.
    func diagnosis(_ target: Target) -> String {
        struct Seen {
            var visited = 0
            var listed = 0
            var roles: [String: Int] = [:]
            var controls: [String] = []
        }
        var seen = Seen()
        let clip = axFrame(target.window) ?? target.frame

        func visit(_ element: AXUIElement, depth: Int) {
            guard seen.visited < 20_000, depth < 60 else { return }
            let node = fetch(element)
            seen.visited += 1
            if depth > 0, let frame = node.frame, frame.width > 0, frame.height > 0,
               !frame.intersects(clip), node.role != "AXMenu", node.role != "AXMenuItem" {
                return
            }
            let summary = summarize(node)
            let actionable = Self.actionable.contains(node.role)
            if depth == 0 || !summary.label.isEmpty || actionable {
                seen.listed += 1
                seen.roles[summary.kind, default: 0] += 1
                if actionable, node.role != "AXRow" {
                    var names: CFArray?
                    AXUIElementCopyActionNames(element, &names)
                    let actions = ((names as? [String]) ?? []).map { shortName($0) }.joined(separator: ",")
                    let inside = seen.listed <= Config.maxNodes ? "" : "  <-- past the \(Config.maxNodes)-line limit"
                    seen.controls.append("#\(seen.listed) \(summary.kind) \"\(clean(summary.label, 50))\""
                        + (node.enabled ? "" : " (disabled)") + " actions=[\(actions)]\(inside)")
                }
            }
            for child in node.children { visit(child, depth: depth + 1) }
        }
        visit(target.window, depth: 0)

        let roles = seen.roles.sorted { $0.value > $1.value }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        return """
        App: \(target.appName) (\(target.bundleID)), pid \(target.pid)
        Window frame: \(clip)
        Elements visited: \(seen.visited)
        Lines the outline would need: \(seen.listed) (the model is sent the first \(Config.maxNodes))
        Lines by kind: \(roles)

        Controls, in outline order:
        \(seen.controls.joined(separator: "\n"))

        """
    }

    /// How many lines the outline has right now, read once without waiting. For diagnosis.
    func signatureCount(_ target: Target) -> Int {
        build(target).count
    }

    /// Words a user is likely to say about this window: the app, its menus and visible labels.
    /// Fed to speech recognition as hints. Uses no ids, so any controller instance can run it.
    func vocabulary(_ target: Target) -> [String] {
        var words = [target.appName]
        if let title = axString(target.window, "AXTitle") { words.append(title) }
        words += menuBarItems(target).compactMap { axString($0, "AXTitle") }

        var queue = [target.window]
        var visited = 0
        while !queue.isEmpty, visited < 150, words.count < 140 {
            let node = fetch(queue.removeFirst())
            visited += 1
            for text in [node.title, node.desc] where !text.isEmpty && text.count <= 40 {
                words.append(text)
            }
            queue.append(contentsOf: node.children.prefix(30))
        }

        var seen = Set<String>()
        return words.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    private func remember(_ entries: [Entry]) {
        baseline = Dictionary(entries.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
        identities = Dictionary(entries.map { ($0.id, $0.identity) }, uniquingKeysWith: { first, _ in first })
        lastCount = entries.count
    }

    private func render(_ entries: [Entry]) -> String {
        var lines = entries.map { String(repeating: "  ", count: $0.indent) + $0.text }
        if entries.count >= Config.maxNodes {
            lines.append("… (truncated: use scroll, or read an element for its full text)")
        }
        return lines.joined(separator: "\n")
    }

    private func collect(_ target: Target) -> [Entry] {
        var entries = build(target)
        guard isHollow(entries), Date().timeIntervalSince(lastAsk) > 15 else { return entries }
        // A window with nothing in it but its title bar. Chromium-based views (Electron apps, the
        // Codex window in ChatGPT) build their tree only once an assistive client asks, and drop it
        // again when nobody has asked for a while. Measured, the page takes about two seconds to
        // appear after the first question on Codex and over three in the Claude app. Read sooner
        // and the model is shown an empty window, so ask, then wait for it (up to 4.5 s).
        lastAsk = Date()
        boosted = true
        axSet(target.app, "AXManualAccessibility", kCFBooleanTrue)
        axSet(target.app, "AXEnhancedUserInterface", kCFBooleanTrue)
        var previous = entries.count
        for _ in 0..<18 {
            usleep(250_000)
            entries = build(target)
            // The tree arrives in pieces. Done once it has content and has stopped growing.
            if !isHollow(entries) && entries.count == previous { break }
            previous = entries.count
        }
        return entries
    }

    /// True when the outline holds no text and no controls of the window's own: either the app
    /// draws everything itself, or its tree has not been built yet.
    private func isHollow(_ entries: [Entry]) -> Bool {
        entries.count < 8 && !entries.contains { $0.content }
    }

    private func build(_ target: Target) -> [Entry] {
        var entries: [Entry] = []
        let clip = axFrame(target.window) ?? target.frame
        walk(target.window, depth: 0, indent: 0, clip: clip, entries: &entries)
        return entries
    }

    private func walk(_ element: AXUIElement, depth: Int, indent: Int, clip: CGRect,
                      entries: inout [Entry]) {
        guard entries.count < Config.maxNodes, depth < 40 else { return }
        let node = fetch(element)

        // Skip anything scrolled out of view (menus may legitimately extend past the window).
        if depth > 0, let frame = node.frame, frame.width > 0, frame.height > 0,
           !frame.intersects(clip), node.role != "AXMenu", node.role != "AXMenuItem" {
            return
        }

        let summary = summarize(node)
        let show = depth == 0 || !summary.label.isEmpty || Self.actionable.contains(node.role)
        var childIndent = indent
        if show {
            let elementID = id(for: element)
            let content = summary.isText
                || (Self.actionable.contains(node.role) && !Self.titleBarButtons.contains(node.subrole))
            entries.append(Entry(id: elementID, indent: indent, text: line(elementID, summary),
                                 identity: identity(summary), content: content))
            childIndent += 1
        }
        for child in node.children {
            walk(child, depth: depth + 1, indent: childIndent, clip: clip, entries: &entries)
        }
    }

    private func summarize(_ node: Node) -> Summary {
        var summary = Summary()
        summary.label = [node.title, node.desc, node.placeholder].first { !$0.isEmpty } ?? ""
        let isToggle = Self.toggles.contains(node.role) || node.subrole == "AXSwitch" || node.subrole == "AXToggle"

        if let string = node.value as? String {
            summary.value = string
        } else if let number = node.value as? NSNumber {
            if isToggle {
                summary.flags.append(number.boolValue ? "checked" : "unchecked")
            } else if Self.numeric.contains(node.role) {
                summary.value = number.stringValue
            }
        }

        summary.isText = node.role == "AXStaticText"
        if summary.isText && summary.label.isEmpty {
            summary.label = summary.value
            summary.value = ""
        }
        if summary.isText && summary.value == summary.label { summary.value = "" }

        summary.kind = summary.isText ? "text" : shortName(node.role)
        if !summary.isText, !node.subrole.isEmpty, node.subrole != "AXUnknown" {
            summary.kind += ":" + shortName(node.subrole)
        }
        if !node.enabled { summary.flags.append("disabled") }
        if node.focused { summary.flags.append("focused") }
        if node.selected { summary.flags.append("selected") }
        return summary
    }

    private func line(_ id: Int, _ summary: Summary) -> String {
        var line = "[\(id)] \(summary.kind)"
        if !summary.label.isEmpty { line += " \"\(clean(summary.label, summary.isText ? 160 : 80))\"" }
        if !summary.value.isEmpty { line += " value=\"\(clean(summary.value, 80))\"" }
        if !summary.flags.isEmpty { line += " (\(summary.flags.joined(separator: ", ")))" }
        return line
    }

    /// Value and state are left out on purpose: they change as a result of the model's own actions.
    private func identity(_ summary: Summary) -> String {
        summary.kind + "|" + clean(summary.label, 80)
    }

    /// Refuses to act on an element that has come to mean something else since the model saw it.
    /// The model is shown what it is now, so repeating the call is then a deliberate choice.
    private func staleness(_ id: Int, _ element: AXUIElement) -> String? {
        guard let known = identities[id] else { return nil }
        let node = fetch(element)
        // An element that no longer answers is gone; the action itself reports that.
        guard !node.role.isEmpty else { return nil }
        let summary = summarize(node)
        let now = identity(summary)
        guard now != known else { return nil }
        identities[id] = now
        return "error: element \(id) changed since you last saw it, so nothing was done. "
            + "It is now: \(line(id, summary)). If it is still the one you mean, repeat the call."
    }

    /// One IPC round-trip per element instead of twelve.
    private func fetch(_ element: AXUIElement) -> Node {
        var node = Node()
        var out: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(element, Self.attributes as CFArray,
                                                         AXCopyMultipleAttributeOptions(rawValue: 0), &out)
        guard err == .success, let values = out as? [AnyObject], values.count == Self.attributes.count else {
            return node
        }
        func get(_ index: Int) -> AnyObject? {
            let value = values[index]
            if value is NSNull { return nil }
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError {
                return nil // attribute not supported by this element
            }
            return value
        }
        node.role = get(0) as? String ?? ""
        node.subrole = get(1) as? String ?? ""
        node.title = get(2) as? String ?? ""
        node.desc = get(3) as? String ?? ""
        node.placeholder = get(4) as? String ?? ""
        node.value = get(5)
        node.enabled = get(6) as? Bool ?? true
        node.focused = get(7) as? Bool ?? false
        node.selected = get(8) as? Bool ?? false
        node.children = get(9) as? [AXUIElement] ?? []
        if let origin = cgPoint(get(10)), let size = cgSize(get(11)) {
            node.frame = CGRect(origin: origin, size: size)
        }
        return node
    }

    private func id(for element: AXUIElement) -> Int {
        let key = Key(element: element)
        if let existing = ids[key] { return existing }
        let new = nextID
        nextID += 1
        ids[key] = new
        elements[new] = element
        return new
    }

    private func shortName(_ axName: String) -> String {
        (axName.hasPrefix("AX") ? String(axName.dropFirst(2)) : axName).lowercased()
    }

    private func clean(_ text: String, _ limit: Int) -> String {
        let oneLine = text
            .replacingOccurrences(of: "\n", with: " ⏎ ")
            .replacingOccurrences(of: "\"", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return oneLine.count > limit ? String(oneLine.prefix(limit)) + "…" : oneLine
    }

    /// Human-readable name of an element, for the HUD.
    func label(for id: Int) -> String {
        guard let element = elements[id] else { return "element \(id)" }
        for name in ["AXTitle", "AXDescription", "AXPlaceholderValue"] {
            if let text = axString(element, name), !text.isEmpty { return "“\(clean(text, 40))”" }
        }
        if let text = axAttr(element, "AXValue") as? String, !text.isEmpty { return "“\(clean(text, 40))”" }
        return shortName(axString(element, "AXRole") ?? "element")
    }

    /// Visible text of an element, unquoted, for the safety check. Nil when it has none.
    func text(for id: Int) -> String? {
        guard let element = elements[id] else { return nil }
        return plainText(element)
    }

    /// Visible text of whatever is at a screen point, for the safety check on coordinate clicks.
    func text(at point: CGPoint, _ target: Target) -> String? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(target.app, Float(point.x), Float(point.y), &hit) == .success,
              let hit else { return nil }
        return plainText(hit)
    }

    private func plainText(_ element: AXUIElement) -> String? {
        for candidate in [element] + Array(axChildren(element).prefix(4)) {
            for name in ["AXTitle", "AXDescription", "AXValue", "AXHelp"] {
                if let text = axAttr(candidate, name) as? String, !text.isEmpty { return text }
            }
        }
        return nil
    }

    private func isSecureField(_ element: AXUIElement) -> Bool {
        axString(element, "AXSubrole") == "AXSecureTextField"
    }

    // MARK: Tool dispatch

    /// Runs one tool call. Returns the result text and whether the UI may have changed.
    func execute(_ name: String, _ input: [String: Any], _ target: Target) -> (output: String, changed: Bool) {
        if aborted() { return ("Detached.", false) }
        if ["type_text", "key", "scroll"].contains(name), let problem = focusProblem() {
            return (problem, false)
        }
        if aborted() { return ("Detached.", false) }
        switch name {
        case "click":
            guard let id = int(input["id"]) else { return ("error: id is required", false) }
            return (click(id, double: input["double"] as? Bool ?? false), true)
        case "set_value":
            guard let id = int(input["id"]), let value = string(input["value"]) else {
                return ("error: id and value are required", false)
            }
            return (setValue(id, value), true)
        case "type_text":
            guard let text = string(input["text"]) else { return ("error: text is required", false) }
            if let focused = axElement(target.app, "AXFocusedUIElement"), isSecureField(focused) {
                return ("error: Midas does not type into password fields. Ask the user to enter it.", false)
            }
            return typeText(text) ? ("ok", true) : ("Detached.", true)
        case "key":
            guard let combo = string(input["combo"]) else { return ("error: combo is required", false) }
            return (key(combo), true)
        case "menu":
            let path = (input["path"] as? [String]) ?? []
            return (menu(path, target), true)
        case "move_window":
            return (moveWindow(input, target), false)
        case "scroll":
            let direction = string(input["direction"]) ?? "down"
            return (scroll(int(input["id"]), direction: direction, amount: int(input["amount"]) ?? 5, target), true)
        case "read":
            guard let id = int(input["id"]) else { return ("error: id is required", false) }
            return (read(id), false)
        case "look":
            return (snapshot(target), false)
        default:
            return ("error: unknown tool \(name)", false)
        }
    }

    private func int(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let double = value as? Double, double.isFinite, abs(double) < 1e9 { return Int(double) }
        if let string = value as? String { return Int(string) }
        return nil
    }

    private func double(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let string = value as? String { return Double(string) }
        return nil
    }

    private func string(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    private func unknown(_ id: Int) -> String {
        "error: no element with id \(id). Call look to get current ids."
    }

    // MARK: Actions

    /// Bring the target app and window to the front so synthetic keys and clicks land there.
    func activate(_ target: Target) {
        if aborted() { return }
        attach(target)
        bringForward(target)
    }

    /// Records which window this controller drives, without bringing it forward.
    func attach(_ target: Target) {
        targetPID = target.pid
        currentTarget = target
    }

    /// In auto-pilot mode, switches to the target app for an action that needs the keyboard or mouse,
    /// remembering which app the user was in. Does nothing for foreground commands.
    private func ensureFocus() {
        guard background, !focusBorrowed, let target = currentTarget else { return }
        focusBorrowed = true
        let front = NSWorkspace.shared.frontmostApplication
        borrowedFrom = (front?.processIdentifier == target.pid) ? nil : front
        bringForward(target)
    }

    /// Gives focus back to the app the user was in, if an action borrowed it.
    func returnFocus() {
        guard focusBorrowed else { return }
        focusBorrowed = false
        if let app = borrowedFrom {
            usleep(150_000) // let the last keystrokes land first
            app.activate(options: [])
        }
        borrowedFrom = nil
    }

    /// Synthetic keys, clicks and scrolls go to whichever app is in front, not to the target.
    /// Call before sending any: returns an error for the model when the target is not in front
    /// (the user moved on to another app, or a system dialog took over), so nothing lands there.
    private func focusProblem() -> String? {
        guard let target = currentTarget else { return nil }
        ensureFocus()
        // Midas's own dialogs (a typed answer) leave Midas in front; that is ours to undo.
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() {
            bringForward(target)
        }
        // Activation takes a moment to show up. An auto-pilot asks a second time: macOS can turn
        // down a request to come forward from an app that is itself in the background.
        for attempt in 0..<(background ? 16 : 10) {
            if aborted() { return "Detached." }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid { return nil }
            if background && attempt == 7 { bringForward(target) }
            usleep(50_000)
        }
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "another app"
        if background {
            // Nobody switched away on purpose here: Midas tried to borrow the keyboard and could not.
            return "error: could not bring \(target.appName) forward (\(front) stayed in front), so nothing "
                + "was sent. If an element id fits, use click or set_value on it, which need no keyboard "
                + "or mouse. Otherwise leave it for the next check."
        }
        return "error: \(target.appName) is no longer in front (\(front) is), so nothing was sent. "
            + "Do not retry. Stop and tell the user."
    }

    private func bringForward(_ target: Target) {
        if aborted() { return }
        NSRunningApplication(processIdentifier: target.pid)?.activate(options: [])
        axSet(target.app, "AXFrontmost", kCFBooleanTrue)
        AXUIElementPerformAction(target.window, "AXRaise" as CFString)
        axSet(target.window, "AXMain", kCFBooleanTrue)
        usleep(120_000)
    }

    private func click(_ id: Int, double: Bool) -> String {
        if aborted() { return "Detached." }
        guard let element = elements[id] else { return unknown(id) }
        if let stale = staleness(id, element) { return stale }
        if !double {
            switch AXUIElementPerformAction(element, "AXPress" as CFString) {
            case .success:
                return "ok"
            case .cannotComplete:
                // Typical when the press opened a modal dialog: the action happened, the reply timed out.
                return "ok (the app was slow to confirm)"
            default:
                break // element has no press action: fall through to a real click
            }
        }
        guard let frame = axFrame(element), frame.width > 0, frame.height > 0 else {
            return "error: element has no position (it may be gone)"
        }
        if let problem = focusProblem() { return problem }
        if aborted() { return "Detached." }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        if let problem = coveringProblem(at: point) { return problem }
        mouseClick(point, count: double ? 2 : 1)
        return "ok (mouse click)"
    }

    private func setValue(_ id: Int, _ value: String) -> String {
        if aborted() { return "Detached." }
        guard let element = elements[id] else { return unknown(id) }
        if let stale = staleness(id, element) { return stale }
        let role = axString(element, "AXRole") ?? ""
        let subrole = axString(element, "AXSubrole") ?? ""
        if subrole == "AXSecureTextField" {
            return "error: Midas does not fill password fields. Ask the user to enter it."
        }
        let current = axAttr(element, "AXValue")

        if Self.toggles.contains(role) || subrole == "AXSwitch" || subrole == "AXToggle" {
            let want = ["1", "true", "on", "yes", "checked"].contains(value.lowercased())
            let isOn = (current as? NSNumber)?.boolValue ?? false
            if want == isOn { return "ok (already \(want ? "checked" : "unchecked"))" }
            return click(id, double: false)
        }

        if current is NSNumber, let number = Double(value) {
            return axSet(element, "AXValue", NSNumber(value: number)) ? "ok" : "error: value is not settable"
        }

        if aborted() { return "Detached." }
        axSet(element, "AXFocused", kCFBooleanTrue)
        if axSet(element, "AXValue", value as CFString),
           let now = axAttr(element, "AXValue") as? String, now == value {
            return "ok"
        }

        // Fallback: focus with a click, select all, type over it.
        if let problem = focusProblem() { return problem }
        if aborted() { return "Detached." }
        if (axAttr(element, "AXFocused") as? Bool) != true, let frame = axFrame(element) {
            let point = CGPoint(x: frame.midX, y: frame.midY)
            if let problem = coveringProblem(at: point) { return problem }
            mouseClick(point, count: 1)
            usleep(80_000)
        }
        tap(0, .maskCommand) // cmd+A
        usleep(60_000)
        return typeText(value) ? "ok (typed)" : "Detached."
    }

    /// False when a local-agent stop landed before every character was sent.
    /// An empty string still checks for a stop: clearing a field is a finished edit only if nothing cancelled it.
    @discardableResult
    private func typeText(_ text: String) -> Bool {
        if aborted() { return false }
        let source = CGEventSource(stateID: .hidSystemState)
        for character in text {
            if aborted() { return false }
            if character == "\n" { tap(36, []); continue }
            if character == "\t" { tap(48, []); continue }
            let units = Array(String(character).utf16)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                event?.flags = []
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event?.post(tap: .cghidEventTap)
            }
            usleep(4_000)
        }
        return true
    }

    private func key(_ combo: String) -> String {
        var flags: CGEventFlags = []
        var code: CGKeyCode?
        for raw in combo.lowercased().split(separator: "+") {
            let part = raw.trimmingCharacters(in: .whitespaces)
            switch part {
            case "cmd", "command", "⌘": flags.insert(.maskCommand)
            case "shift", "⇧": flags.insert(.maskShift)
            case "opt", "option", "alt", "⌥": flags.insert(.maskAlternate)
            case "ctrl", "control", "⌃": flags.insert(.maskControl)
            case "fn": flags.insert(.maskSecondaryFn)
            default:
                guard let found = Self.keyCodes[part] else { return "error: unknown key \"\(part)\"" }
                code = found
            }
        }
        guard let code else { return "error: combo has no key" }
        if aborted() { return "Detached." }
        tap(code, flags)
        return "ok"
    }

    private func tap(_ code: CGKeyCode, _ flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            event?.flags = flags
            if code == 53, flags.isEmpty, let pid = targetPID {
                // A bare Esc sent system-wide would be swallowed by Midas's own "stop" hotkey
                // and cancel the run, so deliver it straight to the target app.
                event?.postToPid(pid)
            } else {
                event?.post(tap: .cghidEventTap)
            }
            usleep(10_000)
        }
    }

    /// Real click at a point, then put the user's cursor back where it was.
    private func mouseClick(_ point: CGPoint, count: Int) {
        let home = WindowPicker.cursor()
        let source = CGEventSource(stateID: .hidSystemState)
        let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                           mouseCursorPosition: point, mouseButton: .left)
        move?.post(tap: .cghidEventTap)
        usleep(20_000)
        for click in 1...count {
            for type in [CGEventType.leftMouseDown, CGEventType.leftMouseUp] {
                let event = CGEvent(mouseEventSource: source, mouseType: type,
                                    mouseCursorPosition: point, mouseButton: .left)
                event?.setIntegerValueField(.mouseEventClickState, value: Int64(click))
                event?.flags = []
                event?.post(tap: .cghidEventTap)
                usleep(15_000)
            }
        }
        usleep(40_000)
        CGWarpMouseCursorPosition(home)
    }

    /// Real click at a screen point, used for coordinate clicks from a screenshot.
    func clickPoint(_ point: CGPoint, double: Bool) -> String {
        if aborted() { return "Detached." }
        if let problem = focusProblem() { return problem }
        if aborted() { return "Detached." }
        if let problem = coveringProblem(at: point) { return problem }
        mouseClick(point, count: double ? 2 : 1)
        return "ok"
    }

    /// HID clicks go to whatever is drawn on top. Local-agent clicks must land on the attached
    /// window, or on a sheet, popover, or menu that belongs to it.
    private func coveringProblem(at point: CGPoint) -> String? {
        guard shouldAbort != nil, let target = currentTarget else { return nil }
        guard WindowCatalog.clickReaches(target, at: point) else {
            return "error: something is covering that point, so the click would not land on the attached window."
        }
        return nil
    }

    func scroll(_ id: Int?, direction: String, amount: Int, _ target: Target) -> String {
        let windowFrame = axFrame(target.window) ?? target.frame
        var point = CGPoint(x: windowFrame.midX, y: windowFrame.midY)
        if let id {
            guard let element = elements[id] else { return unknown(id) }
            if let frame = axFrame(element), frame.width > 0 { point = CGPoint(x: frame.midX, y: frame.midY) }
        }
        let lines = Int32(max(1, min(amount, 50)))
        var vertical: Int32 = 0
        var horizontal: Int32 = 0
        switch direction.lowercased() {
        case "up": vertical = lines
        case "down": vertical = -lines
        case "left": horizontal = lines
        case "right": horizontal = -lines
        default: return "error: direction must be up, down, left or right"
        }
        if aborted() { return "Detached." }
        // Scroll events go to whatever is under the cursor, so hop there and back.
        let home = WindowPicker.cursor()
        CGWarpMouseCursorPosition(point)
        usleep(30_000)
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
                            wheel1: vertical, wheel2: horizontal, wheel3: 0)
        event?.post(tap: .cghidEventTap)
        usleep(120_000)
        CGWarpMouseCursorPosition(home)
        return "ok"
    }

    private func moveWindow(_ input: [String: Any], _ target: Target) -> String {
        if aborted() { return "Detached." }
        guard var frame = axFrame(target.window) else { return "error: window not found" }
        if let x = double(input["x"]) { frame.origin.x = x }
        if let y = double(input["y"]) { frame.origin.y = y }
        if let width = double(input["width"]) { frame.size.width = width }
        if let height = double(input["height"]) { frame.size.height = height }

        let now = setFrame(frame, target)
        return "ok: window is now at x=\(Int(now.minX)) y=\(Int(now.minY)) width=\(Int(now.width)) height=\(Int(now.height))"
    }

    /// Moves and resizes the window, and returns where it actually ended up.
    @discardableResult
    func setFrame(_ frame: CGRect, _ target: Target) -> CGRect {
        if boosted {
            // AXEnhancedUserInterface makes programmatic resizes animate and land wrong.
            axSet(target.app, "AXEnhancedUserInterface", kCFBooleanFalse)
            boosted = false
        }
        var origin = frame.origin
        var size = frame.size
        // Position, size, position: the size can be clamped by where the window was.
        if let value = AXValueCreate(.cgPoint, &origin) { axSet(target.window, "AXPosition", value) }
        if let value = AXValueCreate(.cgSize, &size) { axSet(target.window, "AXSize", value) }
        if let value = AXValueCreate(.cgPoint, &origin) { axSet(target.window, "AXPosition", value) }
        usleep(150_000)
        return axFrame(target.window) ?? frame
    }

    private func read(_ id: Int) -> String {
        guard let element = elements[id] else { return unknown(id) }
        if let text = axAttr(element, "AXValue") as? String, !text.isEmpty {
            return String(text.prefix(6000))
        }
        var parts: [String] = []
        var nodes = 1500
        var characters = 0
        collectText(element, into: &parts, nodes: &nodes, characters: &characters)
        let text = parts.joined(separator: "\n")
        return text.isEmpty ? "(no text)" : String(text.prefix(6000))
    }

    private func collectText(_ element: AXUIElement, into parts: inout [String],
                             nodes: inout Int, characters: inout Int) {
        guard nodes > 0, characters < 6000 else { return }
        nodes -= 1
        let node = fetch(element)
        var text = (node.value as? String) ?? ""
        if text.isEmpty { text = node.title.isEmpty ? node.desc : node.title }
        if !text.isEmpty, parts.last != text {
            parts.append(text)
            characters += text.count
        }
        for child in node.children {
            collectText(child, into: &parts, nodes: &nodes, characters: &characters)
        }
    }

    // MARK: Menu bar

    private func menuBarItems(_ target: Target) -> [AXUIElement] {
        guard let bar = axElement(target.app, "AXMenuBar") else { return [] }
        return axChildren(bar)
    }

    private struct MenuLookup {
        var item: AXUIElement?
        /// Items of the submenu the path ended on (empty when it ended on a command).
        var submenu: [AXUIElement] = []
        var error: String?
    }

    /// Walks the menu bar along a path of titles. Titles must match exactly (ignoring case and "…"),
    /// so the model cannot reach a risky item through an abbreviated name.
    private func locateMenuItem(_ path: [String], _ target: Target) -> MenuLookup {
        guard !path.isEmpty else { return MenuLookup(error: "error: path is empty") }
        func normalize(_ title: String?) -> String {
            (title ?? "").lowercased()
                .replacingOccurrences(of: "…", with: "")
                .replacingOccurrences(of: "...", with: "")
                .trimmingCharacters(in: .whitespaces)
        }
        var level = menuBarItems(target)
        guard !level.isEmpty else { return MenuLookup(error: "error: this app has no accessible menu bar") }
        var found: AXUIElement?
        for name in path {
            let wanted = normalize(name)
            guard let match = level.first(where: { normalize(axString($0, "AXTitle")) == wanted }) else {
                return MenuLookup(error: "error: no menu item \"\(name)\". Items here: \(menuTitles(level))")
            }
            found = match
            // A menu-bar item or menu item holds its submenu as a single AXMenu child.
            level = axChildren(match).first.map { axChildren($0) } ?? []
        }
        return MenuLookup(item: found, submenu: level)
    }

    private func menuTitles(_ items: [AXUIElement]) -> String {
        items.compactMap { axString($0, "AXTitle") }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// The real title of the menu item a path leads to, for the safety check.
    func menuTitle(_ path: [String], _ target: Target) -> String? {
        guard let item = locateMenuItem(path, target).item else { return nil }
        return axString(item, "AXTitle")
    }

    /// Picks a menu item by its path of titles, e.g. ["File", "Export As", "PDF…"].
    /// A path that ends on a submenu lists that submenu instead.
    private func menu(_ path: [String], _ target: Target) -> String {
        let lookup = locateMenuItem(path, target)
        if let error = lookup.error { return error }
        guard let item = lookup.item else { return "error: path is empty" }
        if !lookup.submenu.isEmpty {
            return "\"\(path.last ?? "")\" is a submenu. Items: \(menuTitles(lookup.submenu))"
        }
        if (axAttr(item, "AXEnabled") as? Bool) == false {
            return "error: that menu item is disabled right now"
        }
        if aborted() { return "Detached." }
        switch AXUIElementPerformAction(item, "AXPress" as CFString) {
        case .success, .cannotComplete: return "ok"
        case let err: return "error: could not press menu item (AXError \(err.rawValue))"
        }
    }

    // MARK: Key codes (ANSI layout)

    private static let keyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
        "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21,
        "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31,
        "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42,
        ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
        "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51,
        "escape": 53, "esc": 53, "forwarddelete": 117,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97,
        "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    ]

    private func aborted() -> Bool { shouldAbort?() == true }
}
