import AppKit

/// Settings, including the model connection: pick a provider, paste a key, fetch the models it
/// offers and choose one from a list you can search. The same window the menu and Setup open.
@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    /// Hotkeys, speech and the menu are the app's. Called after a save.
    var onSaved: () -> Void = {}

    private let width: CGFloat = 640
    private let margin: CGFloat = 28
    private let labelWidth: CGFloat = 116
    private var fieldX: CGFloat { margin + labelWidth }
    private var fieldWidth: CGFloat { width - fieldX - margin }

    private var window: NSWindow?
    private var hotKeyPopup: NSPopUpButton!
    private var languageField: NSTextField!
    private var excludedField: NSTextField!
    private var confirmBox: NSButton!
    private var localAgentsBox: NSButton!
    private var providerPopup: NSPopUpButton!
    private var providerDetail: NSTextField!
    private var urlField: NSTextField!
    private var keyField: NSSecureTextField!
    private var keyButton: NSButton!
    private var modelField: NSTextField!
    private var searchField: NSSearchField!
    private var table: NSTableView!
    private var emptyLabel: NSTextField!
    private var fetchButton: NSButton!
    private var testButton: NSButton!
    private var statusLabel: NSTextField!
    private var noteLabel: NSTextField!

    private var catalog: [ListedModel] = []
    private var shown: [ListedModel] = []
    /// Bumped whenever a fetch should be ignored, including a provider change mid-request.
    private var ticket = 0
    /// True while the form is being filled, so selecting the popup does not reset the model.
    private var loadingForm = false

    /// Keeps the checkbox in step when the menu-bar switch changes while Settings is open.
    func syncLocalAgents() {
        guard localAgentsBox != nil else { return }
        localAgentsBox.state = Config.allowLocalAgents ? .on : .off
    }

    func show(focusModel: Bool) {
        if window == nil { build() }
        loadForm()
        NSApp.activate(ignoringOtherApps: true)
        if let window {
            if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
                let frame = window.frame
                let x = visible.midX - frame.width / 2
                // Keep the title bar below the menu bar even if a display is shorter than the window.
                let y = min(visible.maxY - frame.height, max(visible.minY, visible.midY - frame.height / 2))
                window.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
            } else {
                window.center()
            }
            window.makeKeyAndOrderFront(nil)
        }
        guard focusModel else { return }
        let focusKey = keyField.stringValue.isEmpty && Config.environmentKey(for: selectedPreset().api) == nil
        let focus: NSView = focusKey ? keyField : modelField
        window?.makeFirstResponder(focus)
    }

    // MARK: Layout

    private func build() {
        let height: CGFloat = 712
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Midas Settings"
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

        func heading(_ text: String, y: CGFloat) {
            let label = NSTextField(labelWithString: text)
            label.font = Brand.sans(12, weight: .semibold)
            label.textColor = Gold.light
            label.frame = NSRect(x: margin, y: y, width: width - 2 * margin, height: 16)
            content.addSubview(label)
        }

        func label(_ text: String, y: CGFloat) {
            let field = NSTextField(labelWithString: text)
            field.font = Brand.sans(12, weight: .medium)
            field.textColor = Brand.quiet
            field.alignment = .right
            field.frame = NSRect(x: margin, y: y + 2, width: labelWidth - 12, height: 18)
            content.addSubview(field)
        }

        let title = NSTextField(labelWithString: "Settings")
        title.font = Brand.serif(32, weight: .medium)
        title.textColor = Brand.marble
        title.frame = NSRect(x: margin, y: 650, width: 280, height: 36)
        content.addSubview(title)

        let subtitle = NSTextField(labelWithString: "Pick a provider, paste a key, then choose a model from its list.")
        subtitle.font = Brand.sans(12)
        subtitle.textColor = Brand.quiet
        subtitle.frame = NSRect(x: margin, y: 628, width: width - 2 * margin, height: 18)
        content.addSubview(subtitle)
        rule(at: 618)

        heading("On this Mac", y: 594)

        hotKeyPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        hotKeyPopup.addItems(withTitles: Config.hotKeyPresets.map(\.title))
        hotKeyPopup.frame = NSRect(x: fieldX, y: 562, width: fieldWidth, height: 26)
        label("Hotkey", y: 562)
        content.addSubview(hotKeyPopup)

        languageField = NSTextField(frame: NSRect(x: fieldX, y: 532, width: fieldWidth, height: 24))
        languageField.placeholderString = "System language, or e.g. en-US, zh-CN"
        label("Speech", y: 532)
        content.addSubview(languageField)

        excludedField = NSTextField(frame: NSRect(x: fieldX, y: 502, width: fieldWidth, height: 24))
        excludedField.placeholderString = "App names, separated by commas"
        excludedField.toolTip = "Midas will not read or control these apps. Password managers and terminals are listed by default."
        label("Excluded", y: 502)
        content.addSubview(excludedField)

        confirmBox = NSButton(checkboxWithTitle: "Ask before delete, send, pay, quit and similar",
                              target: nil, action: nil)
        confirmBox.font = Brand.sans(12)
        confirmBox.frame = NSRect(x: fieldX, y: 474, width: fieldWidth, height: 22)
        label("Risky actions", y: 474)
        content.addSubview(confirmBox)

        localAgentsBox = NSButton(checkboxWithTitle: "Allow local agents to attach to one window",
                                  target: nil, action: nil)
        localAgentsBox.font = Brand.sans(12)
        localAgentsBox.frame = NSRect(x: fieldX, y: 446, width: fieldWidth, height: 22)
        localAgentsBox.toolTip = "Off by default. MCP clients launch Midas --mcp. Risky actions still ask."
        label("Local agents", y: 446)
        content.addSubview(localAgentsBox)
        rule(at: 434)

        heading("Model", y: 410)

        providerPopup = NSPopUpButton(frame: NSRect(x: fieldX, y: 378, width: fieldWidth, height: 26),
                                      pullsDown: false)
        for preset in Providers.presets {
            if preset.id == Providers.customID {
                providerPopup.menu?.addItem(.separator())
            }
            providerPopup.addItem(withTitle: preset.name)
            providerPopup.lastItem?.representedObject = preset.id
        }
        providerPopup.target = self
        providerPopup.action = #selector(providerChanged)
        label("Provider", y: 378)
        content.addSubview(providerPopup)

        providerDetail = NSTextField(wrappingLabelWithString: "")
        providerDetail.font = Brand.sans(11)
        providerDetail.textColor = Brand.quiet
        providerDetail.frame = NSRect(x: fieldX, y: 348, width: fieldWidth, height: 26)
        content.addSubview(providerDetail)

        urlField = NSTextField(frame: NSRect(x: fieldX, y: 320, width: fieldWidth, height: 24))
        label("Base URL", y: 320)
        content.addSubview(urlField)

        let keyButtonWidth: CGFloat = 104
        keyField = NSSecureTextField(frame: NSRect(x: fieldX, y: 290, width: fieldWidth - keyButtonWidth - 8, height: 24))
        label("API key", y: 290)
        content.addSubview(keyField)
        keyButton = NSButton(title: "Get a key…", target: self, action: #selector(openKeyPage))
        keyButton.frame = NSRect(x: fieldX + fieldWidth - keyButtonWidth, y: 288, width: keyButtonWidth, height: 26)
        content.addSubview(keyButton)

        modelField = NSTextField(frame: NSRect(x: fieldX, y: 260, width: fieldWidth, height: 24))
        modelField.placeholderString = "Model id"
        label("Model", y: 260)
        content.addSubview(modelField)

        searchField = NSSearchField(frame: NSRect(x: fieldX, y: 230, width: fieldWidth, height: 24))
        searchField.placeholderString = "Search models"
        label("Find", y: 230)
        content.addSubview(searchField)
        NotificationCenter.default.addObserver(self, selector: #selector(searchChanged),
                                               name: NSControl.textDidChangeNotification, object: searchField)
        NotificationCenter.default.addObserver(self, selector: #selector(searchChanged),
                                               name: NSControl.textDidChangeNotification, object: modelField)

        let listHeight: CGFloat = 84
        let scroll = NSScrollView(frame: NSRect(x: fieldX, y: 140, width: fieldWidth, height: listHeight))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor.white.withAlphaComponent(0.04)
        table = NSTableView()
        table.headerView = nil
        table.rowHeight = 24
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.allowsEmptySelection = true
        table.selectionHighlightStyle = .regular
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("model"))
        column.width = fieldWidth - 4
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(pickModel)
        table.doubleAction = #selector(pickModel)
        scroll.documentView = table
        content.addSubview(scroll)

        emptyLabel = NSTextField(wrappingLabelWithString: "")
        emptyLabel.font = Brand.sans(11)
        emptyLabel.textColor = Brand.quiet
        emptyLabel.frame = NSRect(x: fieldX + 10, y: scroll.frame.midY - 18, width: fieldWidth - 20, height: 36)
        content.addSubview(emptyLabel)

        fetchButton = NSButton(title: "Fetch models", target: self, action: #selector(fetchModels))
        fetchButton.frame = NSRect(x: fieldX, y: 106, width: 118, height: 28)
        content.addSubview(fetchButton)
        testButton = NSButton(title: "Test", target: self, action: #selector(testConnection))
        testButton.frame = NSRect(x: fieldX + 126, y: 106, width: 72, height: 28)
        content.addSubview(testButton)

        statusLabel = NSTextField(wrappingLabelWithString: "")
        statusLabel.font = Brand.sans(11)
        statusLabel.textColor = Brand.marble
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 3
        statusLabel.cell?.wraps = true
        statusLabel.cell?.isScrollable = false
        (statusLabel.cell as? NSTextFieldCell)?.truncatesLastVisibleLine = true
        statusLabel.preferredMaxLayoutWidth = fieldWidth
        statusLabel.frame = NSRect(x: fieldX, y: 64, width: fieldWidth, height: 38)
        content.addSubview(statusLabel)

        noteLabel = NSTextField(wrappingLabelWithString: "")
        noteLabel.font = Brand.sans(11)
        noteLabel.textColor = Brand.quiet
        noteLabel.lineBreakMode = .byTruncatingTail
        noteLabel.maximumNumberOfLines = 1
        (noteLabel.cell as? NSTextFieldCell)?.truncatesLastVisibleLine = true
        noteLabel.preferredMaxLayoutWidth = width - 2 * margin
        noteLabel.frame = NSRect(x: margin, y: 46, width: width - 2 * margin, height: 16)
        content.addSubview(noteLabel)

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancel.frame = NSRect(x: width - margin - 196, y: 14, width: 92, height: 28)
        content.addSubview(cancel)
        let save = NSButton(title: "Save", target: self, action: #selector(save))
        save.keyEquivalent = "\r"
        save.bezelColor = Gold.base
        save.frame = NSRect(x: width - margin - 96, y: 14, width: 96, height: 28)
        content.addSubview(save)

        window.contentView = content
        self.window = window
    }

    // MARK: Form

    private func loadForm() {
        loadingForm = true
        ticket += 1
        fetchButton.isEnabled = true
        testButton.isEnabled = true

        hotKeyPopup.selectItem(at: Config.hotKeyIndex)
        languageField.stringValue = Config.speechLocale
        excludedField.stringValue = Config.excludedAppsText
        confirmBox.state = Config.confirmRisky ? .on : .off
        localAgentsBox.state = Config.allowLocalAgents ? .on : .off

        let baseForMatch = Config.baseURLOverridden ? Config.baseURL : Config.savedBaseURL
        let savedID = Config.baseURLOverridden ? "" : Config.providerID
        let preset = Providers.resolve(savedID: savedID, baseURL: baseForMatch)
        select(preset)
        if Config.baseURLOverridden {
            urlField.stringValue = Config.baseURL
        } else if let base = preset.baseURL {
            urlField.stringValue = base
        } else {
            urlField.stringValue = Config.savedBaseURL
        }
        let urlLocked = preset.baseURL != nil || Config.baseURLOverridden
        urlField.isEditable = !urlLocked
        urlField.isEnabled = !urlLocked
        providerPopup.isEnabled = !Config.baseURLOverridden
        providerDetail.stringValue = preset.detail
        keyButton.isHidden = preset.keyPage == nil
        layoutKeyField()

        keyField.stringValue = ""
        keyField.placeholderString = keyPlaceholder(for: preset)
        catalog = []
        modelField.stringValue = Config.model
        modelField.isEnabled = !Config.modelOverridden
        searchField.stringValue = ""
        searchField.isEnabled = !Config.modelOverridden
        table.isEnabled = !Config.modelOverridden
        applyFilter()
        statusLabel.stringValue = ""
        noteLabel.stringValue = note()
        loadingForm = false
    }

    private func select(_ preset: ProviderPreset) {
        for item in providerPopup.itemArray where (item.representedObject as? String) == preset.id {
            providerPopup.select(item)
            return
        }
    }

    private func selectedPreset() -> ProviderPreset {
        let id = providerPopup.selectedItem?.representedObject as? String ?? Providers.anthropicID
        return Providers.preset(id: id) ?? Providers.preset(id: Providers.anthropicID)!
    }

    private func layoutKeyField() {
        let buttonWidth: CGFloat = 104
        let full = keyButton.isHidden
        keyField.frame.size.width = full ? fieldWidth : fieldWidth - buttonWidth - 8
    }

    private func note() -> String {
        var active: [String] = []
        if let name = Config.environmentKeyName(for: selectedPreset().api) { active.append(name) }
        if Config.baseURLOverridden { active.append("MIDAS_BASE_URL") }
        if Config.modelOverridden { active.append("MIDAS_MODEL") }
        return ProviderKeyStore.settingsFootnote(for: selectedPreset().api, activeOverrides: active)
    }

    private func keyPlaceholder(for preset: ProviderPreset) -> String {
        if let name = Config.environmentKeyName(for: preset.api) {
            return "\(name) is set and overrides this"
        }
        if Keychain.load(providerID: preset.id) != nil {
            return "Leave empty to keep this provider's saved key"
        }
        return "Paste your key"
    }

    private func endpointBase() -> String {
        Config.baseURLOverridden ? Config.baseURL : Config.normalize(urlField.stringValue)
    }

    private func keyForRequest() -> String? {
        let typed = Config.normalizeAPIKey(keyField.stringValue)
        if !typed.isEmpty { return typed }
        let preset = selectedPreset()
        if let env = Config.environmentKey(for: preset.api) { return env }
        return Keychain.load(providerID: preset.id)
    }

    @objc private func providerChanged() {
        guard !loadingForm else { return }
        ticket += 1
        fetchButton.isEnabled = true
        testButton.isEnabled = true
        let preset = selectedPreset()
        if !Config.baseURLOverridden {
            if let base = preset.baseURL {
                urlField.stringValue = base
                urlField.isEditable = false
                urlField.isEnabled = false
            } else {
                urlField.isEditable = true
                urlField.isEnabled = true
            }
        }
        providerDetail.stringValue = preset.detail
        keyButton.isHidden = preset.keyPage == nil
        layoutKeyField()
        keyField.stringValue = ""
        keyField.placeholderString = keyPlaceholder(for: preset)
        catalog = []
        if !Config.modelOverridden, let suggested = preset.suggestedModel {
            modelField.stringValue = suggested
        }
        searchField.stringValue = ""
        applyFilter()
        statusLabel.stringValue = preset.id == Providers.customID
            ? "Enter an Anthropic-compatible address, then fetch its models."
            : "Paste a key, then fetch the model list."
        noteLabel.stringValue = note()
    }

    @objc private func searchChanged() {
        applyFilter()
    }

    private func applyFilter() {
        shown = Providers.filter(catalog, query: searchField.stringValue)
        table.reloadData()
        if catalog.isEmpty {
            emptyLabel.stringValue = "Fetch models to see this provider's list. You can still type a model id in Model."
            emptyLabel.isHidden = false
        } else if shown.isEmpty {
            let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            emptyLabel.stringValue = "No model matches “\(query)”."
            emptyLabel.isHidden = false
        } else {
            emptyLabel.isHidden = true
        }
        revealChosen()
    }

    private func revealChosen() {
        let id = modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let row = shown.firstIndex(where: { $0.id == id }) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    // MARK: Model list

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("model")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView
            ?? makeCell(identifier)
        let model = shown[row]
        let title = model.name == model.id ? model.id : "\(model.name)   \(model.id)"
        cell.textField?.stringValue = title
        let chosen = model.id == modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        cell.textField?.textColor = chosen ? Gold.light : Brand.marble
        return cell
    }

    private func makeCell(_ identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = identifier
        let text = NSTextField(labelWithString: "")
        text.font = Brand.sans(12)
        text.lineBreakMode = .byTruncatingTail
        text.frame = NSRect(x: 8, y: 3, width: fieldWidth - 24, height: 18)
        text.autoresizingMask = [.width]
        cell.addSubview(text)
        cell.textField = text
        return cell
    }

    @objc private func pickModel() {
        let row = table.selectedRow
        guard row >= 0, row < shown.count, !Config.modelOverridden else { return }
        modelField.stringValue = shown[row].id
        let keep = row
        table.reloadData()
        table.selectRowIndexes(IndexSet(integer: keep), byExtendingSelection: false)
    }

    // MARK: Requests

    @objc private func fetchModels() {
        let base = endpointBase()
        guard URL(string: base)?.host != nil else {
            statusLabel.stringValue = "That address has no host."
            return
        }
        guard let key = keyForRequest() else {
            statusLabel.stringValue = ProviderKeyStore.pastePrompt(for: selectedPreset().api)
            return
        }
        let id = beginRequest()
        statusLabel.stringValue = "Fetching models…"
        let modelsURL = Providers.modelsURL(forBase: base)
        Task { @MainActor [weak self] in
            let outcome = await Agent.fetchModels(apiKey: key, baseURL: base, modelsURL: modelsURL)
            guard let self, self.endRequest(id) else { return }
            switch outcome {
            case .failed(let health):
                self.catalog = []
                self.applyFilter()
                self.statusLabel.stringValue = health.message
            case .models(let page):
                self.catalog = page.models
                var text = "\(page.models.count) model\(page.models.count == 1 ? "" : "s")."
                if page.truncated { text += " Showing the first pages." }
                text += self.reconcileModel(with: page.models)
                self.applyFilter()
                self.statusLabel.stringValue = text
            }
        }
    }

    @objc private func testConnection() {
        let base = endpointBase()
        guard URL(string: base)?.host != nil else {
            statusLabel.stringValue = "That address has no host."
            return
        }
        guard let key = keyForRequest() else {
            statusLabel.stringValue = ProviderKeyStore.pastePrompt(for: selectedPreset().api)
            return
        }
        let model = Config.modelOverridden
            ? Config.model
            : modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = beginRequest()
        statusLabel.stringValue = "Testing \(base)…"
        let modelsURL = Providers.modelsURL(forBase: base)
        Task { @MainActor [weak self] in
            let health = await Agent.checkConnection(apiKey: key, model: model, baseURL: base, modelsURL: modelsURL)
            guard let self, self.endRequest(id) else { return }
            if let listed = health.resolvedModel, !Config.modelOverridden {
                self.modelField.stringValue = listed
                self.revealChosen()
                self.statusLabel.stringValue = "The key works. Using \(listed). Save to keep it."
            } else {
                self.statusLabel.stringValue = health.message
            }
        }
    }

    /// Puts the list's own id in Model when the field holds a shorter form of one.
    /// A hint the list does not contain is cleared. Anything else the user typed stays,
    /// so an id the list omitted can still be saved. Returns the clause to append to the status.
    private func reconcileModel(with models: [ListedModel]) -> String {
        guard !Config.modelOverridden else { return "" }
        let current = modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let listed = Providers.listedID(matching: current, in: models) {
            if listed != current {
                modelField.stringValue = listed
                return " Using \(listed)."
            }
            return " \(listed) is listed."
        }
        if current == selectedPreset().suggestedModel {
            modelField.stringValue = ""
            return " Pick one, or type an id."
        }
        if current.isEmpty { return " Pick one, or type an id." }
        return " \(current) is not listed. Pick one, or type an id."
    }

    private func beginRequest() -> Int {
        ticket += 1
        fetchButton.isEnabled = false
        testButton.isEnabled = false
        return ticket
    }

    private func endRequest(_ id: Int) -> Bool {
        guard id == ticket else { return false }
        fetchButton.isEnabled = true
        testButton.isEnabled = true
        return true
    }

    // MARK: Save

    @objc private func openKeyPage() {
        guard let page = selectedPreset().keyPage, let url = URL(string: page) else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func cancel() {
        ticket += 1
        window?.close()
    }

    @objc private func save() {
        let preset = selectedPreset()
        if !Config.baseURLOverridden {
            let typed = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if preset.id == Providers.customID && typed.isEmpty {
                statusLabel.stringValue = "Enter the endpoint address."
                return
            }
            let base = Config.normalize(typed)
            guard URL(string: base)?.host != nil else {
                statusLabel.stringValue = "That address has no host."
                return
            }
        }
        var model = modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !catalog.isEmpty, let listed = Providers.listedID(matching: model, in: catalog) {
            model = listed
        }
        if !Config.modelOverridden && model.isEmpty {
            statusLabel.stringValue = "Choose or type a model id."
            return
        }

        Config.hotKeyIndex = hotKeyPopup.indexOfSelectedItem
        Config.speechLocale = languageField.stringValue
        Config.excludedAppsText = excludedField.stringValue
        Config.confirmRisky = confirmBox.state == .on
        Config.allowLocalAgents = localAgentsBox.state == .on
        if !Config.baseURLOverridden {
            Config.save(baseURL: urlField.stringValue, providerID: preset.id)
        }
        if !Config.modelOverridden {
            Config.save(model: model)
        }
        let newKey = Config.normalizeAPIKey(keyField.stringValue)
        if !newKey.isEmpty { Keychain.save(newKey, providerID: preset.id) }

        ticket += 1
        onSaved()
        window?.close()
    }
}
