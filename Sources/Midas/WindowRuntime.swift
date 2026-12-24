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

    private let lock = NSLock()
    private let ax = AXController()
    private var target: Target?
    private var shot: Capture.Shot?

    var attached: Target? {
        lock.lock()
        defer { lock.unlock() }
        return target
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
        lock.lock()
        ax.reset()
        shot = nil
        target = found
        ax.attach(found)
        let outline = ax.snapshot(found)
        lock.unlock()
        return Outcome(text: "Attached.\n" + describe(found) + "\n\n" + outline)
    }

    func detach() -> Outcome {
        lock.lock()
        target = nil
        shot = nil
        ax.reset()
        lock.unlock()
        return Outcome(text: "Detached.")
    }

    /// Nil when `click_at` lands inside the latest screenshot and the attached window.
    func clickAtProblem(_ input: [String: Any]) -> Outcome? {
        lock.lock()
        defer { lock.unlock() }
        guard let target else {
            return Outcome(text: "Attach a window first.", isError: true)
        }
        guard let point = screenPointLocked(input) else {
            return Outcome(text: "Call screenshot first, then pass x and y inside that image.", isError: true)
        }
        let frame = axFrame(target.window) ?? target.frame
        guard frame.contains(point) else {
            return Outcome(text: "click_at must stay inside the attached window.", isError: true)
        }
        return nil
    }

    func risk(for name: String, input: [String: Any]) -> Safety.Risk? {
        lock.lock()
        defer { lock.unlock() }
        guard let target else { return nil }
        var label: String?
        if name == "click", let id = int(input["id"]) {
            label = ax.text(for: id)
        } else if name == "click_at", let point = screenPointLocked(input) {
            label = ax.text(at: point, target)
        } else if name == "menu" {
            label = ax.menuTitle(WindowMCP.stringList(input["path"]), target)
        }
        // Local agents always ask, even if spoken commands have confirmation turned off.
        return SafetyRules.evaluate(
            tool: name, input: input, label: label,
            appName: target.appName, bundleID: target.bundleID, grants: Config.grants
        )
    }

    func perform(_ name: String, input: [String: Any]) async -> Outcome {
        if let problem = accessibilityProblem() { return problem }
        if name == "screenshot" {
            guard let target = attached else {
                return Outcome(text: "Attach a window first.", isError: true)
            }
            if Safety.isExcluded(target) {
                _ = detach()
                return Outcome(text: "Midas is turned off for \(target.appName).", isError: true)
            }
            do {
                let fresh = try await Capture.window(target)
                return storeShot(fresh, for: target)
            } catch {
                return Outcome(text: error.localizedDescription, isError: true)
            }
        }
        let acted = act(name, input: input)
        if let output = acted.output, let target = acted.target {
            return await finishAct(output, target: target)
        }
        return acted.outcome
    }

    /// Synchronous accessibility work. Kept out of `perform` so the lock is not taken from an async context.
    private func act(_ name: String, input: [String: Any]) -> (outcome: Outcome, output: String?, target: Target?) {
        withLock {
            guard let target else {
                return (Outcome(text: "Attach a window first.", isError: true), nil, nil)
            }
            if Safety.isExcluded(target) {
                targetClearLocked()
                return (Outcome(text: "Midas is turned off for \(target.appName).", isError: true), nil, nil)
            }
            if axFrame(target.window) == nil {
                targetClearLocked()
                return (Outcome(text: "The attached window is gone.", isError: true), nil, nil)
            }
            let input = normalized(input)
            switch name {
            case "look":
                return (Outcome(text: ax.snapshot(target)), nil, nil)
            case "read":
                let result = ax.execute("read", input, target)
                return (Outcome(text: result.output, isError: result.output.hasPrefix("error:")), nil, nil)
            case "click_at":
                guard let point = screenPointLocked(input) else {
                    return (Outcome(text: "Call screenshot first, then pass x and y inside that image.", isError: true), nil, nil)
                }
                let frame = axFrame(target.window) ?? target.frame
                guard frame.contains(point) else {
                    return (Outcome(text: "click_at must stay inside the attached window.", isError: true), nil, nil)
                }
                ax.activate(target)
                let output = ax.clickPoint(point, double: WindowMCP.boolValue(input["double"]))
                return (Outcome(text: output), output, target)
            default:
                ax.activate(target)
                let result = ax.execute(name, input, target)
                return (Outcome(text: result.output), result.output, target)
            }
        }
    }

    private func storeShot(_ fresh: Capture.Shot, for target: Target) -> Outcome {
        withLock {
            guard self.target?.windowID == target.windowID else {
                return Outcome(text: "The attached window is gone.", isError: true)
            }
            shot = fresh
            let note = "Screenshot of the attached window, \(fresh.width)x\(fresh.height) pixels. "
                + "For click_at, give coordinates in this image."
            return Outcome(text: note, imageJPEGBase64: fresh.jpegBase64)
        }
    }

    private func finishAct(_ output: String, target: Target) async -> Outcome {
        try? await Task.sleep(nanoseconds: 350_000_000)
        let changes = withLock { ax.changes(target) }
        return Outcome(text: output + "\n" + changes, isError: output.hasPrefix("error:"))
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func targetClearLocked() {
        target = nil
        shot = nil
        ax.reset()
    }

    private func describe(_ target: Target) -> String {
        let title = axString(target.window, "AXTitle") ?? ""
        let frame = axFrame(target.window) ?? target.frame
        return "window_id=\(target.windowID) app=\(target.appName) title=\"\(title)\" "
            + "x=\(Int(frame.minX)) y=\(Int(frame.minY)) width=\(Int(frame.width)) height=\(Int(frame.height))"
    }

    /// Caller holds `lock`.
    private func screenPointLocked(_ input: [String: Any]) -> CGPoint? {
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
}
