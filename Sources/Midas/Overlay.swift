import AppKit
import QuartzCore

/// A panel that goes exactly where it is put. AppKit otherwise nudges a panel at the normal window
/// level down so that it clears the menu bar, which pulls a frame drawn around a window off that
/// window whenever the window sits right under the menu bar.
final class OverlayPanel: NSPanel {
    // Only the inline editor opts in. A passive notch or frame must never take key input.
    var acceptsTyping = false
    override var canBecomeKey: Bool { acceptsTyping }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// The "golden touch": a click-through gold frame around the target window, and the wave that
/// runs through the window when a command is locked in. Status text lives in the `WindowNotch`.
@MainActor
final class Overlay {
    private let panel: OverlayPanel
    private let view: OverlayView
    private var generation = 0

    init() {
        view = OverlayView(frame: .zero)
        panel = OverlayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = view
    }

    /// `axFrame` is in global top-left coordinates (what Accessibility and CGWindowList use).
    /// Pass nil to frame the whole main display. Following a window that is being dragged wants
    /// `animated: false`, so the frame does not trail behind it.
    func show(axFrame: CGRect?, animated: Bool = true) {
        generation += 1
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        let frame = axFrame ?? mainBounds
        let pad = OverlayView.pad
        let rect = NSRect(x: frame.minX - pad,
                          y: mainBounds.height - frame.maxY - pad,
                          width: frame.width + 2 * pad,
                          height: frame.height + 2 * pad)
        if animated && panel.isVisible && panel.alphaValue > 0.5 {
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0.12
            panel.animator().setFrame(rect, display: true)
            NSAnimationContext.endGrouping()
        } else {
            panel.setFrame(rect, display: true)
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    func setPulse(_ on: Bool) { view.setPulse(on) }

    func flash() { view.flash() }

    /// Sends the dithered golden wave through the window. It always starts from the notch, at the
    /// middle of the window's top edge. `image` is a picture of the window for the wave to dither;
    /// without one the cells are drawn from noise.
    /// Falls back to the plain gold wash when motion is reduced or Metal is not available.
    func wave(image: CGImage?, in axFrame: CGRect) {
        guard panel.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              view.wave(image: image, at: CGPoint(x: axFrame.width / 2, y: WindowNotch.waveOriginDepth)) else {
            return view.flash()
        }
    }

    // Kept synchronous: inside an async context the compiler picks AppKit's async animation API instead.
    private func fadeOut() {
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0.3
        panel.animator().alphaValue = 0
        NSAnimationContext.endGrouping()
    }

    func hide(after delay: TimeInterval = 0) {
        generation += 1
        let mine = generation
        Task { @MainActor [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard let self, self.generation == mine else { return }
            self.fadeOut()
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard self.generation == mine else { return }
            self.panel.orderOut(nil)
            self.view.setPulse(false)
        }
    }
}

final class OverlayView: NSView {
    static let pad: CGFloat = 18
    static let gold = Gold.base

    /// Carries the glow and the lock-in wash. Its own line is covered by the metal one.
    private let border = CALayer()
    /// The line itself: the gold ramp laid diagonally across the frame, cut to a rounded outline.
    private let metal = CAGradientLayer()
    private let outline = CAShapeLayer()
    /// Created on first use; nil when this Mac has no Metal device.
    private var waveView: WaveView?
    private var waveTried = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        border.borderColor = OverlayView.gold.cgColor
        border.borderWidth = 3
        border.cornerRadius = 12
        border.shadowColor = OverlayView.gold.cgColor
        border.shadowOpacity = 1
        border.shadowRadius = 9
        border.shadowOffset = .zero
        layer?.addSublayer(border)

        metal.colors = Gold.cgColors
        metal.locations = Gold.locations
        metal.startPoint = CGPoint(x: 0, y: 1)
        metal.endPoint = CGPoint(x: 1, y: 0)
        outline.fillColor = nil
        outline.strokeColor = NSColor.black.cgColor
        outline.lineWidth = 3
        metal.mask = outline
        layer?.addSublayer(metal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Plays the wave over the window. `point` is in the window's own top-left coordinates.
    /// Returns false when it cannot be drawn.
    func wave(image: CGImage?, at point: CGPoint) -> Bool {
        if !waveTried {
            waveTried = true
            if let made = WaveView.make(frame: bounds.insetBy(dx: OverlayView.pad, dy: OverlayView.pad)) {
                addSubview(made)
                waveView = made
            }
        }
        guard let waveView else { return false }
        return waveView.play(image: image, origin: point)
    }

    func setPulse(_ on: Bool) {
        border.removeAnimation(forKey: "pulse")
        guard on else { return }
        let pulse = CABasicAnimation(keyPath: "shadowRadius")
        pulse.fromValue = 5
        pulse.toValue = 16
        pulse.duration = 0.7
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        border.add(pulse, forKey: "pulse")
    }

    /// Brief gold wash over the window when the command is locked in.
    func flash() {
        let wash = CABasicAnimation(keyPath: "backgroundColor")
        wash.fromValue = OverlayView.gold.withAlphaComponent(0.3).cgColor
        wash.toValue = NSColor.clear.cgColor
        wash.duration = 0.6
        border.add(wash, forKey: "flash")
    }

    override func layout() {
        super.layout()
        let pad = OverlayView.pad

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        border.frame = bounds.insetBy(dx: pad, dy: pad)
        metal.frame = bounds
        outline.frame = bounds
        // Centred on the same line the layer's own border draws, 3 points wide.
        outline.path = CGPath(roundedRect: border.frame.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 10.5,
                              cornerHeight: 10.5, transform: nil)
        CATransaction.commit()

        waveView?.frame = bounds.insetBy(dx: pad, dy: pad)
    }
}
