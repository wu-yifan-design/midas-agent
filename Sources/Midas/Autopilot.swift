import AppKit
import ApplicationServices

/// Runs auto-pilots: sustained tasks that keep watching one window and act when it changes.
/// Each marks its window with a gold frame and a notch showing the task, its status and a stop button.
///
/// An auto-pilot only wakes the model when the window's contents change, backs off while there is
/// nothing to do, and stops itself at a time limit and a model-call limit (see Config).
@MainActor
final class AutopilotManager {
    struct Session {
        let id: Int
        let target: Target
        let goal: String
        let mode: AutopilotMode
        let agent: Agent?
        let activity: WindowActivity
        let notch: WindowNotch
        let glow: AutopilotFrame
        let started: Date
        let deadline: Date
        let task: Task<Void, Never>
        var status: String
    }

    private(set) var sessions: [Session] = []
    private var nextID = 1
    private var actingID: Int?
    private var ticker: Timer?
    private var ticks = 0
    /// Where each session's window was last seen, so the notch and frame move only when it does.
    private var placed: [Int: CGRect] = [:]

    // Wiring supplied by the app.
    /// True when no foreground command or prompt is in the way.
    var isIdle: () -> Bool = { true }
    var confirm: (Safety.Risk, Target) async -> Bool = { _, _ in false }
    var ask: (String, [String], Target) async -> String? = { _, _, _ in nil }
    var screenDescription: (CGRect) -> String = { _ in "" }
    /// Sessions were added or removed.
    var onChange: () -> Void = {}
    var dismissPrompt: () -> Void = {}
    /// An auto-pilot ended: goal, app name, result, start time, actions taken.
    var onFinished: (Session, String) -> Void = { _, _ in }

    /// An auto-pilot finished one look at its window and did something: goal, app name, and the
    /// actions of that look alone. Recorded as it happens, because the full record is only written
    /// when the auto-pilot ends, and is lost if Midas quits before then.
    var onChecked: (String, String, [[String: Any]]) -> Void = { _, _, _ in }
    /// How many of each session's actions have been reported through `onChecked`.
    private var reported: [Int: Int] = [:]

    /// Only a session that can drive the Mac needs the exclusive turn.
    var isActing: Bool { actingID != nil }

    func start(_ request: AutopilotRequest, agent: Agent, target: Target) {
        start(request, agent: agent, alert: nil, target: target)
    }

    func start(_ alert: TextAlert, target: Target) {
        let request = AutopilotRequest(goal: "Find “\(alert.phrase)”", mode: .watch, interval: 5)
        start(request, agent: nil, alert: alert, target: target)
    }

    private func start(_ request: AutopilotRequest, agent: Agent?, alert: TextAlert?, target: Target) {
        stop(window: target.window, reason: "Replaced by a new auto-pilot")
        if sessions.count >= Config.maxAutopilots, let oldest = sessions.first {
            end(oldest.id, "Stopped: too many auto-pilots at once")
        }

        let id = nextID
        nextID += 1
        let frame = axFrame(target.window) ?? target.frame
        let notch = WindowNotch()
        notch.onStop = { [weak self] in self?.end(id, "Stopped by you") }
        let glow = AutopilotFrame()

        let hooks = AgentHooks(
            status: { [weak self] text in
                Task { @MainActor [weak self] in self?.setStatus(id, text) }
            },
            action: { [weak self] text in
                Task { @MainActor [weak self] in self?.setAction(id, text) }
            },
            frame: { _ in },
            confirm: { [weak self] risk in
                await self?.requestPermission(risk, target) ?? false
            },
            ask: { [weak self] question, options in
                await self?.requestAnswer(question, options, target)
            },
            offerAutopilot: { _, _ in false },
            stopAutopilot: { false }
        )
        let control = WatchControl(
            begin: { [weak self] in
                await self?.beginActing(id) ?? false
            },
            end: { [weak self] in
                await self?.endActing(id)
            }
        )

        let goal = request.goal
        let started = Date()
        let budget = WatchBudget(started: started, duration: Config.autopilotMaxSeconds,
                                 requests: Config.autopilotMaxModelCalls)
        let screen = screenDescription(frame)
        let activity = WindowActivity(target: target, interval: request.interval)
        let task = Task { @MainActor [weak self] in
            let result: String
            if let alert {
                result = await Self.watchText(alert, target: target, updates: activity.updates, deadline: budget.deadline)
            } else if let agent {
                result = await agent.watch(target: target, request: request, budget: budget, updates: activity.updates,
                                           screen: screen, hooks: hooks, control: control)
            } else { return }
            self?.end(id, result)
        }

        let session = Session(id: id, target: target, goal: goal, mode: request.mode,
                              agent: agent, activity: activity, notch: notch, glow: glow,
                              started: started, deadline: budget.deadline, task: task, status: "Watching")
        sessions.append(session)
        placed[id] = frame
        // The actions so far belong to the command that started it, which records them itself.
        reported[id] = agent?.steps.count
        // The frame goes just above the window and the notch just above the frame. Both stacked
        // on the window itself would leave the notch underneath, since each lands directly on it.
        glow.show(over: frame, above: target.windowID)
        let title = alert != nil ? "On device" : (request.mode == .watch ? "Read only" : "Auto-pilot")
        notch.show(.watching, title: title,
                   status: session.status, context: goal,
                   caption: caption(for: session), over: frame, floating: false, above: glow.windowNumber,
                   canStop: true, emphasized: true)
        startTicker()
        onChange()
    }

    /// Run AX reads away from AppKit, with no provider credentials or screenshot fallback.
    private nonisolated static func watchText(_ alert: TextAlert, target: Target,
                                              updates: AsyncStream<Void>, deadline: Date) async -> String {
        let ax = AXController()
        var unreadable = 0
        for await _ in updates {
            if Task.isCancelled { break }
            if Date() >= deadline { return Agent.timeLimit }
            if Safety.isExcluded(target) { return "Stopped: this app is excluded" }
            guard let found = ax.contains(alert, in: target) else {
                unreadable += 1
                if unreadable >= 3 { return "Stopped: window closed or unreadable" }
                continue
            }
            unreadable = 0
            if found { return "Done: Found “\(alert.phrase)”" }
        }
        return "Stopped"
    }

    /// Stops the auto-pilot on a window. Returns false when there was none.
    @discardableResult
    func stop(window: AXUIElement, reason: String) -> Bool {
        guard let session = sessions.first(where: { CFEqual($0.target.window, window) }) else { return false }
        end(session.id, reason)
        return true
    }

    func stopAll(reason: String) {
        for session in sessions { end(session.id, reason) }
    }

    // MARK: Internals

    private func end(_ id: Int, _ result: String) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let session = sessions.remove(at: index)
        placed[id] = nil
        reported[id] = nil
        session.task.cancel()
        session.activity.stop()
        // A different watch may finish while the acting pilot is waiting for consent.
        // Keep the exclusive turn until its task unwinds and gives focus back.
        if actingID == id { dismissPrompt() }
        session.glow.finish()
        session.notch.finish(result, mode: result.hasPrefix("Done") ? .done : .waiting)
        onFinished(session, result)
        if sessions.isEmpty {
            ticker?.invalidate()
            ticker = nil
        }
        onChange()
    }

    /// Checks that nothing else is driving the Mac and claims the turn, in one step on the main actor.
    private func beginActing(_ id: Int) -> Bool {
        guard let session = sessions.first(where: { $0.id == id }) else { return false }
        if session.mode == .watch { return true }
        guard isIdle(), actingID == nil else { return false }
        actingID = id
        showActing(id, true)
        return true
    }

    private func endActing(_ id: Int) {
        if actingID == id {
            actingID = nil
            showActing(id, false)
        }
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        guard let steps = session.agent?.steps else { return }
        let seen = reported[id] ?? 0
        reported[id] = steps.count
        // The agent drops its oldest actions past a limit, so the count can fall behind.
        let fresh = steps.count >= seen ? Array(steps[seen...]) : steps
        if !fresh.isEmpty { onChecked(session.goal, session.target.appName, fresh) }
    }

    /// The window shows whether its auto-pilot is only watching or has taken the controls.
    private func showActing(_ id: Int, _ acting: Bool) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        session.notch.setMode(acting ? .working : .watching)
        session.glow.setActing(acting)
    }

    private func setStatus(_ id: Int, _ text: String) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[index].status = text
        sessions[index].notch.setStatus(text)
    }

    private func setAction(_ id: Int, _ text: String) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[index].status = text
        sessions[index].notch.setAction(text)
    }

    private func requestPermission(_ risk: Safety.Risk, _ target: Target) async -> Bool {
        await confirm(risk, target)
    }

    private func requestAnswer(_ question: String, _ options: [String], _ target: Target) async -> String? {
        await ask(question, options, target)
    }

    /// The small print in the notch's panel: how long it has run and when it stops by itself.
    private func caption(for session: Session) -> String {
        let minutes = Int(Date().timeIntervalSince(session.started) / 60)
        let limit = Int(Config.autopilotMaxSeconds / 60)
        let elapsed = minutes < 1 ? "Just started" : "Running \(minutes) min"
        return "\(elapsed) · stops itself after \(limit) min"
    }

    /// Twenty times a second: keep each notch and frame on its window, and off screen when the
    /// window is. Once a second: refresh the details and the stacking order.
    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        ticks += 1
        let slow = ticks % 20 == 0
        for session in sessions {
            // Also stop a request or a prompt still in flight when the deadline arrives.
            if slow, Date() >= session.deadline {
                end(session.id, Agent.timeLimit)
                continue
            }
            guard let place = WindowPicker.place(of: session.target.windowID), place.onScreen else {
                session.notch.setVisible(false)
                session.glow.setVisible(false)
                continue
            }
            session.glow.setVisible(true)
            session.notch.setVisible(true)
            if placed[session.id] != place.frame {
                placed[session.id] = place.frame
                session.glow.place(over: place.frame)
                session.notch.place(over: place.frame)
            }
            if slow {
                session.glow.refreshVisibility()
                session.notch.setCaption(caption(for: session))
                // Raising the window puts it above its own frame and notch; put them back,
                // frame first, because the notch is stacked on the frame.
                session.glow.restack()
                session.notch.restack()
            }
        }
    }
}
