import AppKit
import ApplicationServices

/// First-run checklist: the permissions Midas needs, each with a live status and a button to fix it,
/// plus a connection test and a plain statement of what leaves the Mac.
@MainActor
final class SetupWindow: NSObject, NSWindowDelegate {
    private struct Item {
        let title: String
        let detail: String
        let button: String
    }

    private let items = [
        Item(title: "Accessibility",
             detail: "Required. Lets Midas read and press the controls of the window you point at.",
             button: "Grant…"),
        Item(title: "Microphone",
             detail: "Required for voice. Midas listens only while you hold the hotkey.",
             button: "Allow…"),
        Item(title: "Speech Recognition",
             detail: "Required for voice. Turns what you say into text.",
             button: "Allow…"),
        Item(title: "Screen Recording",
             detail: "Optional. For windows with no readable controls, Midas looks at a screenshot. Restart Midas after granting.",
             button: "Grant…"),
        Item(title: "Model API",
             detail: "Not tested yet.",
             button: "Set up…"),
    ]
    private let connectionRow = 4
    private let speechRow = 2

    /// Supplied by the app: one line saying which speech engine is in use.
    var speechStatus: () -> String = { "" }
    /// Opens Settings on the model connection. The Model row's button.
    var openSettings: () -> Void = {}
    /// Speech Recognition just became allowed, so the on-device engine can try again.
    var onSpeechAllowed: () -> Void = {}
    private var speechWasAllowed = false

    private var window: NSWindow?
    private var statusLabels: [NSTextField] = []
    private var detailLabels: [NSTextField] = []
    private var rowButtons: [NSButton] = []
    private var timer: Timer?

    func show() {
        if window == nil { build() }
        refresh()
        testConnection()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        Config.setupDone = true
    }

    // MARK: Layout

    private func build() {
        let width: CGFloat = 600
        let margin: CGFloat = 32
        let headerHeight: CGFloat = 178
        let headingHeight: CGFloat = 54
        let rowHeight: CGFloat = 58
        let footerHeight: CGFloat = 146
        let height = headerHeight + headingHeight + CGFloat(items.count) * rowHeight + footerHeight

        // The site's stage: one near-black sheet from the title bar down, in dark appearance so
        // the standard buttons sit on it properly.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Midas Setup"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = Brand.ink
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.delegate = self
        let content = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))

        func rule(at y: CGFloat) {
            let line = NSView(frame: NSRect(x: margin, y: y, width: width - 2 * margin, height: 1))
            line.wantsLayer = true
            line.layer?.backgroundColor = Brand.rule.cgColor
            content.addSubview(line)
        }

        // Header: the lock-up on the left (wordmark in gold, "Agent" in pixel type under its right
        // end, three pixel dots under its left), the marble hand on the right.
        let markWidth: CGFloat = 196
        let markHeight = (markWidth * 143 / 412).rounded()
        let markTop: CGFloat = 46
        if let wordmark = Brand.image("wordmark") {
            let view = NSImageView(frame: NSRect(x: margin, y: height - markTop - markHeight,
                                                 width: markWidth, height: markHeight))
            view.image = Brand.tinted(wordmark, size: view.frame.size)
            view.setAccessibilityLabel("Midas")
            content.addSubview(view)
        } else {
            // The bundle's art is missing: say the name in type instead.
            let name = NSTextField(labelWithString: "Midas")
            name.font = Brand.serif(54, weight: .medium)
            name.textColor = Gold.light
            name.frame = NSRect(x: margin, y: height - markTop - markHeight, width: markWidth, height: markHeight)
            content.addSubview(name)
        }
        let agentWidth = (markWidth * 0.27).rounded()
        let agentHeight = (agentWidth * 103 / 308).rounded()
        let agentTop = markTop + markHeight + 10
        if let agent = Brand.image("agent") {
            let view = NSImageView(frame: NSRect(x: margin + markWidth - agentWidth, y: height - agentTop - agentHeight,
                                                 width: agentWidth, height: agentHeight))
            view.image = Brand.tinted(agent, size: view.frame.size, color: Brand.marble.withAlphaComponent(0.92))
            view.setAccessibilityLabel("Agent")
            content.addSubview(view)
        }
        for index in 0..<3 {
            let dot = NSView(frame: NSRect(x: margin + 2 + CGFloat(index) * 9, y: height - agentTop - 11,
                                           width: 4, height: 4))
            dot.wantsLayer = true
            dot.layer?.backgroundColor = Gold.base.cgColor
            content.addSubview(dot)
        }
        if let hand = Brand.image("hand") {
            let handHeight: CGFloat = 166
            let handWidth = (handHeight * 770 / 980).rounded()
            let view = NSImageView(frame: NSRect(x: width - margin - handWidth, y: height - 8 - handHeight,
                                                 width: handWidth, height: handHeight))
            view.image = hand
            view.imageScaling = .scaleProportionallyUpOrDown
            view.setAccessibilityElement(false)
            content.addSubview(view)
        }
        rule(at: height - headerHeight)

        let heading = NSTextField(labelWithString:
            "Hold \(Config.talkHotKey.title), point at a window, say what you want, release.")
        // As large as the longest hotkey name allows on one line.
        heading.font = Brand.serif(20.5, weight: .medium)
        heading.allowsDefaultTighteningForTruncation = true
        heading.textColor = Brand.marble
        heading.frame = NSRect(x: margin, y: height - headerHeight - 44, width: width - 2 * margin, height: 32)
        content.addSubview(heading)

        var y = height - headerHeight - headingHeight
        for (index, item) in items.enumerated() {
            y -= rowHeight

            let status = NSTextField(labelWithString: "○")
            status.font = .systemFont(ofSize: 16)
            status.textColor = Brand.quiet
            status.frame = NSRect(x: margin, y: y + 23, width: 24, height: 24)
            content.addSubview(status)
            statusLabels.append(status)

            let title = NSTextField(labelWithString: item.title)
            title.font = Brand.sans(13, weight: .semibold)
            title.textColor = Brand.marble
            title.frame = NSRect(x: margin + 30, y: y + 31, width: 370, height: 18)
            content.addSubview(title)

            let detail = NSTextField(wrappingLabelWithString: item.detail)
            detail.font = Brand.sans(11)
            detail.textColor = Brand.quiet
            detail.frame = NSRect(x: margin + 30, y: y, width: 392, height: 30)
            content.addSubview(detail)
            detailLabels.append(detail)

            let button = NSButton(title: item.button, target: self, action: #selector(rowButton(_:)))
            button.tag = index
            button.frame = NSRect(x: width - margin - 92, y: y + 16, width: 96, height: 30)
            content.addSubview(button)
            rowButtons.append(button)

            rule(at: y - 7)
        }

        let privacy = NSTextField(wrappingLabelWithString:
            "What leaves this Mac: when you run a command, the visible text of the window you pointed at "
            + "(and a screenshot, if it has no readable controls) is sent to the model provider you chose in Settings with your "
            + "command. Speech is transcribed on this Mac when on-device recognition is available; "
            + "otherwise Apple's servers transcribe it. Midas keeps a local activity log in "
            + "~/Library/Logs/Midas and asks before risky actions such as delete, send or pay.")
        privacy.font = Brand.sans(11)
        privacy.textColor = Brand.quiet
        privacy.frame = NSRect(x: margin, y: 54, width: width - 2 * margin, height: 72)
        content.addSubview(privacy)

        let done = NSButton(title: "Done", target: self, action: #selector(doneButton))
        done.keyEquivalent = "\r"
        done.bezelColor = Gold.base
        done.frame = NSRect(x: width - margin - 92, y: 14, width: 96, height: 30)
        content.addSubview(done)

        window.contentView = content
        self.window = window
    }

    // MARK: Status

    private func refresh() {
        let states = [
            AXIsProcessTrusted(),
            SpeechListener.microphoneAllowed,
            SpeechListener.speechAllowed,
            Capture.hasPermission,
        ]
        for (index, granted) in states.enumerated() where index < statusLabels.count {
            mark(index, granted)
        }
        if speechRow < detailLabels.count {
            detailLabels[speechRow].stringValue = "Required for voice. " + speechStatus()
        }
        let speechAllowed = SpeechListener.speechAllowed
        if speechAllowed && !speechWasAllowed { onSpeechAllowed() }
        speechWasAllowed = speechAllowed
    }

    private func mark(_ row: Int, _ ok: Bool) {
        guard row < statusLabels.count else { return }
        statusLabels[row].stringValue = ok ? "✓" : "○"
        statusLabels[row].textColor = ok ? Gold.light : Brand.quiet
    }

    // MARK: Actions

    @objc private func rowButton(_ sender: NSButton) {
        switch sender.tag {
        case 0:
            AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            openPrivacyPane("Privacy_Accessibility")
        case 1:
            if SpeechListener.microphoneUndecided {
                SpeechListener.requestMicrophone()
            } else {
                openPrivacyPane("Privacy_Microphone")
            }
        case 2:
            if SpeechListener.speechUndecided {
                SpeechListener.requestSpeech()
            } else {
                openPrivacyPane("Privacy_SpeechRecognition")
            }
        case 3:
            CGRequestScreenCaptureAccess()
            openPrivacyPane("Privacy_ScreenCapture")
        default:
            openSettings()
        }
    }

    @objc private func doneButton() {
        window?.close()
    }

    private func openPrivacyPane(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Runs the connection check again. No-op until the window is on screen.
    func retestConnection() {
        guard window?.isVisible == true else { return }
        testConnection()
    }

    private func testConnection() {
        guard connectionRow < detailLabels.count else { return }
        let row = connectionRow
        let apiKey = Config.apiKey
        if apiKey != nil { detailLabels[row].stringValue = "Testing \(Config.baseURL)…" }
        let model = Config.model
        Task { @MainActor [weak self] in
            let health = await Agent.checkConnection(apiKey: apiKey, model: model)
            guard let self, row < self.detailLabels.count else { return }
            self.detailLabels[row].stringValue = health.message
            self.mark(row, health.kind == .ready)
        }
    }
}
