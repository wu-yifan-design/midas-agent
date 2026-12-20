import AppKit
import QuartzCore

/// Midas's status display: a black notch that hangs from the middle of a window's top edge, the way
/// the camera housing hangs from a MacBook's screen. Its one row keeps what was asked on the left
/// and what is happening right now on the right, with the stop button at the end. It unfolds a
/// panel (the whole request, the current action, a step count) when the pointer rests on it, and
/// turns to gold when the command is done. Only explicit text entry takes keyboard focus.
@MainActor
final class WindowNotch: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    enum Mode {
        /// The hotkey is held and Midas is hearing a command.
        case listening
        /// Midas is talking to the model or acting on the window.
        case working
        /// An auto-pilot is watching the window, with nothing to do right now.
        case watching
        /// Waiting for the user (a prompt is showing, or a command is being typed).
        case waiting
        case done
        case problem
    }

    var onStop: (() -> Void)?

    private let panel = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 48),
                                styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
    private let content = NotchContentView()
    private let glyph = NotchGlyph(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
    private let titleLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let contextLabel = NSTextField(wrappingLabelWithString: "")
    private let actionBox = FlippedView()
    private let actionLabel = NSTextField(labelWithString: "")
    private let counterLabel = NSTextField(labelWithString: "")
    private let captionLabel = NSTextField(labelWithString: "")
    private let stopButton = NSButton()
    private let input = NSTextField()
    private var onInput: ((String?) -> Void)?
    var isEditing: Bool { onInput != nil }

    private var configured = false
    private var mode = Mode.waiting
    /// Left of the row: what was asked. It stays put while the status beside it changes.
    private var title = ""
    /// Right of the row: what is happening now, in a word or two.
    private var status = ""
    /// The panel's opening lines: the request in full, or an auto-pilot's goal.
    private var context = ""
    /// The panel's small print.
    private var caption = ""
    /// The model's latest action, and how many it has taken since the notch was shown.
    private var action = ""
    private var actionCount = 0
    /// The title is set in gold (an auto-pilot's name).
    private var accent = false
    /// The notch has turned to gold, so what is on it is set in ink.
    private var gilded = false
    private var maxLines = 1
    private var expanded = false
    /// The widest the folded notch has been since it was shown. It does not shrink back while a
    /// command runs, or it would twitch with every change of status.
    private var widest: CGFloat = 0
    private var anchor: CGRect?
    private var floating = true
    private var relativeTo: CGWindowID = 0
    private var generation = 0
    /// Where the panel is heading (it may still be animating there), in AppKit screen coordinates.
    private var targetFrame = NSRect.zero
    private var hoverTimer: Timer?
    private var hoverMisses = 0

    private static let textFont = Brand.sans(15, weight: .medium)
    private static let accentFont = Brand.sans(15, weight: .semibold)
    private static let statusFont = Brand.sans(14)
    private static let logFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private let row: CGFloat = 42
    private let expandedWidth: CGFloat = 400
    /// How far below the window's top edge the lock-in wave starts: the middle of the notch.
    static let waveOriginDepth: CGFloat = 21

    /// A nonactivating panel can accept text without switching the frontmost application.
    func edit(_ placeholder: String, over frame: CGRect, completion: @escaping (String?) -> Void) {
        guard !isEditing else { return }
        configureOnce()
        onInput = completion
        input.stringValue = ""
        input.placeholderString = placeholder
        input.isHidden = false
        panel.acceptsTyping = true
        panel.becomesKeyOnlyIfNeeded = false
        show(.waiting, status: "↵", over: frame)
        panel.makeKeyAndOrderFront(nil)
        guard panel.makeFirstResponder(input) else { return cancelEditing() }
    }

    func cancelEditing() { endInput(nil) }

    private func endInput(_ text: String?) {
        guard let completion = onInput else { return }
        onInput = nil
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
        panel.acceptsTyping = false
        panel.becomesKeyOnlyIfNeeded = true
        input.stringValue = ""
        input.isHidden = true
        completion(text)
    }

    func windowDidResignKey(_ notification: Notification) { cancelEditing() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard isEditing, !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            let value = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
            endInput(value.isEmpty ? nil : value)
        case #selector(NSResponder.cancelOperation(_:)):
            cancelEditing()
        default: return false
        }
        return true
    }

    /// Shows the notch on a window. `axFrame` is the window's frame in top-left screen coordinates;
    /// nil hangs the notch from the top of the main screen instead.
    ///
    /// A floating notch stays above everything. Otherwise it sits just above window `windowID` in
    /// the stacking order, so it disappears behind whatever covers that window. `emphasized` gives
    /// the notch a gold rim and glow and sets its title in gold. A notch with a `context` or a
    /// `caption` unfolds its panel under the pointer.
    func show(_ mode: Mode, title: String = "", status: String = "", context: String = "",
              caption: String = "", over axFrame: CGRect?, floating: Bool = true,
              above windowID: CGWindowID = 0, canStop: Bool = false, emphasized: Bool = false) {
        configureOnce()
        generation += 1
        self.mode = mode
        self.title = title
        self.status = status
        self.context = context
        self.caption = caption
        self.floating = floating
        action = ""
        actionCount = 0
        accent = emphasized
        widest = 0
        maxLines = 1
        relativeTo = windowID
        anchor = axFrame
        expanded = false
        stopButton.isHidden = !canStop
        content.shape.emphasized = emphasized
        setGilded(false, animated: false)
        panel.level = floating ? NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1) : .normal
        glyph.set(mode)
        restoreAlpha()
        relayout(animated: true)
        restack()
    }

    func setTitle(_ title: String) {
        guard self.title != title else { return }
        self.title = title
        if panel.isVisible { relayout(animated: true) }
    }

    func setStatus(_ status: String) {
        guard self.status != status else { return }
        self.status = status
        crossfade(statusLabel)
        if panel.isVisible { relayout(animated: true) }
    }

    /// The model took an action: it becomes the status, and the panel's log line counts it.
    func setAction(_ action: String) {
        self.action = action
        actionCount += 1
        if status != action {
            status = action
            crossfade(statusLabel)
        }
        if panel.isVisible { relayout(animated: true) }
    }

    func setCaption(_ caption: String) {
        guard self.caption != caption else { return }
        self.caption = caption
        if expanded { relayout(animated: false) }
    }

    func setMode(_ mode: Mode) {
        guard self.mode != mode else { return }
        self.mode = mode
        glyph.set(mode)
    }

    /// Follows the window when it moves.
    func place(over axFrame: CGRect?) {
        guard anchor != axFrame else { return }
        anchor = axFrame
        if panel.isVisible { relayout(animated: false) }
    }

    /// Puts the notch back just above its window (or in front, when floating).
    func restack() {
        if floating || relativeTo == 0 {
            panel.orderFrontRegardless()
        } else {
            panel.order(.above, relativeTo: Int(relativeTo))
        }
    }

    /// Replaces what the notch shows with a closing message, then removes it. A command that is
    /// done turns the notch to gold; anything else stays black.
    func finish(_ message: String, mode: Mode, after delay: TimeInterval = 8) {
        configureOnce()
        self.mode = mode
        title = message
        status = ""
        context = ""
        caption = ""
        action = ""
        accent = false
        widest = 0
        maxLines = 4
        expanded = false
        stopButton.isHidden = true
        glyph.set(mode)
        restoreAlpha()
        setGilded(mode == .done, animated: true)
        relayout(animated: true)
        if !panel.isVisible { restack() }
        generation += 1
        let mine = generation
        // Captures the notch strongly on purpose: an auto-pilot's owner lets go of it right after
        // this call, and the closing message has to stay up until the delay has passed.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard self.generation == mine else { return }
            self.fadeOut()
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard self.generation == mine else { return }
            self.panel.orderOut(nil)
            self.panel.alphaValue = 1
        }
    }

    func hide() {
        generation += 1
        expanded = false
        endHover()
        panel.orderOut(nil)
        panel.alphaValue = 1
    }

    /// Takes the notch off screen without ending it (the window is minimized or on another Space).
    func setVisible(_ visible: Bool) {
        if visible {
            guard !panel.isVisible else { return }
            relayout(animated: false)
            restack()
            glyph.set(mode)
        } else {
            panel.orderOut(nil)
        }
    }

    private var hasPanel: Bool { !context.isEmpty || !caption.isEmpty }

    private func hoverBegan() {
        guard !expanded, panel.isVisible, hasPanel else { return }
        expanded = true
        hoverMisses = 0
        relayout(animated: true)
        hoverTimer?.invalidate()
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkHover() }
        }
    }

    /// Folds the panel away once the pointer has been outside the unfolded notch for two checks
    /// in a row. Measured against where the notch is heading, not where an animation has got to.
    private func checkHover() {
        guard expanded, panel.isVisible else { return endHover() }
        if targetFrame.contains(NSEvent.mouseLocation) {
            hoverMisses = 0
            return
        }
        hoverMisses += 1
        guard hoverMisses >= 2 else { return }
        endHover()
        expanded = false
        relayout(animated: true)
    }

    private func endHover() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        hoverMisses = 0
    }

    @objc private func stopPressed() {
        onStop?()
    }

    private func configureOnce() {
        guard !configured else { return }
        configured = true

        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The shape draws its own shadow; a window shadow would outline the transparent margin.
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.delegate = self
        input.delegate = self
        input.isHidden = true
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.font = Self.textFont
        input.textColor = .white
        input.cell?.usesSingleLineMode = true
        input.cell?.isScrollable = true
        input.setAccessibilityLabel("Midas command or answer")
        content.stage.addSubview(input)

        // Only "entered" is taken from the tracking area. Leaving is decided by where the pointer
        // is (see `checkHover`), because enter and exit events arrive in bursts while the panel
        // is resizing under the pointer, and acting on each one makes the notch flap open and shut.
        content.onHover = { [weak self] inside in
            if inside { self?.hoverBegan() }
        }

        titleLabel.isSelectable = false
        statusLabel.isSelectable = false
        // Its own layer, so a change of status can fade across instead of snapping.
        statusLabel.wantsLayer = true

        contextLabel.font = Brand.sans(13)
        contextLabel.textColor = NSColor(calibratedWhite: 1, alpha: 0.72)
        contextLabel.maximumNumberOfLines = 4
        contextLabel.cell?.truncatesLastVisibleLine = true
        contextLabel.isSelectable = false

        // The log line: the action being taken, set like a line of terminal output.
        actionBox.wantsLayer = true
        actionBox.layer?.backgroundColor = NSColor(calibratedWhite: 1, alpha: 0.07).cgColor
        actionBox.layer?.cornerRadius = 7
        actionLabel.font = Self.logFont
        actionLabel.textColor = NSColor(calibratedWhite: 1, alpha: 0.82)
        actionLabel.lineBreakMode = .byTruncatingTail
        actionLabel.isSelectable = false
        counterLabel.font = Self.logFont
        counterLabel.textColor = NSColor(calibratedWhite: 1, alpha: 0.45)
        counterLabel.alignment = .right
        counterLabel.isSelectable = false
        actionBox.addSubview(actionLabel)
        actionBox.addSubview(counterLabel)

        captionLabel.font = Brand.sans(12)
        captionLabel.textColor = NSColor(calibratedWhite: 1, alpha: 0.5)
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.isSelectable = false

        // Quiet until it is needed: a red square on a dim disc, which grows a label when the notch
        // unfolds. It stays in the row and keeps its right edge, so it is never moved out from
        // under a pointer that is on its way to it.
        if let image = NSImage(systemSymbolName: "stop.fill", accessibilityDescription: "Stop") {
            stopButton.image = image.withSymbolConfiguration(.init(pointSize: 10, weight: .bold))
        }
        // The leading space keeps the label off the square.
        stopButton.attributedTitle = NSAttributedString(string: " Stop", attributes: [
            .font: Brand.sans(13, weight: .medium), .foregroundColor: NSColor.white,
        ])
        stopButton.imageHugsTitle = true
        stopButton.isBordered = false
        stopButton.contentTintColor = NSColor(calibratedRed: 1, green: 0.42, blue: 0.37, alpha: 1)
        stopButton.wantsLayer = true
        stopButton.layer?.backgroundColor = NSColor(calibratedWhite: 1, alpha: 0.14).cgColor
        stopButton.layer?.cornerRadius = 13
        stopButton.target = self
        stopButton.action = #selector(stopPressed)
        stopButton.toolTip = "Stop"

        content.stage.addSubview(glyph)
        content.stage.addSubview(titleLabel)
        content.stage.addSubview(statusLabel)
        content.stage.addSubview(contextLabel)
        content.stage.addSubview(actionBox)
        content.stage.addSubview(captionLabel)
        content.stage.addSubview(stopButton)
        panel.contentView = content
    }

    private func attributedTitle() -> NSAttributedString {
        let color = gilded ? Brand.ink : (accent ? Gold.light : NSColor.white)
        return NSAttributedString(string: title, attributes: [
            .font: accent ? Self.accentFont : Self.textFont, .foregroundColor: color,
        ])
    }

    /// The status is the quieter of the two, unless it has the row to itself.
    private func attributedStatus() -> NSAttributedString {
        let alone = title.isEmpty
        return NSAttributedString(string: status, attributes: [
            .font: alone ? Self.textFont : Self.statusFont,
            .foregroundColor: NSColor(calibratedWhite: 1, alpha: alone ? 1 : 0.58),
        ])
    }

    /// One line that ends in an ellipsis when it does not fit. A label showing an attributed string
    /// takes its line breaking and alignment from the string's paragraph style, not from the label.
    private static func oneLine(_ string: NSAttributedString, alignment: NSTextAlignment = .left) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = alignment
        let line = NSMutableAttributedString(attributedString: string)
        line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
        return line
    }

    /// Sizes the notch for what it shows and hangs it from the middle of the window's top edge.
    private func relayout(animated: Bool) {
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        // With no window, hang from the bottom of the menu bar on the main screen.
        var window = anchor ?? mainBounds
        if anchor == nil, let screen = NSScreen.screens.first {
            let visible = screen.visibleFrame
            window = CGRect(x: visible.minX, y: mainBounds.height - visible.maxY,
                            width: visible.width, height: visible.height)
        }

        let padX: CGFloat = 16
        let glyphSize: CGFloat = 20
        let buttonHeight: CGFloat = 26
        let showPanel = expanded && hasPanel
        let hasStop = !stopButton.isHidden
        // Unfolded, the stop button carries its label.
        let stopWidth: CGFloat = showPanel ? 74 : buttonHeight
        let trailing: CGFloat = hasStop ? 12 + stopWidth + 12 : padX
        let leading = padX + glyphSize + 10
        let chrome = leading + trailing
        let limit = max(showPanel ? expandedWidth : 0, min(580, window.width - 160))
        let budget = max(100, limit - chrome)

        // The status takes what it needs, up to nearly half the row; the title gets the rest.
        // Both are one line that truncates while Midas works; a closing message may wrap.
        let titleString = attributedTitle()
        let statusString = attributedStatus()
        let titleNatural = title.isEmpty ? 0 : ceil(titleString.size().width) + 6
        let statusNatural = status.isEmpty ? 0 : ceil(statusString.size().width) + 6
        let between: CGFloat = titleNatural > 0 && statusNatural > 0 ? 18 : 0
        let statusWidth = min(statusNatural, max(budget * 0.45, budget - titleNatural - between))
        var titleWidth = min(titleNatural, budget - statusWidth - between)
        var textHeight: CGFloat = 19
        let wraps = titleNatural > budget && maxLines > 1 && statusNatural == 0
        titleLabel.attributedStringValue = wraps ? titleString : Self.oneLine(titleString)
        statusLabel.attributedStringValue = Self.oneLine(statusString, alignment: titleNatural > 0 ? .right : .left)
        titleLabel.cell?.wraps = wraps
        titleLabel.cell?.usesSingleLineMode = !wraps
        titleLabel.cell?.truncatesLastVisibleLine = true
        titleLabel.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
        titleLabel.maximumNumberOfLines = wraps ? maxLines : 1
        if wraps {
            let fitted = titleLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: budget, height: 200))
            titleWidth = budget
            textHeight = ceil(fitted?.height ?? 34)
        }

        let headerHeight = max(row, textHeight + 22)
        let folded = max(150, chrome + titleWidth + between + statusWidth)
        if !showPanel { widest = max(widest, folded) }
        var bodyWidth = max(folded, min(widest, max(150, limit)))
        if showPanel { bodyWidth = max(bodyWidth, expandedWidth) }
        if isEditing {
            bodyWidth = min(480, max(240, window.width - 32))
            input.frame = NSRect(x: leading, y: 10, width: bodyWidth - chrome - 34, height: 23)
        }

        // The stage is flipped: y runs down from the window's top edge.
        glyph.frame = NSRect(x: padX, y: (row - glyphSize) / 2, width: glyphSize, height: glyphSize)
        titleLabel.frame = NSRect(x: leading, y: (headerHeight - textHeight) / 2 - 0.5,
                                  width: titleWidth, height: textHeight)
        // Alone, the status sits where the title would. Otherwise it keeps to the right-hand end,
        // so the title does not move when it changes.
        let statusX = titleNatural > 0 || isEditing ? bodyWidth - trailing - statusWidth : leading
        statusLabel.frame = NSRect(x: statusX, y: (row - 19) / 2 - 0.5, width: statusWidth, height: 19)
        stopButton.imagePosition = showPanel ? .imageLeading : .imageOnly
        stopButton.frame = NSRect(x: bodyWidth - 12 - stopWidth, y: (row - buttonHeight) / 2,
                                  width: stopWidth, height: buttonHeight)

        // The panel: the request in full (when the row does not already show all of it), the
        // action being taken with a count of the steps so far, and the small print.
        var bottom = headerHeight
        let inner = bodyWidth - 2 * padX
        let showContext = showPanel && !context.isEmpty && (context != title || titleNatural > titleWidth)
        contextLabel.isHidden = !showContext
        if showContext {
            contextLabel.stringValue = context
            let size = contextLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: inner, height: 400))
            let height = ceil(size?.height ?? 18)
            contextLabel.frame = NSRect(x: padX, y: bottom, width: inner, height: height)
            bottom += height + 10
        }
        actionBox.isHidden = !showPanel
        if showPanel {
            let boxHeight: CGFloat = 28
            let count = actionCount > 0 ? "step \(actionCount)" : ""
            let countWidth = count.isEmpty ? 0 : ceil((count as NSString).size(withAttributes: [.font: Self.logFont]).width) + 6
            actionBox.frame = NSRect(x: padX - 4, y: bottom, width: inner + 8, height: boxHeight)
            actionLabel.stringValue = "› " + (action.isEmpty ? status : action)
            counterLabel.stringValue = count
            actionLabel.frame = NSRect(x: 10, y: 6, width: inner + 8 - 20 - countWidth - (count.isEmpty ? 0 : 8), height: 16)
            counterLabel.frame = NSRect(x: inner + 8 - 10 - countWidth, y: 6, width: countWidth, height: 16)
            bottom += boxHeight
        }
        let showCaption = showPanel && !caption.isEmpty
        captionLabel.isHidden = !showCaption
        if showCaption {
            captionLabel.stringValue = caption
            captionLabel.frame = NSRect(x: padX, y: bottom + 9, width: inner, height: 16)
            bottom += 9 + 16
        }
        let bodyHeight = showPanel ? bottom + 14 : headerHeight
        content.stageSize = NSSize(width: bodyWidth, height: bodyHeight)

        let side = NotchShapeView.margin + NotchShapeView.ear
        let width = bodyWidth + 2 * side
        let height = bodyHeight + NotchShapeView.margin
        let frame = NSRect(x: (window.midX - width / 2).rounded(), y: mainBounds.height - window.minY - height,
                           width: width, height: height)
        targetFrame = frame

        if !panel.isVisible {
            // Grow out of the edge rather than appearing at full size.
            let seed = NSRect(x: frame.midX - 50, y: frame.maxY - 18, width: 100, height: 18)
            panel.alphaValue = 1
            panel.setFrame(animated ? seed : frame, display: true)
            content.reposition()
            if animated { move(to: frame, duration: 0.32) }
        } else {
            move(to: frame, duration: animated ? 0.28 : 0)
        }
    }

    // Kept synchronous: inside an async context the compiler picks AppKit's async animation API instead.
    // A zero duration still goes through the animator, so it replaces a resize that is under way.
    private func move(to frame: NSRect, duration: TimeInterval) {
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = still ? 0 : duration
        NSAnimationContext.current.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 1.15, 0.35, 1)
        panel.animator().setFrame(frame, display: true)
        NSAnimationContext.endGrouping()
        if duration == 0 || still { content.reposition() }
    }

    /// Lets the label's next change of text fade across.
    private func crossfade(_ label: NSTextField) {
        guard panel.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.16
        label.layer?.add(fade, forKey: "swap")
    }

    /// Turns the notch to gold or back to black. Going to gold, the gold comes in from the left.
    /// The closing words need no fade of their own: they are set in ink, which does not show on
    /// the black, so they appear as the gold reaches them.
    private func setGilded(_ gilded: Bool, animated: Bool) {
        self.gilded = gilded
        let moving = gilded && animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        content.shape.setGilded(gilded, animated: moving)
    }

    /// Cancels a fade that is under way (a new command arrived while the last result was leaving).
    private func restoreAlpha() {
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        panel.animator().alphaValue = 1
        NSAnimationContext.endGrouping()
    }

    private func fadeOut() {
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0.22
        panel.animator().alphaValue = 0
        NSAnimationContext.endGrouping()
    }
}

/// A view whose y axis runs downward, so content hangs from the top edge.
class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// The notch panel's content: the black shape, and a stage of fixed size that stays centred under
/// the top edge while the panel grows or shrinks around it. Reports when the pointer enters the
/// black body, even while another app is active.
final class NotchContentView: FlippedView {
    var onHover: ((Bool) -> Void)?
    let shape = NotchShapeView()
    let stage = FlippedView()
    var stageSize = NSSize.zero {
        didSet { reposition() }
    }

    private let clip = FlippedView()
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        shape.frame = bounds
        shape.autoresizingMask = [.width, .height]
        addSubview(shape)
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        clip.addSubview(stage)
        addSubview(clip)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        reposition()
    }

    /// The stage keeps its final size; the clip is whatever of the black body is showing right now.
    func reposition() {
        let side = NotchShapeView.margin + NotchShapeView.ear
        clip.frame = NSRect(x: side, y: 0, width: max(0, bounds.width - 2 * side),
                            height: max(0, bounds.height - NotchShapeView.margin))
        stage.frame = NSRect(x: (clip.bounds.width - stageSize.width) / 2, y: 0,
                             width: stageSize.width, height: stageSize.height)
    }

    /// Tracks the black body only, not the transparent room around it for the shadow.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: clip.frame, options: [.mouseEnteredAndExited, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHover?(false)
    }
}

/// Draws the notch: flat along the window's top edge, flaring into it with two small concave
/// shoulders, rounded at the bottom.
final class NotchShapeView: NSView {
    /// Transparent room left, right and below, for the shadow and glow.
    static let margin: CGFloat = 16
    /// Width of each concave shoulder.
    static let ear: CGFloat = 10
    private static let radius: CGFloat = 17

    var emphasized = false {
        didSet {
            guard emphasized != oldValue else { return }
            restyle()
            needsDisplay = true
        }
    }

    /// How much of the notch has turned to gold: 0 is black, 1 is gold all over, and in between
    /// the gold has come in from the left that far.
    private var wash: CGFloat = 0
    private var gilded = false
    private var washTimer: Timer?
    private var washStarted: CFTimeInterval = 0
    private static let washDuration: CFTimeInterval = 0.6

    /// Turns the notch to gold (a command is done) or back to black. Animated, the gold sweeps in
    /// from the left behind a soft edge.
    func setGilded(_ gilded: Bool, animated: Bool) {
        washTimer?.invalidate()
        washTimer = nil
        self.gilded = gilded
        restyle()
        wash = gilded && !animated ? 1 : 0
        needsDisplay = true
        guard gilded, animated else { return }
        washStarted = CACurrentMediaTime()
        washTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.stepWash() }
        }
    }

    private func stepWash() {
        guard washTimer != nil else { return }
        let progress = min(1, (CACurrentMediaTime() - washStarted) / Self.washDuration)
        // Fast at first, then settling.
        wash = CGFloat(1 - pow(1 - progress, 3))
        needsDisplay = true
        if progress >= 1 {
            washTimer?.invalidate()
            washTimer = nil
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // Redraw on every step of an animated resize, so the shape grows smoothly.
        layerContentsRedrawPolicy = .duringViewResize
        layer?.shadowOffset = CGSize(width: 0, height: -3)
        restyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layer?.shadowPath = outline().cgPath
        needsDisplay = true
    }

    private func restyle() {
        layer?.removeAnimation(forKey: "breathe")
        if emphasized {
            layer?.shadowColor = OverlayView.gold.cgColor
            layer?.shadowRadius = 9
            layer?.shadowOpacity = 0.85
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            let breathe = CABasicAnimation(keyPath: "shadowOpacity")
            breathe.fromValue = 0.35
            breathe.toValue = 0.95
            breathe.duration = 1.6
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer?.add(breathe, forKey: "breathe")
        } else if gilded {
            layer?.shadowColor = Gold.deep.cgColor
            layer?.shadowRadius = 9
            layer?.shadowOpacity = 0.55
        } else {
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowRadius = 7
            layer?.shadowOpacity = 0.4
        }
    }

    private func outline() -> NSBezierPath {
        let margin = Self.margin, ear = Self.ear
        let top = bounds.height
        let left = margin, right = bounds.width - margin, bottom = margin
        let radius = min(Self.radius, max(1, (top - bottom - ear) / 2), max(1, (right - left) / 2 - ear))

        let path = NSBezierPath()
        path.move(to: NSPoint(x: left, y: top))
        path.curve(to: NSPoint(x: left + ear, y: top - ear),
                   controlPoint1: NSPoint(x: left + ear, y: top), controlPoint2: NSPoint(x: left + ear, y: top))
        path.line(to: NSPoint(x: left + ear, y: bottom + radius))
        path.appendArc(withCenter: NSPoint(x: left + ear + radius, y: bottom + radius), radius: radius,
                       startAngle: 180, endAngle: 270)
        path.line(to: NSPoint(x: right - ear - radius, y: bottom))
        path.appendArc(withCenter: NSPoint(x: right - ear - radius, y: bottom + radius), radius: radius,
                       startAngle: 270, endAngle: 360)
        path.line(to: NSPoint(x: right - ear, y: top - ear))
        path.curve(to: NSPoint(x: right, y: top),
                   controlPoint1: NSPoint(x: right - ear, y: top), controlPoint2: NSPoint(x: right - ear, y: top))
        path.close()
        return path
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = outline()
        NSColor.black.setFill()
        path.fill()

        // A rim, so the notch still reads against a dark title bar. Clipped to the inside of the
        // shape and kept off the top edge, where the notch meets the window. A hairline unless the
        // notch is emphasized: the black shape and its shadow do most of the work.
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - 1)).addClip()
        // The rim is the gold ramp laid across the notch, so it catches the light like a metal edge.
        // Half of the stroke falls outside the clip, so the rim shows at half these widths.
        if let context = NSGraphicsContext.current?.cgContext {
            context.addPath(path.cgPath)
            context.setLineWidth(emphasized ? 3 : 1.5)
            context.replacePathWithStrokedPath()
            context.clip()
            Gold.gradient(alpha: emphasized ? 1 : 0.4)?.draw(in: bounds, angle: 0)
        }
        NSGraphicsContext.restoreGraphicsState()

        guard wash > 0, let context = NSGraphicsContext.current?.cgContext else { return }
        // The gold, over the black and its rim, as far as the wash has come. Drawn in its own
        // layer so the soft leading edge can be cut out of it.
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        Gold.plate()?.draw(in: bounds, angle: -18)
        if wash < 1 {
            let feather: CGFloat = 70
            let edge = -feather + wash * (bounds.width + feather)
            var stops: [CGFloat] = [0, min(1, max(0, edge / bounds.width)),
                                    min(1, max(0, (edge + feather) / bounds.width)), 1]
            let solid = NSColor.black, clear = NSColor.black.withAlphaComponent(0)
            context.setBlendMode(.destinationIn)
            NSGradient(colors: [solid, solid, clear, clear], atLocations: &stops, colorSpace: .sRGB)?
                .draw(in: bounds, angle: 0)
        }
        context.endTransparencyLayer()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// The small animated mark at the notch's left: what Midas is doing, at a glance.
final class NotchGlyph: NSView {
    private var mode = WindowNotch.Mode.waiting

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Rebuilds the mark. Also called when the notch comes back on screen, because layers drop
    /// their animations while their window is off screen.
    func set(_ mode: WindowNotch.Mode) {
        self.mode = mode
        guard let root = self.layer else { return }
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let gold = Gold.light.cgColor
        // The marks are drawn in a 16-point box and scaled to the view.
        let box = CGRect(x: 0, y: 0, width: 16, height: 16)
        let layer = CALayer()
        layer.bounds = box
        layer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        layer.setAffineTransform(CGAffineTransform(scaleX: bounds.width / 16, y: bounds.height / 16))
        root.addSublayer(layer)

        switch mode {
        case .listening:
            // Four bars bouncing out of step, like a level meter.
            let heights: [CGFloat] = [7, 13, 9, 12]
            for (index, height) in heights.enumerated() {
                let bar = CALayer()
                bar.backgroundColor = gold
                bar.cornerRadius = 1.25
                bar.bounds = CGRect(x: 0, y: 0, width: 2.5, height: height)
                bar.position = CGPoint(x: 2.5 + CGFloat(index) * 3.7, y: box.midY)
                layer.addSublayer(bar)
                guard !still else { continue }
                let bounce = CABasicAnimation(keyPath: "transform.scale.y")
                bounce.fromValue = 0.3
                bounce.toValue = 1
                bounce.duration = 0.32 + Double(index) * 0.07
                bounce.autoreverses = true
                bounce.repeatCount = .infinity
                bounce.timeOffset = Double(index) * 0.11
                bounce.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                bar.add(bounce, forKey: "bounce")
            }

        case .working:
            // A turning arc.
            let arc = CAShapeLayer()
            arc.frame = box
            arc.path = CGPath(ellipseIn: box.insetBy(dx: 2, dy: 2), transform: nil)
            arc.fillColor = nil
            arc.strokeColor = gold
            arc.lineWidth = 2.2
            arc.lineCap = .round
            arc.strokeEnd = 0.68
            layer.addSublayer(arc)
            guard !still else { break }
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = -2 * Double.pi
            spin.duration = 0.85
            spin.repeatCount = .infinity
            arc.add(spin, forKey: "spin")

        case .watching:
            // A dot with a ring going out from it, like a sonar ping.
            let ring = CAShapeLayer()
            ring.frame = box
            ring.path = CGPath(ellipseIn: box.insetBy(dx: 1, dy: 1), transform: nil)
            ring.fillColor = nil
            ring.strokeColor = gold
            ring.lineWidth = 1.5
            ring.opacity = still ? 0.5 : 0
            layer.addSublayer(ring)
            layer.addSublayer(dot(gold, in: box))
            guard !still else { break }
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.35
            grow.toValue = 1
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.95
            fade.toValue = 0
            let ping = CAAnimationGroup()
            ping.animations = [grow, fade]
            ping.duration = 1.7
            ping.repeatCount = .infinity
            ping.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ring.add(ping, forKey: "ping")

        case .waiting:
            layer.addSublayer(dot(gold, in: box))

        case .done:
            let tick = CAShapeLayer()
            tick.frame = box
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 3, y: 8))
            path.addLine(to: CGPoint(x: 6.5, y: 4.5))
            path.addLine(to: CGPoint(x: 13, y: 12))
            tick.path = path
            tick.fillColor = nil
            // In ink: a finished command turns the notch to gold, and the tick sits on it.
            tick.strokeColor = Brand.ink.cgColor
            tick.lineWidth = 2.4
            tick.lineCap = .round
            tick.lineJoin = .round
            layer.addSublayer(tick)
            guard !still else { break }
            let draw = CABasicAnimation(keyPath: "strokeEnd")
            draw.fromValue = 0
            draw.toValue = 1
            draw.duration = 0.3
            tick.add(draw, forKey: "draw")

        case .problem:
            let mark = CAShapeLayer()
            mark.frame = box
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 8, y: 13))
            path.addLine(to: CGPoint(x: 8, y: 6.5))
            path.addEllipse(in: CGRect(x: 7.4, y: 2.4, width: 1.2, height: 1.2))
            mark.path = path
            mark.fillColor = nil
            mark.strokeColor = NSColor(calibratedRed: 1, green: 0.55, blue: 0.2, alpha: 1).cgColor
            mark.lineWidth = 2.2
            mark.lineCap = .round
            layer.addSublayer(mark)
        }
    }

    private func dot(_ color: CGColor, in box: CGRect) -> CALayer {
        let dot = CALayer()
        dot.backgroundColor = color
        dot.bounds = CGRect(x: 0, y: 0, width: 7, height: 7)
        dot.cornerRadius = 3.5
        dot.position = CGPoint(x: box.midX, y: box.midY)
        return dot
    }
}
