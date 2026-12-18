import AppKit

/// The interactive layer: a small card over the target window where Midas asks for permission
/// or asks a question. It never takes keyboard focus from the app being driven; answers arrive
/// by click, by global keys, or by voice.
@MainActor
final class PromptPanel: NSObject {
    static let width: CGFloat = 440

    /// Called with the index of the button the user clicked.
    var onChoice: ((Int) -> Void)?
    private(set) var message = ""

    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: PromptPanel.width, height: 120),
                                styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
    private let content = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let sparkView = NSImageView()
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let hintLabel = NSTextField(wrappingLabelWithString: "")
    private var buttons: [NSButton] = []
    private var configured = false

    func show(title: String, message: String, buttons titles: [String], hint: String, over axFrame: CGRect) {
        configureOnce()
        self.message = message
        titleLabel.stringValue = title
        messageLabel.stringValue = message
        hintLabel.stringValue = hint

        for button in buttons { button.removeFromSuperview() }
        buttons = []
        for (index, title) in titles.enumerated() {
            let button = NSButton(title: title, target: self, action: #selector(pressed(_:)))
            button.tag = index
            button.bezelStyle = .rounded
            button.controlSize = .large
            content.addSubview(button)
            buttons.append(button)
        }

        layout(over: axFrame)
        panel.orderFrontRegardless()
    }

    func setHint(_ text: String) {
        hintLabel.stringValue = text
    }

    func hide() {
        panel.orderOut(nil)
    }

    @objc private func pressed(_ sender: NSButton) {
        onChoice?(sender.tag)
    }

    private func configureOnce() {
        guard !configured else { return }
        configured = true

        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1) // above the gold frame
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)

        content.wantsLayer = true
        content.layer?.backgroundColor = Brand.ink.withAlphaComponent(0.97).cgColor
        content.layer?.cornerRadius = 16
        content.layer?.borderWidth = 1
        content.layer?.borderColor = Gold.base.withAlphaComponent(0.75).cgColor

        // The title is set like a heading on the site: the spark, then the brand serif in gold.
        sparkView.image = Brand.goldSpark(14)
        titleLabel.font = Brand.serif(21, weight: .semibold)
        titleLabel.textColor = Gold.light
        messageLabel.font = Brand.sans(15, weight: .medium)
        messageLabel.textColor = Brand.marble
        hintLabel.font = Brand.sans(11)
        hintLabel.textColor = Brand.quiet
        hintLabel.maximumNumberOfLines = 2

        content.addSubview(sparkView)
        content.addSubview(titleLabel)
        content.addSubview(messageLabel)
        content.addSubview(hintLabel)
        panel.contentView = content
    }

    /// Stacks hint, buttons, message and title from the bottom up, then centers the card
    /// in the lower part of the target window. `axFrame` uses top-left screen coordinates.
    private func layout(over axFrame: CGRect) {
        let width = PromptPanel.width
        let pad: CGFloat = 18
        let inner = width - 2 * pad
        let buttonHeight: CGFloat = 32

        var y = pad
        let hintHeight = max(28, textHeight(hintLabel, inner))
        hintLabel.frame = NSRect(x: pad, y: y, width: inner, height: hintHeight)
        y += hintHeight + 10

        for button in buttons.reversed() {
            button.frame = NSRect(x: pad - 3, y: y, width: inner + 6, height: buttonHeight)
            y += buttonHeight + 5
        }
        if !buttons.isEmpty { y += 7 }

        let messageHeight = textHeight(messageLabel, inner)
        messageLabel.frame = NSRect(x: pad, y: y, width: inner, height: messageHeight)
        y += messageHeight + 8

        sparkView.frame = NSRect(x: pad, y: y + 5, width: 14, height: 14)
        titleLabel.frame = NSRect(x: pad + 21, y: y, width: inner - 21, height: 26)
        y += 26 + pad - 2

        let height = y
        let mainHeight = CGDisplayBounds(CGMainDisplayID()).height
        let windowBottom = mainHeight - axFrame.maxY // the window's bottom edge, bottom-left coordinates
        let lift = max(48, (axFrame.height - height) * 0.25)
        let frame = NSRect(x: axFrame.midX - width / 2, y: windowBottom + lift, width: width, height: height)
        panel.setFrame(frame, display: true)
    }

    private func textHeight(_ label: NSTextField, _ width: CGFloat) -> CGFloat {
        let size = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 600))
        return ceil(size?.height ?? 18)
    }
}
