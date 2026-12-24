import AppKit
import ApplicationServices

/// One attached window that a local agent can observe and act on.
/// Element ids belong to this runtime alone, so a spoken command never shares them.
final class WindowRuntime: @unchecked Sendable {
    struct Outcome: Sendable {
        var text: String
        var isError = false
        var imageJPEGBase64: String?
    }

    /// Guards `target`, `shot` and `generation` only. Never held across accessibility work.
    private let lock = NSLock()
    /// Serializes `AXController`, which is not safe to use from two threads at once.
    private let axQueue = DispatchQueue(label: "app.midas.window-runtime")
    private let ax = AXController()
    private var target: Target?
    private var shot: Capture.Shot?
    private var generation = 0

    var attached: Target? {
        withState { target }
    }

    func listWindows() -> Outcome {
        let rows = WindowCatalog.onScreen().map { window -> String in
            let title = window.title.isEmpty ? "(untitled)" : window.title
            return "window_id=\(window.windowID) app=\(window.appName) title=\"\(title)\" "
                + "x=\(Int(window.frame.minX)) y=\(Int(window.frame.minY)) "
                + "width=\(Int(window.frame.width)) height=\(Int(window.frame.height))"
        }
        if rows.isEmpty { return Outcome(text: "No attachable windows.") }
        return Outcome(text: rows.joined(separator: "\n"))
    }

    func describeWindowUnderCursor() -> Outcome {
        if let problem = accessibilityProblem() { return problem }
        guard let found = WindowPicker.underCursor(reusing: nil) else {
            return Outcome(text: "No window under the pointer.", isError: true)
        }
        if Safety.isExcluded(found) {
            return Outcome(text: "Midas is turned off for \(found.appName).", isError: true)
        }
        return Outcome(text: describe(found))
    }

    func attach(windowID: CGWindowID?, underCursor: Bool) -> Outcome {
        if let problem = accessibilityProblem() { return problem }
        let found: Target?
        if underCursor {
            found = WindowPicker.underCursor(reusing: nil)
        } else if let windowID {
            found = WindowCatalog.target(windowID: windowID)
        } else {
            found = nil
        }
        guard let found else {
            return Outcome(text: "Could not find that window.", isError: true)
        }
        if Safety.isExcluded(found) {
            return Outcome(text: "Midas is turned off for \(found.appName).", isError: true)
        }
        let session = withState { () -> Int in
            generation += 1
            target = found
            shot = nil
            return generation
        }
        let outline = onAX { () -> String in
            ax.reset()
            ax.attach(found)
            return ax.snapshot(found)
        }
        guard isCurrent(session, windowID: found.windowID) else {
            return Outcome(text: "Detached.", isError: true)
        }
        return Outcome(text: "Attached.\n" + describe(found) + "\n\n" + outline)
    }

    func detach() -> Outcome {
        withState {
            generation += 1
            target = nil
            shot = nil
        }
        // Reset after any in-flight accessibility call. The caller does not wait.
        axQueue.async { self.ax.reset() }
        return Outcome(text: "Detached.")
    }

    /// Nil when `click_at` lands inside the latest screenshot and the attached window.
    func clickAtProblem(_ input: [String: Any]) -> Outcome? {
        let state = withState { (target, shot, generation) }
        guard let target = state.0 else {
            return Outcome(text: "Attach a window first.", isError: true)
        }
        guard let point = screenPoint(input, shot: state.1) else {
            return Outcome(text: "Call screenshot first, then pass x and y inside that image.", isError: true)
        }
        let frame = onAX { axFrame(target.window) ?? target.frame }
        guard isCurrent(state.2, windowID: target.windowID) else {
            return Outcome(text: "Detached.", isError: true)
        }
        guard frame.contains(point) else {
            return Outcome(text: "click_at must stay inside the attached window.", isError: true)
        }
        return nil
    }

    func risk(for name: String, input: [String: Any]) -> Safety.Risk? {
        let state = withState { (target, shot, generation) }
        guard let target = state.0 else { return nil }
        let point = name == "click_at" ? screenPoint(input, shot: state.1) : nil
        let label: String? = onAX {
            if name == "click", let id = int(input["id"]) {
                return ax.text(for: id)
            }
            if name == "click_at", let point {
                return ax.text(at: point, target)
            }
            if name == "menu" {
                return ax.menuTitle(WindowMCP.stringList(input["path"]), target)
            }
            return nil
        }
        guard isCurrent(state.2, windowID: target.windowID) else { return nil }
        // Local agents always ask, even if spoken commands have confirmation turned off.
        return SafetyRules.evaluate(
            tool: name, input: input, label: label,
            appName: target.appName, bundleID: target.bundleID, grants: Config.grants
        )
    }

    func perform(_ name: String, input: [String: Any]) async -> Outcome {
        if let problem = accessibilityProblem() { return problem }
        if name == "screenshot" {
            let state = withState { (target, generation) }
            guard let target = state.0 else {
                return Outcome(text: "Attach a window first.", isError: true)
            }
            if Safety.isExcluded(target) {
                _ = detach()
                return Outcome(text: "Midas is turned off for \(target.appName).", isError: true)
            }
            do {
                let fresh = try await Capture.window(target)
                return storeShot(fresh, for: target, generation: state.1)
            } catch {
                return Outcome(text: error.localizedDescription, isError: true)
            }
        }
        let acted = act(name, input: input)
        if let output = acted.output, let target = acted.target, let session = acted.generation {
            return await finishAct(output, target: target, generation: session)
        }
        return acted.outcome
    }

    /// Synchronous accessibility work. The state lock is not held while this runs.
    private func act(_ name: String, input: [String: Any]) -> (outcome: Outcome, output: String?, target: Target?, generation: Int?) {
        let state = withState { (target, shot, generation) }
        guard let target = state.0 else {
            return (Outcome(text: "Attach a window first.", isError: true), nil, nil, nil)
        }
        return onAX {
            ax.shouldAbort = { [weak self] in
                guard let self else { return true }
                return !self.isCurrent(state.2, windowID: target.windowID)
            }
            defer { ax.shouldAbort = nil }
            guard isCurrent(state.2, windowID: target.windowID) else {
                return (Outcome(text: "Detached.", isError: true), nil, nil, nil)
            }
            if Safety.isExcluded(target) {
                clearOnAXQueue()
                return (Outcome(text: "Midas is turned off for \(target.appName).", isError: true), nil, nil, nil)
            }
            if axFrame(target.window) == nil {
                clearOnAXQueue()
                return (Outcome(text: "The attached window is gone.", isError: true), nil, nil, nil)
            }
            let input = normalized(input)
            switch name {
            case "look":
                let outline = ax.snapshot(target)
                // A finished look is not handed back after Stop: those element ids belong to a closed session.
                guard isCurrent(state.2, windowID: target.windowID) else {
                    return (Outcome(text: "Detached.", isError: true), nil, nil, nil)
                }
                return (Outcome(text: outline), nil, nil, nil)
            case "read":
                let result = ax.execute("read", input, target)
                // `read` returns the element's own text, which may itself be "Detached."
                guard isCurrent(state.2, windowID: target.windowID) else {
                    return (Outcome(text: "Detached.", isError: true), nil, nil, nil)
                }
                return (Outcome(text: result.output, isError: result.output.hasPrefix("error:")), nil, nil, nil)
            case "click_at":
                guard let point = screenPoint(input, shot: state.1) else {
                    return (Outcome(text: "Call screenshot first, then pass x and y inside that image.", isError: true), nil, nil, nil)
                }
                let frame = axFrame(target.window) ?? target.frame
                guard frame.contains(point) else {
                    return (Outcome(text: "click_at must stay inside the attached window.", isError: true), nil, nil, nil)
                }
                guard isCurrent(state.2, windowID: target.windowID) else {
                    return (Outcome(text: "Detached.", isError: true), nil, nil, nil)
                }
                ax.activate(target)
                guard isCurrent(state.2, windowID: target.windowID) else {
                    return (Outcome(text: "Detached.", isError: true), nil, nil, nil)
                }
                let live = axFrame(target.window) ?? target.frame
                guard live.contains(point), WindowCatalog.clickReaches(target, at: point) else {
                    return (Outcome(text: "Something is covering that point, so the click would not land on the attached window.", isError: true), nil, nil, nil)
                }
                let output = ax.clickPoint(point, double: WindowMCP.boolValue(input["double"]))
                // A click that already landed stays a success, even if Stop arrived just after.
                if output == "Detached." {
                    return (Outcome(text: "Detached.", isError: true), nil, nil, nil)
                }
                return (Outcome(text: output), output, target, state.2)
            default:
                guard isCurrent(state.2, windowID: target.windowID) else {
                    return (Outcome(text: "Detached.", isError: true), nil, nil, nil)
                }
                ax.activate(target)
                guard isCurrent(state.2, windowID: target.windowID) else {
                    return (Outcome(text: "Detached.", isError: true), nil, nil, nil)
                }
                let result = ax.execute(name, input, target)
                if result.output == "Detached." {
                    return (Outcome(text: "Detached.", isError: true), nil, nil, nil)
                }
                return (Outcome(text: result.output), result.output, target, state.2)
            }
        }
    }

    private func storeShot(_ fresh: Capture.Shot, for target: Target, generation session: Int) -> Outcome {
        withState {
            guard generation == session, self.target?.windowID == target.windowID else {
                return Outcome(text: "Detached.", isError: true)
            }
            shot = fresh
            let note = "Screenshot of the attached window, \(fresh.width)x\(fresh.height) pixels. "
                + "For click_at, give coordinates in this image."
            return Outcome(text: note, imageJPEGBase64: fresh.jpegBase64)
        }
    }

    private func finishAct(_ output: String, target: Target, generation session: Int) async -> Outcome {
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard isCurrent(session, windowID: target.windowID) else {
            return Outcome(text: output, isError: output.hasPrefix("error:"))
        }
        let changes = onAX { ax.changes(target) }
        guard isCurrent(session, windowID: target.windowID) else {
            return Outcome(text: output, isError: output.hasPrefix("error:"))
        }
        return Outcome(text: output + "\n" + changes, isError: output.hasPrefix("error:"))
    }

    private func onAX<T>(_ body: () -> T) -> T {
        axQueue.sync(execute: body)
    }

    private func withState<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func isCurrent(_ session: Int, windowID: CGWindowID) -> Bool {
        withState { generation == session && target?.windowID == windowID }
    }

    /// Caller is already on `axQueue`.
    private func clearOnAXQueue() {
        withState {
            generation += 1
            target = nil
            shot = nil
        }
        ax.reset()
    }

    private func describe(_ target: Target) -> String {
        let title = axString(target.window, "AXTitle") ?? ""
        let frame = axFrame(target.window) ?? target.frame
        return "window_id=\(target.windowID) app=\(target.appName) title=\"\(title)\" "
            + "x=\(Int(frame.minX)) y=\(Int(frame.minY)) width=\(Int(frame.width)) height=\(Int(frame.height))"
    }

    private func screenPoint(_ input: [String: Any], shot: Capture.Shot?) -> CGPoint? {
        guard let shot, let x = number(input["x"]), let y = number(input["y"]), shot.scale > 0,
              WindowMCP.screenshotContains(x: x, y: y, width: shot.width, height: shot.height) else {
            return nil
        }
        return CGPoint(x: shot.frame.minX + CGFloat(x) / shot.scale,
                       y: shot.frame.minY + CGFloat(y) / shot.scale)
    }

    private func accessibilityProblem() -> Outcome? {
        guard AXIsProcessTrusted() else {
            return Outcome(
                text: "Midas needs Accessibility permission. Open Midas Setup and grant it.",
                isError: true
            )
        }
        return nil
    }

    private func int(_ value: Any?) -> Int? { WindowMCP.intValue(value) }

    private func number(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
    }

    /// JSON-RPC arguments arrive as NSNumber, NSArray and similar; the accessibility tools
    /// expect Swift Int, Bool and [String].
    private func normalized(_ input: [String: Any]) -> [String: Any] {
        var clean = input
        if let id = WindowMCP.intValue(input["id"]) { clean["id"] = id }
        if input["double"] != nil { clean["double"] = WindowMCP.boolValue(input["double"]) }
        if input["path"] != nil { clean["path"] = WindowMCP.stringList(input["path"]) }
        if let amount = WindowMCP.intValue(input["amount"]) { clean["amount"] = amount }
        return clean
    }
}

/// On-screen windows a local agent may name. Midas itself and tiny chrome are left out.
enum WindowCatalog {
    struct Row {
        let windowID: CGWindowID
        let appName: String
        let title: String
        let frame: CGRect
        let pid: pid_t
    }

    static func onScreen() -> [Row] {
        let me = getpid()
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var rows: [Row] = []
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != me,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.width > 40, bounds.height > 40 else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha < 0.05 { continue }
            let windowID = CGWindowID((info[kCGWindowNumber as String] as? Int) ?? 0)
            let appName = (info[kCGWindowOwnerName as String] as? String) ?? "App"
            let title = (info[kCGWindowName as String] as? String) ?? ""
            let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
            if SafetyRules.isExcluded(appName: appName, bundleID: bundle, excludedEntries: Config.excludedApps) {
                continue
            }
            rows.append(Row(windowID: windowID, appName: appName, title: title, frame: bounds, pid: pid))
        }
        return rows
    }

    static func target(windowID: CGWindowID) -> Target? {
        guard let row = onScreen().first(where: { $0.windowID == windowID }) else { return nil }
        return WindowPicker.exactTarget(pid: row.pid, bounds: row.frame, windowID: row.windowID)
    }

    /// True when a click at `point` would land on the attached window, or on a sheet, popover,
    /// or menu that belongs to it.
    ///
    /// Accessibility hit-testing is the source of truth: it ignores the cursor, the Dock's
    /// full-display window, and click-through chrome, and a sheet or popover walks up to the
    /// window that owns it. A menu-bar menu belongs to the app rather than the window, so the
    /// attached app's menu bar is allowed too. Any other menu is allowed only when its parent
    /// chain reaches the attached window. The window server is only a fallback, and there
    /// those click-through surfaces are skipped while a Midas window that accepts clicks still
    /// blocks, but only when that Midas window is actually in front.
    static func clickReaches(_ target: Target, at point: CGPoint) -> Bool {
        // The notch accepts clicks. A Midas window that is open but behind the target does not.
        if midasClickWindowInFront(at: point) { return false }
        if let hit = accessibilityElement(at: point) {
            var pid: pid_t = 0
            guard AXUIElementGetPid(hit, &pid) == .success, pid == target.pid else { return false }
            return belongs(hit, to: target.window)
        }
        return windowServerClickReaches(target, at: point)
    }

    private static func accessibilityElement(at point: CGPoint) -> AXUIElement? {
        var hit: AXUIElement?
        let error = AXUIElementCopyElementAtPosition(
            AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit
        )
        guard error == .success else { return nil }
        return hit
    }

    /// Sheets, popovers, and context menus lead back to the window they belong to. A menu-bar
    /// menu leads to the app instead, and still belongs to the attached app. A menu popped up
    /// with no view also leads to the app, and can come from another window, so it is refused
    /// unless the chain reaches the attached window. Another window of the same app does not
    /// belong. The walk follows the parent chain rather than a fixed depth: web and Electron
    /// trees can be deeper than the outline Midas shows.
    private static func belongs(_ element: AXUIElement, to window: AXUIElement) -> Bool {
        var current: AXUIElement? = element
        var seen: [AXUIElement] = []
        var sawMenuBar = false
        var sawOtherWindow = false
        while let element = current, seen.count < 500 {
            if CFEqual(element, window) { return true }
            if seen.contains(where: { CFEqual($0, element) }) { return false }
            seen.append(element)
            let role = axString(element, "AXRole") ?? ""
            if role == "AXWindow" { sawOtherWindow = true }
            if role == "AXMenuBar" || role == "AXMenuBarItem" { sawMenuBar = true }
            current = axElement(element, "AXParent")
        }
        return sawMenuBar && !sawOtherWindow
    }

    private static func windowServerClickReaches(_ target: Target, at point: CGPoint) -> Bool {
        if midasClickWindowInFront(at: point) { return false }
        let me = getpid()
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        for info in list {
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.width > 1, bounds.height > 1, bounds.contains(point) else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha < 0.05 { continue }
            if isClickThroughSurface(info, bounds: bounds) { continue }
            // Click-through Midas chrome is not in front for clicking. A Midas window that
            // accepts clicks was already refused above.
            if pid == me { continue }
            let windowID = CGWindowID((info[kCGWindowNumber as String] as? Int) ?? 0)
            return windowID == target.windowID
        }
        return false
    }

    /// The cursor, desktop layers, and a non-normal window stretched across a display do not
    /// take an ordinary click. On current macOS the Dock owns one of those full-display windows.
    private static func isClickThroughSurface(_ info: [String: Any], bounds: CGRect) -> Bool {
        let layer = info[kCGWindowLayer as String] as? Int ?? 0
        if layer < 0 || layer >= 1000 { return true }
        return layer != 0 && coversDisplay(bounds)
    }

    private static func coversDisplay(_ bounds: CGRect) -> Bool {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return false }
        return ids.prefix(Int(count)).contains { display in
            let frame = CGDisplayBounds(display)
            let sameSize = abs(bounds.width - frame.width) < 2 && abs(bounds.height - frame.height) < 2
            return bounds.contains(frame) || (sameSize && bounds.intersects(frame))
        }
    }

    /// True when the frontmost window that would take a click at `point` is a Midas window
    /// that accepts mouse events, such as the notch. A Settings or Setup window behind the
    /// attached window does not count.
    private static func midasClickWindowInFront(at point: CGPoint) -> Bool {
        let blocking = midasWindowsThatAcceptClicks()
        guard !blocking.isEmpty else { return false }
        let me = getpid()
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        for info in list {
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.width > 1, bounds.height > 1, bounds.contains(point) else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha < 0.05 { continue }
            if isClickThroughSurface(info, bounds: bounds) { continue }
            let windowID = CGWindowID((info[kCGWindowNumber as String] as? Int) ?? 0)
            if pid == me { return blocking.contains(windowID) }
            return false
        }
        return false
    }

    /// Window numbers of visible Midas windows that take mouse events. Click-through frames are left out.
    private static func midasWindowsThatAcceptClicks() -> Set<CGWindowID> {
        let read = {
            Set(NSApp.windows.compactMap { window -> CGWindowID? in
                guard window.isVisible, window.alphaValue > 0.05, !window.ignoresMouseEvents,
                      window.windowNumber > 0 else { return nil }
                return CGWindowID(window.windowNumber)
            })
        }
        if Thread.isMainThread { return read() }
        return DispatchQueue.main.sync(execute: read)
    }
}
