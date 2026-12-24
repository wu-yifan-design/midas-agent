import AppKit
import ApplicationServices
import Carbon

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private enum State { case idle, listening, working }

    private var state = State.idle
    private var statusItem: NSStatusItem!
    private var overlay: Overlay!
    private var setup: SetupWindow!
    private var settings: SettingsWindow!
    private let speech = SpeechListener()
    private let ax = AXController()
    private var hotKeys: [HotKey] = []
    private var escapeKey: HotKey?

    // The prompt layer: one question at a time, answered by click, key or voice.
    private enum PromptReply { case button(Int), spoken(String), dismissed }
    private struct PendingPrompt {
        let buttons: [String]
        /// For a question, the plain choices behind the numbered buttons.
        let options: [String]
        let isPermission: Bool
        /// Raised by an auto-pilot while the user may be elsewhere: answered by click only.
        let fromAutopilot: Bool
        /// Raised by a local agent. Also click-only, and the user command still comes first.
        let fromLocalAgent: Bool
        let continuation: CheckedContinuation<PromptReply, Never>
    }
    private var prompt: PromptPanel!
    private var promptKeys: [HotKey] = []
    private var pending: PendingPrompt?
    private var answering = false

    private var notch: WindowNotch!
    /// Keeps the gold frame and the notch on the target window while a command runs.
    private var follower: Timer?
    private var followed = CGRect.zero
    private var autopilots: AutopilotManager!
    /// Words seen in each app's windows, fed to speech recognition as hints. Keyed by process id.
    private var hintCache: [pid_t: [String]] = [:]
    private var tracker: Timer?
    private var target: Target?
    private var run: Task<Void, Never>?
    private var recent: [String] = []

    // One conversation per window, kept for a few minutes so follow-ups continue where they left off.
    private struct Conversation {
        let window: AXUIElement
        let agent: Agent
        var lastUsed: Date
    }
    private var conversations: [Conversation] = []
    private let windowRuntime = WindowRuntime()
    private let mcpServer = MCPServer()
    /// True while a local agent is observing or acting on its attached window.
    private var localAgentActing = false

    // MARK: Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        overlay = Overlay()
        setup = SetupWindow()
        settings = SettingsWindow()
        settings.onSaved = { [weak self] in
            guard let self else { return }
            self.conversations = [] // settings changed: do not continue old conversations
            self.registerHotKeys()
            self.speech.prepareModern()
            self.rebuildStatusMenu()
            self.setup.retestConnection()
            self.applyLocalAgentsSetting()
        }
        setup.openSettings = { [weak self] in self?.settings.show(focusModel: true) }
        prompt = PromptPanel()
        prompt.onChoice = { [weak self] index in self?.resolvePrompt(.button(index)) }
        notch = WindowNotch()
        notch.onStop = { [weak self] in self?.stopCurrentRun() }
        setup.speechStatus = { [weak self] in self?.speech.engineStatus ?? "" }
        setup.onSpeechAllowed = { [weak self] in
            self?.speech.prepareModern()
            self?.speech.prewarm()
        }
        wireAutopilots()
        wireLocalAgents()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = Brand.menuBarSpark()
        installEditMenu()
        rebuildStatusMenu()

        // Fail fast instead of hanging on an unresponsive app.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.5)

        speech.onPartial = { [weak self] text in
            guard let self else { return }
            if self.answering {
                self.prompt.setHint("“\(text)”")
            } else if self.state == .listening {
                self.notch.setTitle("“\(text)”")
            }
        }
        speech.prewarm()
        speech.prepareModern()
        registerHotKeys()
        if Config.allowLocalAgents { startLocalAgents() }

        let ready = AXIsProcessTrusted() && SpeechListener.microphoneAllowed && SpeechListener.speechAllowed
        if !ready || !Config.setupDone { setup.show() }
    }

    private func registerHotKeys() {
        hotKeys = [] // release the old registrations first
        let preset = Config.talkHotKey
        let talk = HotKey(keyCode: preset.keyCode, modifiers: preset.modifiers,
                          onDown: { [weak self] in self?.beginListening() },
                          onUp: { [weak self] in self?.endListening() })
        let type = HotKey(keyCode: Config.typeKeyCode, modifiers: Config.typeModifiers,
                          onDown: { [weak self] in self?.typeCommand() })
        hotKeys = [talk, type].compactMap { $0 }
        if talk == nil {
            statusItem.button?.toolTip = "Midas could not register \(preset.title). Pick another hotkey in Settings."
        } else {
            statusItem.button?.toolTip = "Midas: hold \(preset.title), point at a window, and talk"
        }
    }

    // MARK: Menus

    private func rebuildStatusMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "Midas \(Config.version)", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Hold \(Config.talkHotKey.title): point at a window and talk", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Press ⌃⌥T: type a command instead", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Esc: stop a running command", action: nil, keyEquivalent: "")

        if !recent.isEmpty {
            menu.addItem(.separator())
            menu.addItem(withTitle: "Recent", action: nil, keyEquivalent: "")
            for entry in recent {
                menu.addItem(withTitle: "  " + entry, action: nil, keyEquivalent: "")
            }
        }

        menu.addItem(.separator())
        for pilot in autopilots?.sessions ?? [] {
            let goal = pilot.goal.count > 44 ? String(pilot.goal.prefix(44)) + "…" : pilot.goal
            menu.addItem(withTitle: "✦ Auto-piloting \(pilot.target.appName): \(goal)", action: nil, keyEquivalent: "")
        }
        addItem(to: menu, "Stop Everything", #selector(stopEverything))
        menu.addItem(.separator())
        addItem(to: menu, "Setup…", #selector(openSetup))
        addItem(to: menu, "Settings…", #selector(openSettings))
        let agents = NSMenuItem(title: "Allow local agents", action: #selector(toggleLocalAgents), keyEquivalent: "")
        agents.target = self
        agents.state = Config.allowLocalAgents ? .on : .off
        menu.addItem(agents)
        addItem(to: menu, "Show Activity Log", #selector(showActivityLog))
        let grants = Config.grants.count
        if grants > 0 {
            addItem(to: menu, "Forget \(grants) “Always Allow” Choice\(grants == 1 ? "" : "s")", #selector(forgetGrants))
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Midas", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    private func addItem(to menu: NSMenu, _ title: String, _ action: Selector) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    /// Menu-bar apps have no visible main menu, but ⌘V/⌘C in our dialogs still route through one.
    private func installEditMenu() {
        let mainMenu = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        mainMenu.addItem(editItem)
        NSApp.mainMenu = mainMenu
    }

    // MARK: Point + talk

    private func beginListening() {
        if state == .working, let pending, !pending.fromAutopilot, !pending.fromLocalAgent { return beginAnswering() }
        guard state == .idle else { return }
        dismissLocalAgentPrompt()
        guard AXIsProcessTrusted() else {
            setup.show()
            return
        }
        // Start from the window already under the cursor, and tell the recognizer which words
        // are on screen there (from the last time we looked at that app).
        target = WindowPicker.underCursor(reusing: nil)
        speech.hints = target.flatMap { hintCache[$0.pid] } ?? []
        do {
            try speech.start()
        } catch {
            notch.finish(error.localizedDescription, mode: .problem, after: 4)
            return
        }
        state = .listening
        Agent.warmUp()
        overlay.show(axFrame: target?.frame)
        refreshHints(for: target)
        notch.show(.listening, status: "Listening", over: target?.frame)
        overlay.setPulse(true)
        tracker = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackCursor() }
        }
    }

    /// While the hotkey is held, the gold frame follows whichever window is under the cursor.
    private func trackCursor() {
        guard state == .listening else { return }
        guard let found = WindowPicker.underCursor(reusing: target) else { return }
        let moved = target == nil || target?.pid != found.pid || target?.windowID != found.windowID || target?.frame != found.frame
        target = found
        if moved {
            overlay.show(axFrame: found.frame)
            notch.place(over: found.frame)
        }
    }

    /// While a command runs, the frame and the notch stay on the window as it moves or resizes.
    private func startFollowing() {
        follower?.invalidate()
        follower = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
    }

    private func follow() {
        guard state == .working, let target,
              let place = WindowPicker.place(of: target.windowID), place.frame != followed else { return }
        followed = place.frame
        overlay.show(axFrame: place.frame, animated: false)
        notch.place(over: place.frame)
    }

    private func endListening() {
        if answering { return endAnswering() }
        guard state == .listening else { return }
        tracker?.invalidate()
        tracker = nil
        state = .working
        Task { @MainActor [weak self] in
            guard let self else { return }
            let text = await self.speech.stop()
            if text.isEmpty, let problem = self.speech.lastError {
                self.finish(problem, ok: false)
            } else {
                self.execute(command: text)
            }
        }
    }

    // MARK: Type instead of talk

    private func typeCommand() {
        if state == .working, let pending, !pending.isPermission, !pending.fromAutopilot, !pending.fromLocalAgent {
            return typeAnswer()
        }
        guard state == .idle else { return }
        dismissLocalAgentPrompt()
        guard AXIsProcessTrusted() else {
            setup.show()
            return
        }
        guard let found = WindowPicker.underCursor(reusing: nil) else { return }
        target = found
        state = .working
        overlay.show(axFrame: found.frame)
        notch.show(.waiting, title: "Type a command…", over: found.frame)

        // Leave the hotkey callback before running a modal dialog.
        Task { @MainActor [weak self] in
            guard let self else { return }
            let alert = NSAlert()
            alert.messageText = "Midas → \(found.appName)"
            alert.informativeText = "What should happen in this window?"
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
            alert.accessoryView = field
            alert.addButton(withTitle: "Go")
            alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = field
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                self.execute(command: field.stringValue)
            } else {
                self.state = .idle
                self.overlay.hide()
                self.notch.hide()
                self.restoreLocalAgentChrome(after: 0)
            }
        }
    }

    // MARK: Run

    private func execute(command: String) {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return finish("Didn't catch that", ok: false) }
        guard let target else { return finish("Point at a window first", ok: false) }
        guard !Safety.isExcluded(target) else {
            return finish("Midas is turned off for \(target.appName) (see Settings)", ok: false)
        }

        state = .working
        let started = Date()
        overlay.show(axFrame: target.frame)
        notch.show(.working, title: "“\(command)”", over: target.frame)

        // Simple window commands run right here, with no model call.
        if let local = LocalCommand.match(command) {
            overlay.flash()
            if case .stopAutopilot = local {
                let message = stopAutopilot(on: target) ? "Auto-pilot stopped" : "No auto-pilot on this window"
                log(command: command, app: target.appName, outcome: "ok", message: message,
                    started: started, steps: [], local: true)
                return finish(message, ok: true)
            }
            armEscape()
            run = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await self.waitForOtherActors()
                    guard !Task.isCancelled else { throw CancellationError() }
                    let (message, landed) = try await self.perform(local, on: target)
                    guard !Task.isCancelled else { throw CancellationError() }
                    if let landed {
                        self.overlay.show(axFrame: landed)
                        self.notch.place(over: landed)
                    }
                    self.log(command: command, app: target.appName, outcome: "ok", message: message,
                             started: started, steps: [], local: true)
                    self.finish(message, ok: true)
                } catch {
                    let stopped = Task.isCancelled || error is CancellationError
                    let message = stopped ? "Stopped" : error.localizedDescription
                    self.log(command: command, app: target.appName, outcome: stopped ? "stopped" : "error",
                             message: message, started: started, steps: [], local: true)
                    self.finish(message, ok: false)
                }
            }
            return
        }

        guard let apiKey = Config.apiKey else {
            let api = Providers.api(forBase: Config.baseURL)
            let hint = ProviderKeyStore.environmentNames(for: api).joined(separator: " or ")
            return finish("No API key. Set one up in Settings, or set \(hint)", ok: false)
        }
        overlay.setPulse(true)
        armEscape()
        playWave(on: target)
        followed = target.frame
        startFollowing()

        // Each window has its own conversation. Pick this window's up again if it is recent,
        // ended cleanly and is not too long; otherwise start a new one.
        let now = Date()
        conversations.removeAll { now.timeIntervalSince($0.lastUsed) > Config.followUpWindow }
        var agent = Agent(apiKey: apiKey, model: Config.model, ax: AXController())
        var continuing = false
        if let index = conversations.firstIndex(where: { CFEqual($0.window, target.window) }) {
            let previous = conversations.remove(at: index).agent
            if previous.resumable, previous.messageCount < Config.maxConversationMessages {
                agent = previous
                continuing = true
            }
        }
        conversations.append(Conversation(window: target.window, agent: agent, lastUsed: now))
        if conversations.count > Config.maxConversations { conversations.removeFirst() }

        let screen = describe(usableScreenArea(around: target.frame))
        let hooks = AgentHooks(
            status: { [weak self] text in
                Task { @MainActor [weak self] in
                    guard let self, self.state == .working, self.pending == nil else { return }
                    self.notch.setStatus(text)
                }
            },
            action: { [weak self] text in
                Task { @MainActor [weak self] in
                    guard let self, self.state == .working, self.pending == nil else { return }
                    self.notch.setAction(text)
                }
            },
            frame: { [weak self] frame in
                Task { @MainActor [weak self] in
                    guard let self, self.state == .working else { return }
                    self.followed = frame
                    self.overlay.show(axFrame: frame)
                    self.notch.place(over: frame)
                }
            },
            confirm: { [weak self] risk in
                await self?.askPermission(risk, target: target) ?? false
            },
            ask: { [weak self] question, options in
                await self?.askQuestion(question, options, target: target)
            },
            offerAutopilot: { [weak self] goal in
                await self?.offerAutopilot(goal, target: target) ?? false
            },
            stopAutopilot: { [weak self] in
                await self?.stopAutopilot(on: target) ?? false
            }
        )
        notch.show(.working, title: "“\(command)”", status: "Thinking", context: "“\(command)”",
                   caption: "Esc stops it too", over: target.frame, canStop: true)

        let runner = agent
        let isFollowUp = continuing
        run = Task { @MainActor [weak self] in
            var ok = true
            var message: String
            do {
                // Never act at the same moment as an auto-pilot.
                try await self?.waitForOtherActors()
                message = try await runner.run(command: command, target: target, screen: screen,
                                               continuing: isFollowUp, hooks: hooks)
            } catch {
                ok = false
                message = Task.isCancelled ? "Stopped" : error.localizedDescription
            }
            guard let self else { return }
            let outcome = ok ? "ok" : (Task.isCancelled ? "stopped" : "error")
            self.log(command: command, app: target.appName, outcome: outcome, message: message,
                     started: started, steps: runner.steps, local: false)
            if let index = self.conversations.firstIndex(where: { $0.agent === runner }) {
                self.conversations[index].lastUsed = Date()
            }
            if ok, let request = runner.autopilotRequest {
                // The auto-pilot now owns this conversation. A later command on the same window
                // gets a fresh one, so the two never touch the same state from two threads.
                self.conversations.removeAll { $0.agent === runner }
                self.autopilots.start(request, agent: runner, target: target)
            }
            self.finish(message, ok: ok)
        }
    }

    /// The stop button and "Stop Everything": ends the current command at once.
    private func stopCurrentRun() {
        if let waiting = pending, !waiting.fromAutopilot || waiting.fromLocalAgent {
            resolvePrompt(.dismissed)
        }
        run?.cancel()
    }

    /// The dithered golden wave that marks a command being locked in, sent out from the notch.
    /// With Screen Recording allowed it dithers a picture of the window; otherwise it draws its
    /// cells from noise.
    private func playWave(on target: Target) {
        let frame = target.frame
        Task { @MainActor [weak self] in
            let image = try? await Capture.image(of: target, frame: frame, maxEdge: 2200)
            // Too late to be worth showing if the run is already over or the window has moved.
            guard let self, self.state == .working, self.followed == frame else { return }
            self.overlay.wave(image: image, in: frame)
        }
    }

    private func finish(_ message: String, ok: Bool) {
        if let waiting = pending, !waiting.fromAutopilot, !waiting.fromLocalAgent {
            pending = nil
            promptKeys = []
            prompt.hide()
            waiting.continuation.resume(returning: .dismissed)
        }
        follower?.invalidate()
        follower = nil
        if answering {
            answering = false
            speech.cancel()
        }
        escapeKey = nil
        run = nil
        state = .idle
        overlay.setPulse(false)
        let short = message.count > 240 ? String(message.prefix(240)) + "…" : message
        let linger = ok ? min(8, 2.5 + Double(short.count) / 40) : 4
        notch.finish(short, mode: ok ? .done : .problem, after: linger)
        overlay.hide(after: linger)
        restoreLocalAgentChrome(after: linger)
    }

    private func log(command: String, app: String, outcome: String, message: String,
                     started: Date, steps: [[String: Any]], local: Bool) {
        let seconds = (Date().timeIntervalSince(started) * 10).rounded() / 10
        let record: [String: Any] = [
            "time": ActivityLog.timestamp(started),
            "app": app,
            "command": command,
            "outcome": outcome,
            "message": message,
            "seconds": seconds,
            "local": local,
            "model": local ? "" : Config.model,
            "steps": steps,
        ]
        ActivityLog.shared.append(record)

        recent.insert((outcome == "ok" ? "✓ " : "⚠︎ ") + String(command.prefix(60)), at: 0)
        if recent.count > 6 { recent.removeLast() }
        rebuildStatusMenu()
    }

    // MARK: Prompt layer: permission for risky actions, and the model's questions

    /// Shows a card over the target window and waits for a click, a key, or a spoken answer.
    private func present(title: String, message: String, buttons: [String], options: [String],
                         isPermission: Bool, target: Target, fromAutopilot: Bool = false,
                         fromLocalAgent: Bool = false) async -> PromptReply {
        let background = fromAutopilot || fromLocalAgent
        if background {
            guard !Task.isCancelled, state == .idle, pending == nil else { return .dismissed }
        } else {
            // A command the user is running right now outranks an auto-pilot's waiting question.
            if let waiting = pending, waiting.fromAutopilot || waiting.fromLocalAgent {
                resolvePrompt(.dismissed)
            }
            guard state == .working, pending == nil else { return .dismissed }
            overlay.setPulse(false)
            notch.setMode(.waiting)
            notch.setStatus("Waiting for you")
        }
        let hotKey = Config.talkHotKey.title
        let hint: String
        if fromLocalAgent {
            hint = "Click to answer. A local agent is waiting."
        } else if fromAutopilot {
            hint = "Click to answer. The auto-pilot is waiting."
        } else if isPermission {
            hint = "Return allows · Esc skips · or hold \(hotKey) and say yes, no or always"
        } else if buttons.isEmpty {
            hint = "Hold \(hotKey) and answer · ⌃⌥T to type · Esc to dismiss"
        } else {
            hint = "Press a number · hold \(hotKey) and answer · ⌃⌥T to type · Esc to dismiss"
        }
        prompt.show(title: title, message: message, buttons: buttons, hint: hint,
                    over: axFrame(target.window) ?? target.frame)
        // Global Return and number keys would swallow typing while the user works elsewhere,
        // so an auto-pilot's prompt takes clicks only.
        if !background { armPromptKeys(count: buttons.count) }

        return await withCheckedContinuation { (continuation: CheckedContinuation<PromptReply, Never>) in
            self.pending = PendingPrompt(buttons: buttons, options: options, isPermission: isPermission,
                                         fromAutopilot: fromAutopilot, fromLocalAgent: fromLocalAgent,
                                         continuation: continuation)
        }
    }

    /// Return picks the first button and 1–5 pick by number, without taking focus from the target app.
    private func armPromptKeys(count: Int) {
        var keys: [HotKey?] = []
        if count > 0 {
            keys.append(HotKey(keyCode: kVK_Return, modifiers: 0,
                               onDown: { [weak self] in self?.resolvePrompt(.button(0)) }))
        }
        let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5]
        for (index, code) in digits.enumerated() where index < count {
            keys.append(HotKey(keyCode: code, modifiers: 0,
                               onDown: { [weak self] in self?.resolvePrompt(.button(index)) }))
        }
        promptKeys = keys.compactMap { $0 }
    }

    private func armEscape() {
        escapeKey = HotKey(keyCode: kVK_Escape, modifiers: 0, onDown: { [weak self] in self?.escapePressed() })
    }

    private func resolvePrompt(_ reply: PromptReply) {
        guard let waiting = pending else { return }
        if case .button(let index) = reply, index >= waiting.buttons.count { return }
        pending = nil
        promptKeys = []
        prompt.hide()
        if !waiting.fromAutopilot && !waiting.fromLocalAgent {
            overlay.setPulse(true)
            notch.setMode(.working)
            notch.setStatus("Working")
        }
        waiting.continuation.resume(returning: reply)
    }

    /// Esc answers "no" to a pending prompt; otherwise it stops the whole run.
    private func escapePressed() {
        if let waiting = pending, !waiting.fromAutopilot && !waiting.fromLocalAgent {
            resolvePrompt(.dismissed)
        } else if pending?.fromLocalAgent == true {
            resolvePrompt(.dismissed)
        } else {
            run?.cancel()
        }
    }

    /// Permission for a risky action: allow once, always allow this in this app, or skip.
    private func askPermission(_ risk: Safety.Risk, target: Target, fromAutopilot: Bool = false) async -> Bool {
        var buttons = ["Allow once"]
        if risk.canRemember { buttons.append("Always allow this in \(target.appName)") }
        buttons.append("Skip")

        let reply = await present(title: fromAutopilot ? "Auto-pilot needs your OK" : "Midas needs your OK",
                                  message: risk.question, buttons: buttons, options: [],
                                  isPermission: true, target: target, fromAutopilot: fromAutopilot)
        guard case .button(let index) = reply, index < buttons.count - 1 else {
            if !fromAutopilot { notch.setStatus("Skipped") }
            return false
        }
        if index == 1 {
            Safety.remember(risk)
            rebuildStatusMenu()
        }
        if !fromAutopilot { notch.setStatus("Allowed") }
        return true
    }

    /// The model wants to start a sustained task. Nothing starts without a yes.
    private func offerAutopilot(_ goal: String, target: Target) async -> Bool {
        let minutes = Int(Config.autopilotMaxSeconds / 60)
        let message = "Start auto-pilot on this \(target.appName) window?\n\n\(goal)\n\n"
            + "Midas keeps watching the window and acts when needed, for up to \(minutes) minutes. "
            + "Risky actions still ask first."
        let reply = await present(title: "Auto-pilot", message: message,
                                  buttons: ["Start auto-pilot", "Not now"], options: [],
                                  isPermission: true, target: target)
        if case .button(0) = reply { return true }
        return false
    }

    private func stopAutopilot(on target: Target) -> Bool {
        autopilots.stop(window: target.window, reason: "Stopped by you")
    }

    /// Waits for a quiet moment (no command running, no prompt showing) before an auto-pilot asks
    /// something. Gives up after two minutes.
    private func waitUntilQuiet() async -> Bool {
        for _ in 0..<400 {
            // A stopped auto-pilot asks nothing, and a running command is never kept waiting.
            if Task.isCancelled || state != .idle || localAgentActing { return false }
            if pending == nil { return true }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return false
    }

    private func dismissAutopilotPrompt() {
        if let waiting = pending, waiting.fromAutopilot { resolvePrompt(.dismissed) }
    }

    private func dismissLocalAgentPrompt() {
        if let waiting = pending, waiting.fromLocalAgent { resolvePrompt(.dismissed) }
    }

    private func wireLocalAgents() {
        mcpServer.handle = { [weak self] name, arguments in
            await self?.runLocalAgentTool(name, arguments)
                ?? WindowRuntime.Outcome(text: "Midas is not ready.", isError: true)
        }
    }

    private func startLocalAgents() {
        mcpServer.start()
    }

    private func applyLocalAgentsSetting() {
        if Config.allowLocalAgents {
            startLocalAgents()
        } else {
            mcpServer.stop()
            _ = windowRuntime.detach()
            if state == .idle, !localAgentActing {
                overlay.hide()
                notch.hide()
            }
        }
    }

    /// After a spoken command, put the gold frame back on a window a local agent still holds.
    private func restoreLocalAgentChrome(after delay: TimeInterval) {
        guard Config.allowLocalAgents, windowRuntime.attached != nil else { return }
        Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard let self, self.state == .idle, let target = self.windowRuntime.attached else { return }
            let frame = await self.offMain { axFrame(target.window) ?? target.frame }
            guard self.state == .idle, let current = self.windowRuntime.attached,
                  current.windowID == target.windowID else { return }
            self.overlay.show(axFrame: frame)
            self.notch.show(.working, title: "Local agent", status: current.appName,
                            context: "Attached window", over: frame, canStop: false)
        }
    }

    /// Runs one MCP tool. Observing and acting both wait until nothing else is driving the Mac.
    private func runLocalAgentTool(_ name: String, _ arguments: [String: Any]) async -> WindowRuntime.Outcome {
        guard Config.allowLocalAgents else {
            return WindowRuntime.Outcome(text: "Local agents are turned off in Midas.", isError: true)
        }
        for _ in 0..<200 {
            if state == .idle, pending == nil, !autopilots.isActing, !localAgentActing { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard state == .idle, pending == nil, !autopilots.isActing, !localAgentActing else {
            return WindowRuntime.Outcome(text: "Midas is busy with another command.", isError: true)
        }

        localAgentActing = true
        defer { localAgentActing = false }

        let runtime = windowRuntime
        switch name {
        case "list_windows":
            return await offMain { runtime.listWindows() }
        case "window_under_cursor":
            return await offMain { runtime.describeWindowUnderCursor() }
        case "attach_window":
            let underCursor = WindowMCP.boolValue(arguments["under_cursor"])
            let windowID = WindowMCP.intValue(arguments["window_id"]).map { CGWindowID($0) }
            let outcome = await offMain { runtime.attach(windowID: windowID, underCursor: underCursor) }
            if let target = windowRuntime.attached {
                overlay.show(axFrame: target.frame)
                notch.show(.working, title: "Local agent", status: target.appName,
                           context: "Attached window", over: target.frame, canStop: false)
            }
            logLocalAgent(name, outcome)
            return outcome
        case "detach_window":
            overlay.hide()
            notch.hide()
            let outcome = await offMain { runtime.detach() }
            logLocalAgent(name, outcome)
            return outcome
        default:
            let attachedAtStart = windowRuntime.attached != nil
            if name == "click_at", let problem = await offMain({ runtime.clickAtProblem(arguments) }) {
                logLocalAgent(name, problem)
                return problem
            }
            if WindowMCP.windowTools.contains(name),
               let risk = await offMain({ runtime.risk(for: name, input: arguments) }),
               let target = windowRuntime.attached {
                let allowed = await askLocalAgentPermission(risk, target: target)
                if !allowed {
                    let outcome = WindowRuntime.Outcome(
                        text: "The user declined this action. Do not retry it or work around it.",
                        isError: true
                    )
                    logLocalAgent(name, outcome)
                    return outcome
                }
            }
            let outcome = await Task.detached(priority: .userInitiated) {
                await runtime.perform(name, input: arguments)
            }.value
            if let target = windowRuntime.attached {
                let frame = await offMain { axFrame(target.window) ?? target.frame }
                if windowRuntime.attached != nil {
                    overlay.show(axFrame: frame)
                }
            } else if attachedAtStart, state == .idle {
                // Hide chrome this local agent put up. Leave a spoken command's lingering result alone.
                overlay.hide()
                notch.hide()
            }
            logLocalAgent(name, outcome)
            return outcome
        }
    }

    /// Accessibility reads and actions sleep and wait. Keep them off the main thread so the
    /// menu, the confirmation card and Stop Everything still respond.
    private func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await Task.detached(priority: .userInitiated, operation: work).value
    }

    private func askLocalAgentPermission(_ risk: Safety.Risk, target: Target) async -> Bool {
        var buttons = ["Allow once"]
        if risk.canRemember { buttons.append("Always allow this in \(target.appName)") }
        buttons.append("Skip")
        let reply = await present(title: "A local agent needs your OK", message: risk.question,
                                  buttons: buttons, options: [], isPermission: true, target: target,
                                  fromLocalAgent: true)
        guard case .button(let index) = reply, index < buttons.count - 1 else { return false }
        if index == 1 {
            Safety.remember(risk)
            rebuildStatusMenu()
        }
        return true
    }

    private func logLocalAgent(_ name: String, _ outcome: WindowRuntime.Outcome) {
        ActivityLog.shared.append([
            "time": ActivityLog.timestamp(Date()),
            "app": windowRuntime.attached?.appName ?? "",
            "command": "Local agent: " + name,
            "outcome": outcome.isError ? "error" : "ok",
            "message": String(outcome.text.prefix(200)),
            "seconds": 0,
        ])
    }

    private func wireAutopilots() {
        autopilots = AutopilotManager()
        autopilots.isIdle = { [weak self] in
            guard let self else { return false }
            return self.state == .idle && self.pending == nil && !self.localAgentActing
        }
        autopilots.confirm = { [weak self] risk, target in
            guard let self, await self.waitUntilQuiet() else { return false }
            return await self.askPermission(risk, target: target, fromAutopilot: true)
        }
        autopilots.ask = { [weak self] question, options, target in
            guard let self, await self.waitUntilQuiet() else { return nil }
            return await self.askQuestion(question, options, target: target, fromAutopilot: true)
        }
        autopilots.screenDescription = { [weak self] frame in
            guard let self else { return "" }
            return self.describe(self.usableScreenArea(around: frame))
        }
        autopilots.onChange = { [weak self] in self?.rebuildStatusMenu() }
        autopilots.onChecked = { goal, app, steps in
            // Straight to the log, not through `log`: a check is not something for the Recent menu.
            ActivityLog.shared.append([
                "time": ActivityLog.timestamp(Date()),
                "app": app,
                "command": "Auto-pilot check: " + goal,
                "outcome": "check",
                "message": "",
                "seconds": 0,
                "local": false,
                "model": Config.model,
                "steps": steps,
            ])
        }
        autopilots.onFinished = { [weak self] goal, app, result, started, steps in
            // Whatever it was asking no longer matters.
            self?.dismissAutopilotPrompt()
            let outcome = result.hasPrefix("Done") ? "ok" : "stopped"
            self?.log(command: "Auto-pilot: " + goal, app: app, outcome: outcome, message: result,
                      started: started, steps: steps, local: false)
        }
    }

    /// Gathers the words visible in a window in the background and remembers them per app,
    /// so speech recognition can favour them.
    private func refreshHints(for target: Target?) {
        guard let target else { return }
        Task.detached(priority: .utility) { [weak self] in
            let words = AXController().vocabulary(target)
            await MainActor.run { [weak self] in
                guard let self else { return }
                if self.hintCache.count >= 24 {
                    self.hintCache = self.hintCache.filter { NSRunningApplication(processIdentifier: $0.key) != nil }
                }
                self.hintCache[target.pid] = words
                if self.state == .listening, self.target?.pid == target.pid {
                    self.speech.updateHints(words)
                }
            }
        }
    }

    /// A question from the model. Returns the chosen option or the spoken/typed answer.
    private func askQuestion(_ question: String, _ options: [String], target: Target,
                             fromAutopilot: Bool = false) async -> String? {
        let shown = Array(options.prefix(5))
        let buttons = shown.enumerated().map { "\($0.offset + 1)   \($0.element)" }
        let reply = await present(title: fromAutopilot ? "Auto-pilot has a question" : "Midas has a question",
                                  message: question, buttons: buttons, options: shown,
                                  isPermission: false, target: target, fromAutopilot: fromAutopilot)
        switch reply {
        case .button(let index):
            return index < shown.count ? shown[index] : nil
        case .spoken(let text):
            return text
        case .dismissed:
            return nil
        }
    }

    // MARK: Answering a prompt by voice or by typing

    private func beginAnswering() {
        guard !answering else { return }
        do {
            try speech.start()
        } catch {
            prompt.setHint("⚠︎ " + error.localizedDescription)
            return
        }
        answering = true
        prompt.setHint("Listening…")
    }

    private func endAnswering() {
        guard answering else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let heard = await self.speech.stop()
            let text = heard.trimmingCharacters(in: .whitespacesAndNewlines)
            self.answering = false
            guard let waiting = self.pending else { return }
            if let index = self.spokenChoice(text, waiting) {
                self.resolvePrompt(.button(index))
            } else if !waiting.isPermission, !text.isEmpty {
                self.resolvePrompt(.spoken(text))
            } else {
                self.prompt.setHint(waiting.isPermission
                    ? "Didn't catch that. Say yes, no or always."
                    : "Didn't catch that. Try again.")
            }
        }
    }

    /// Maps what was said to one of the prompt's buttons, or nil when it is a free-form answer.
    private func spokenChoice(_ text: String, _ waiting: PendingPrompt) -> Int? {
        SpokenChoice.match(
            text: text,
            isPermission: waiting.isPermission,
            buttonCount: waiting.buttons.count,
            options: waiting.options
        )
    }

    /// ⌃⌥T while a question is showing: type the answer instead of saying it.
    private func typeAnswer() {
        guard let waiting = pending, !waiting.isPermission, let target else { return }
        let question = prompt.message
        let buttonCount = waiting.buttons.count
        // Our global Return / digit / Esc keys would swallow typing in the dialog.
        promptKeys = []
        escapeKey = nil

        Task { @MainActor [weak self] in
            guard let self else { return }
            let alert = NSAlert()
            alert.messageText = "Answer Midas"
            alert.informativeText = question
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
            alert.accessoryView = field
            alert.addButton(withTitle: "Answer")
            alert.addButton(withTitle: "Back")
            alert.window.initialFirstResponder = field
            NSApp.activate(ignoringOtherApps: true)
            let answered = alert.runModal() == .alertFirstButtonReturn
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

            // Give keyboard focus back to the app being driven before the run continues.
            let controller = self.ax
            await Task.detached(priority: .userInitiated) {
                controller.activate(target)
            }.value
            guard self.state == .working else { return }
            self.armEscape()
            if answered, !text.isEmpty {
                self.resolvePrompt(.spoken(text))
            } else if self.pending != nil {
                self.armPromptKeys(count: buttonCount)
            }
        }
    }

    // MARK: Local commands

    private func waitForOtherActors() async throws {
        while autopilots.isActing || localAgentActing {
            // If that auto-pilot is waiting on a question, answer "no" for it:
            // the command the user is giving right now comes first.
            dismissAutopilotPrompt()
            dismissLocalAgentPrompt()
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func perform(_ command: LocalCommand, on target: Target) async throws -> (message: String, landed: CGRect?) {
        let area = usableScreenArea(around: target.frame)
        let controller = ax
        let work = Task.detached(priority: .userInitiated) { () throws -> (String, CGRect?) in
            try Task.checkCancellation()
            let current = axFrame(target.window) ?? target.frame
            let frame: CGRect
            let message: String

            switch command {
            case .left:
                frame = CGRect(x: area.minX, y: area.minY, width: area.width / 2, height: area.height)
                message = "Left half"
            case .right:
                frame = CGRect(x: area.midX, y: area.minY, width: area.width / 2, height: area.height)
                message = "Right half"
            case .top:
                frame = CGRect(x: area.minX, y: area.minY, width: area.width, height: area.height / 2)
                message = "Top half"
            case .bottom:
                frame = CGRect(x: area.minX, y: area.midY, width: area.width, height: area.height / 2)
                message = "Bottom half"
            case .fill:
                frame = area
                message = "Filled the screen"
            case .center:
                frame = CGRect(x: area.midX - current.width / 2, y: area.midY - current.height / 2,
                               width: current.width, height: current.height)
                message = "Centered"
            case .minimize:
                axSet(target.window, "AXMinimized", kCFBooleanTrue)
                return ("Minimized", nil)
            case .scroll(let direction):
                _ = controller.scroll(nil, direction: direction, amount: 12, target)
                return ("Scrolled \(direction)", nil)
            case .stopAutopilot:
                return ("No auto-pilot on this window", nil)
            }

            try Task.checkCancellation()
            let landed = controller.setFrame(frame, target)
            return (message, landed)
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    /// Visible area (minus menu bar and Dock) of the screen holding the window, in top-left coordinates.
    private func usableScreenArea(around frame: CGRect) -> CGRect {
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        func topLeft(_ rect: NSRect) -> CGRect {
            CGRect(x: rect.minX, y: mainBounds.height - rect.maxY, width: rect.width, height: rect.height)
        }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let screen = NSScreen.screens.first { topLeft($0.frame).contains(center) } ?? NSScreen.main
        guard let screen else { return mainBounds }
        return topLeft(screen.visibleFrame)
    }

    private func describe(_ area: CGRect) -> String {
        "x=\(Int(area.minX)) y=\(Int(area.minY)) width=\(Int(area.width)) height=\(Int(area.height))"
    }

    // MARK: Menu actions

    @objc private func stopEverything() {
        stopCurrentRun()
        autopilots.stopAll(reason: "Stopped by you")
        dismissLocalAgentPrompt()
        _ = windowRuntime.detach()
        overlay.hide()
        notch.hide()
    }

    @objc private func forgetGrants() {
        Config.grants = []
        rebuildStatusMenu()
    }

    @objc private func openSetup() {
        setup.show()
    }

    @objc private func showActivityLog() {
        let url = ActivityLog.shared.fileURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            notch.finish("No activity yet", mode: .waiting, after: 2)
        }
    }

    @objc private func openSettings() {
        settings.show(focusModel: false)
    }

    @objc private func toggleLocalAgents() {
        Config.allowLocalAgents.toggle()
        applyLocalAgentsSetting()
        settings.syncLocalAgents()
        rebuildStatusMenu()
    }

    func applicationWillTerminate(_ notification: Notification) {
        mcpServer.stop()
        _ = windowRuntime.detach()
    }
}
