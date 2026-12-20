import AppKit
import ApplicationServices
import Carbon

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum State { case idle, typing, listening, working }

    private var state = State.idle
    private var statusItem: NSStatusItem!
    private var overlay: Overlay!
    private var setup: SetupWindow!
    private var settings: SettingsWindow!
    private let speech = SpeechListener()
    private let ax = AXController()
    private var hotKeys: [HotKey] = []
    private var heldKey: Task<Void, Never>?
    private var gesture = CommandGesture()
    private var requestingVoice = false
    private var escapeKey: HotKey?

    // The prompt layer: one question at a time, answered by click, key or voice.
    private enum PromptReply { case button(Int), spoken(String), dismissed }
    private struct PendingPrompt {
        let id = UUID()
        let buttons: [String]
        /// For a question, the plain choices behind the numbered buttons.
        let options: [String]
        let isPermission: Bool
        /// Raised by an auto-pilot while the user may be elsewhere: answered by click only.
        let fromAutopilot: Bool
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
    private var recent: [(title: String, detail: String?)] = []
    private var unreadResult = false {
        didSet { statusItem.button?.image = Brand.menuBarSpark(unread: unreadResult) }
    }

    // One conversation per window, kept for a few minutes so follow-ups continue where they left off.
    private struct Conversation {
        let window: AXUIElement
        let agent: Agent
        var lastUsed: Date
    }
    private var conversations: [Conversation] = []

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

        if !AXIsProcessTrusted() || !Config.setupDone { setup.show(compact: true) }
    }

    private func registerHotKeys() {
        cancelGesture()
        hotKeys = [] // release the old registrations first
        let preset = Config.talkHotKey
        let talk = HotKey(keyCode: preset.keyCode, modifiers: preset.modifiers,
                          onDown: { [weak self] in self?.keyDown() },
                          onUp: { [weak self] in self?.keyUp() })
        let type = HotKey(keyCode: Config.typeKeyCode, modifiers: Config.typeModifiers,
                          onDown: { [weak self] in self?.typeCommand() })
        hotKeys = [talk, type].compactMap { $0 }
        if talk == nil {
            statusItem.button?.toolTip = "Midas could not register \(preset.title). Pick another hotkey in Settings."
        } else {
            statusItem.button?.toolTip = "Midas · \(preset.title) · Tap to type, hold to talk"
        }
    }

    // MARK: Menus

    func menuWillOpen(_ menu: NSMenu) {
        if menu === statusItem.menu, unreadResult { unreadResult = false }
    }

    private func rebuildStatusMenu() {
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: "Midas \(Config.version)", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "\(Config.talkHotKey.title) · Tap to type, hold to talk", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Esc: stop a running command", action: nil, keyEquivalent: "")

        if !recent.isEmpty {
            menu.addItem(.separator())
            menu.addItem(withTitle: "Recent", action: nil, keyEquivalent: "")
            for entry in recent {
                let row = menu.addItem(withTitle: "  " + entry.title, action: nil, keyEquivalent: "")
                row.toolTip = entry.detail
            }
        }

        menu.addItem(.separator())
        for pilot in autopilots?.sessions ?? [] {
            let goal = pilot.goal.count > 44 ? String(pilot.goal.prefix(44)) + "…" : pilot.goal
            let mode = pilot.agent == nil ? "On device" : (pilot.mode == .watch ? "Watch only" : "Watch & act")
            menu.addItem(withTitle: "✦ \(pilot.target.appName) · \(mode) · \(goal)", action: nil, keyEquivalent: "")
        }
        addItem(to: menu, "Stop Everything", #selector(stopEverything))
        menu.addItem(.separator())
        addItem(to: menu, "Setup…", #selector(openSetup))
        addItem(to: menu, "Settings…", #selector(openSettings))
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

    private func keyDown() {
        guard !notch.isEditing, !requestingVoice, !answering,
              state == .idle || (state == .working && pending?.fromAutopilot == false),
              gesture.press() else { return }
        heldKey = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 180_000_000) } catch { return }
            guard let self, self.gesture.hold() else { return }
            self.beginListening()
        }
    }

    private func keyUp() {
        heldKey?.cancel()
        heldKey = nil
        switch gesture.release() {
        case .type: typeCommand()
        case .stopListening: endListening()
        case nil: break
        }
    }

    private func cancelGesture() {
        heldKey?.cancel()
        heldKey = nil
        gesture = CommandGesture()
    }

    private func beginListening() {
        guard AXIsProcessTrusted() else { return setup.show(compact: true) }
        if !SpeechListener.microphoneAllowed || !SpeechListener.speechAllowed {
            requestingVoice = true
            Task { @MainActor [weak self] in
                let ready = await SpeechListener.authorizeVoice()
                guard let self else { return }
                self.requestingVoice = false
                if ready {
                    self.speech.prepareModern()
                    self.speech.prewarm()
                }
                let hint = ready ? "Hold again to talk" : "Enable voice in Setup or tap to type"
                if self.state == .idle {
                    self.notch.show(.waiting, over: WindowPicker.underCursor(reusing: nil)?.frame)
                    self.notch.finish(hint, mode: .waiting, after: 3)
                } else if self.pending != nil { self.prompt.setHint(hint) }
            }
            return
        }
        if state == .working, let pending, !pending.fromAutopilot { return beginAnswering() }
        guard state == .idle else { return }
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
        armEscape()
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
        run = Task { @MainActor [weak self] in
            guard let self else { return }
            let text = await self.speech.stop()
            if Task.isCancelled { return self.finish("Stopped", ok: false) }
            if text.isEmpty, let problem = self.speech.lastError {
                self.finish(problem, ok: false)
            } else {
                self.execute(command: text)
            }
        }
    }

    // MARK: Type instead of talk

    private func typeCommand() {
        guard heldKey == nil, !notch.isEditing, !answering, !requestingVoice else { return }
        if state == .working, let pending, !pending.isPermission, !pending.fromAutopilot { return typeAnswer() }
        guard state == .idle else { return }
        guard AXIsProcessTrusted() else { return setup.show(compact: true) }
        guard let found = WindowPicker.underCursor(reusing: nil) else { return }
        target = found
        state = .typing
        overlay.show(axFrame: found.frame)
        notch.edit("Ask Midas · \(found.appName)", over: found.frame) { [weak self] text in
            guard let self, self.state == .typing else { return }
            self.state = .idle
            guard let text else {
                self.overlay.hide()
                self.notch.hide()
                return
            }
            self.execute(command: text)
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

        if let alert = TextAlert(command) {
            armEscape()
            run = Task { @MainActor [weak self] in
                guard let self else { return }
                guard !Task.isCancelled else { return self.finish("Stopped", ok: false) }
                let reply = await self.present(title: "Watch text · \(target.appName)",
                    message: "Tell you when “\(alert.phrase)” is visible in this window?\n\n"
                        + "Up to \(Int(Config.autopilotMaxSeconds / 60)) minutes. No screenshots or model calls.",
                    buttons: ["Watch on this Mac", "Not now"], options: [], isPermission: true, target: target)
                guard case .button(0) = reply, !Task.isCancelled, !Safety.isExcluded(target) else {
                    return self.finish("Watch skipped", ok: true, brief: true)
                }
                self.autopilots.start(alert, target: target)
                self.finish("Watching on this Mac", ok: true, brief: true)
            }
            return
        }

        // Simple window commands run right here, with no model call.
        if let local = LocalCommand.match(command) {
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
                    try await self.waitForAutopilotTurn()
                    guard !Task.isCancelled else { throw CancellationError() }
                    let (message, landed) = try await self.perform(local, on: target)
                    guard !Task.isCancelled else { throw CancellationError() }
                    if let landed {
                        self.overlay.show(axFrame: landed)
                        self.notch.place(over: landed)
                    }
                    self.log(command: command, app: target.appName, outcome: "ok", message: message,
                             started: started, steps: [], local: true)
                    self.finish(message, ok: true, localMotion: true)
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
            offerAutopilot: { [weak self] goal, mode in
                await self?.offerAutopilot(goal, mode: mode, target: target) ?? false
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
                try await self?.waitForAutopilotTurn()
                message = try await runner.run(command: command, target: target, screen: screen,
                                               continuing: isFollowUp, hooks: hooks)
                try Task.checkCancellation()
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
            self.finish(message, ok: ok, brief: runner.autopilotRequest != nil || runner.simpleSuccess)
        }
    }

    /// The stop button and "Stop Everything": ends the current command at once.
    private func stopCurrentRun() {
        cancelGesture()
        notch.cancelEditing()
        if state == .listening {
            tracker?.invalidate()
            tracker = nil
            speech.cancel()
            return finish("Stopped", ok: true, brief: true)
        }
        if let waiting = pending, !waiting.fromAutopilot { resolvePrompt(.dismissed) }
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

    private func finish(_ message: String, ok: Bool, localMotion: Bool = false, brief: Bool = false) {
        cancelGesture()
        if let waiting = pending, !waiting.fromAutopilot {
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
        if localMotion {
            notch.hide()
            overlay.flash()
            overlay.hide(after: 0.18)
            return
        }
        let short = message.count > 240 ? String(message.prefix(240)) + "…" : message
        let linger = ok ? (brief ? 1.1 : min(8, 2.5 + Double(short.count) / 40)) : 4
        notch.finish(short, mode: ok ? .done : .problem, after: linger)
        overlay.hide(after: linger)
    }

    private func log(command: String, app: String, outcome: String, message: String,
                     started: Date, steps: [[String: Any]], local: Bool, watchResult: Bool = false) {
        let seconds = (Date().timeIntervalSince(started) * 1000).rounded() / 1000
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

        if watchResult {
            let line = WatchSummary(app: app, result: message)
            recent.insert((line.title, "\(command)\n\(line.detail)"), at: 0)
            if line.needsAttention { unreadResult = true }
        } else {
            recent.insert(((outcome == "ok" ? "✓ " : "⚠︎ ") + String(command.prefix(60)), nil), at: 0)
        }
        if recent.count > 6 { recent.removeLast() }
        rebuildStatusMenu()
    }

    // MARK: Prompt layer: permission for risky actions, and the model's questions

    /// Shows a card over the target window and waits for a click, a key, or a spoken answer.
    private func present(title: String, message: String, buttons: [String], options: [String],
                         isPermission: Bool, target: Target, fromAutopilot: Bool = false) async -> PromptReply {
        if fromAutopilot {
            guard !Task.isCancelled, state == .idle, pending == nil else { return .dismissed }
        } else {
            // A command the user is running right now outranks an auto-pilot's waiting question.
            if let waiting = pending, waiting.fromAutopilot { resolvePrompt(.dismissed) }
            guard state == .working, pending == nil else { return .dismissed }
            overlay.setPulse(false)
            notch.setMode(.waiting)
            notch.setStatus("Waiting for you")
        }
        let hotKey = Config.talkHotKey.title
        let hint: String
        if fromAutopilot {
            hint = "Click to answer. The auto-pilot is waiting."
        } else if isPermission {
            hint = "Return allows · Esc skips · or hold \(hotKey) and say yes, no or always"
        } else if buttons.isEmpty {
            hint = "Tap \(hotKey) to type · hold to talk · Esc to dismiss"
        } else {
            hint = "Press a number · tap \(hotKey) to type · hold to talk · Esc to dismiss"
        }
        prompt.show(title: title, message: message, buttons: buttons, hint: hint,
                    over: axFrame(target.window) ?? target.frame)
        // Global Return and number keys would swallow typing while the user works elsewhere,
        // so an auto-pilot's prompt takes clicks only.
        if !fromAutopilot { armPromptKeys(count: buttons.count) }

        return await withCheckedContinuation { (continuation: CheckedContinuation<PromptReply, Never>) in
            self.pending = PendingPrompt(buttons: buttons, options: options, isPermission: isPermission,
                                         fromAutopilot: fromAutopilot, continuation: continuation)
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
        guard escapeKey == nil else { return }
        escapeKey = HotKey(keyCode: kVK_Escape, modifiers: 0, onDown: { [weak self] in self?.escapePressed() })
    }

    private func resolvePrompt(_ reply: PromptReply) {
        guard let waiting = pending else { return }
        if case .button(let index) = reply, index >= waiting.buttons.count { return }
        pending = nil
        promptKeys = []
        prompt.hide()
        if !waiting.fromAutopilot {
            cancelGesture()
            notch.cancelEditing()
            if answering {
                speech.cancel()
                answering = false
            }
            overlay.setPulse(true)
            notch.setMode(.working)
            notch.setStatus("Working")
        }
        waiting.continuation.resume(returning: reply)
    }

    /// Esc answers "no" to a pending prompt; otherwise it stops the whole run.
    private func escapePressed() {
        if let waiting = pending, !waiting.fromAutopilot {
            resolvePrompt(.dismissed)
        } else {
            stopCurrentRun()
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
    private func offerAutopilot(_ goal: String, mode: AutopilotMode, target: Target) async -> Bool {
        let minutes = Int(Config.autopilotMaxSeconds / 60)
        let scope = mode == .watch
            ? "Midas can read this window and report the result. It can't click, type or switch apps."
            : "Midas can click, type and briefly switch apps to carry out this task."
        let message = "\(goal)\n\n\(scope)\nUp to \(minutes) minutes or \(Config.autopilotMaxModelCalls) requests."
        let reply = await present(title: "Auto-pilot · \(target.appName)", message: message,
                                  buttons: [mode == .watch ? "Watch only" : "Watch & act", "Not now"], options: [],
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
            if Task.isCancelled || state != .idle { return false }
            if pending == nil { return true }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return false
    }

    private func dismissAutopilotPrompt() {
        if let waiting = pending, waiting.fromAutopilot { resolvePrompt(.dismissed) }
    }

    private func wireAutopilots() {
        autopilots = AutopilotManager()
        autopilots.isIdle = { [weak self] in
            guard let self else { return false }
            return self.state == .idle && self.pending == nil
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
        autopilots.dismissPrompt = { [weak self] in self?.dismissAutopilotPrompt() }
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
        autopilots.onFinished = { [weak self] session, result in
            let outcome = result.hasPrefix("Done") ? "ok" : "stopped"
            self?.log(command: "Auto-pilot: " + session.goal, app: session.target.appName, outcome: outcome,
                      message: result, started: session.started, steps: session.agent?.steps ?? [],
                      local: session.agent == nil, watchResult: true)
        }
    }

    /// Gathers the words visible in a window in the background and remembers them per app,
    /// so speech recognition can favour them.
    private func refreshHints(for target: Target?) {
        guard let target, !Safety.isExcluded(target) else { return }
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
        guard answering, let id = pending?.id else { return }
        Task { @MainActor [weak self] in
            guard let self, self.pending?.id == id else { return }
            let heard = await self.speech.stop()
            guard self.pending?.id == id else { return }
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

    /// Let the field handle Return, numbers and Esc while typing a free-form answer.
    private func typeAnswer() {
        guard let waiting = pending, !waiting.isPermission, !waiting.fromAutopilot, let target else { return }
        promptKeys = []
        escapeKey = nil
        notch.edit("Answer Midas", over: axFrame(target.window) ?? target.frame) { [weak self] text in
            guard let self, self.state == .working else { return }
            self.armEscape()
            guard self.pending != nil else {
                self.notch.show(.working, status: "Working", over: target.frame, canStop: true)
                return
            }
            self.notch.show(.waiting, title: "Waiting for you", over: target.frame, canStop: true)
            if let text {
                self.resolvePrompt(.spoken(text))
            } else {
                self.armPromptKeys(count: waiting.buttons.count)
            }
        }
    }

    // MARK: Local commands

    private func waitForAutopilotTurn() async throws {
        while autopilots.isActing {
            // If that auto-pilot is waiting on a question, answer "no" for it:
            // the command the user is giving right now comes first.
            dismissAutopilotPrompt()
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
                guard axSet(target.window, "AXMinimized", kCFBooleanTrue) else {
                    throw MidasError("This window can't be minimized.")
                }
                return ("Minimized", nil)
            case .scroll(let direction):
                let result = controller.scroll(nil, direction: direction, amount: 12, target, underPointer: true)
                guard result == "ok" else { throw MidasError(result) }
                return ("Scrolled \(direction)", nil)
            case .stopAutopilot:
                return ("No auto-pilot on this window", nil)
            }

            try Task.checkCancellation()
            let landed = controller.setFrame(frame, target)
            if landed == current && frame != current { throw MidasError("The window didn't move or resize.") }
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
}
