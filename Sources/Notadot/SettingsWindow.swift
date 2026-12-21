import AppKit

final class FlippedView: NSView { override var isFlipped: Bool { true } }

func field(_ value: String = "", placeholder: String = "") -> NSTextField {
    let f = NSTextField(string: value); f.placeholderString = placeholder; return f
}
func button(_ title: String, _ target: AnyObject, _ selector: Selector) -> NSButton { NSButton(title: title, target: target, action: selector) }
func row(_ views: NSView...) -> NSStackView {
    let s = NSStackView(views: views); s.orientation = .horizontal; s.spacing = 8; s.alignment = .centerY; return s
}
func column(_ views: [NSView]) -> NSStackView {
    let s = NSStackView(views: views); s.orientation = .vertical; s.spacing = 12; s.alignment = .leading; return s
}
func label(_ text: String, bold: Bool = false) -> NSTextField {
    let f = NSTextField(wrappingLabelWithString: text); f.font = bold ? .boldSystemFont(ofSize: 13) : .systemFont(ofSize: 12); return f
}
func pin(_ view: NSView, in parent: NSView, inset: CGFloat = 16) {
    view.translatesAutoresizingMaskIntoConstraints = false; parent.addSubview(view)
    NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: inset), view.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -inset), view.topAnchor.constraint(equalTo: parent.topAnchor, constant: inset), view.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -inset)])
}

final class SettingsWindow: NSObject, NSWindowDelegate, NSComboBoxDelegate {
    let store: Store
    let window: NSWindow
    var saved: ((_ backendChanged: Bool) -> Void)?
    var newSession: (() -> Void)?
    private let name: NSTextField, editor: NSTextField, executable: NSTextField
    private let provider = NSPopUpButton(), model = NSComboBox()
    private let compactAt = field("40000")
    private var shownModel = ""
    private let showUsage = NSButton(checkboxWithTitle: "Show 5-hour and weekly limits", target: nil, action: nil)
    private let key = NSSecureTextField(), error = label("")
    private let keyNote = label("Leave blank to keep the saved key. Keys are stored in macOS Keychain.")
    private let refresh: NSButton
    private var draft: Settings
    private var selected: Provider
    private var keys: [Provider: String] = [:]
    private var fetching = false
    private var requestGeneration = 0
    private let codexModels: (@escaping ([(id: String, name: String)]) -> Void) -> Void

    init(store: Store, models: @escaping (@escaping ([(id: String, name: String)]) -> Void) -> Void) {
        self.store = store; draft = store.settings; selected = store.settings.provider; codexModels = models
        name = field(store.settings.title); editor = field(store.settings.editor, placeholder: "Default Markdown app")
        executable = field(store.settings.codex, placeholder: "Automatic")
        refresh = NSButton(title: "Load models", target: nil, action: nil)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 600), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = "Settings"; window.isReleasedWhenClosed = false; window.delegate = self
        for value in Provider.allCases { provider.addItem(withTitle: value.title); provider.lastItem?.representedObject = value.rawValue }
        provider.selectItem(at: provider.indexOfItem(withRepresentedObject: selected.rawValue))
        provider.target = self; provider.action = #selector(providerPicked)
        key.placeholderString = "Paste API key"; key.widthAnchor.constraint(equalToConstant: 350).isActive = true
        for combo in [model] { combo.isEditable = true; combo.completes = true; combo.widthAnchor.constraint(equalToConstant: 350).isActive = true }
        model.delegate = self
        compactAt.widthAnchor.constraint(equalToConstant: 130).isActive = true
        compactAt.heightAnchor.constraint(equalToConstant: 24).isActive = true
        refresh.target = self; refresh.action = #selector(loadModels)
        keyNote.font = .systemFont(ofSize: 11); keyNote.textColor = .secondaryLabelColor
        let modelNote = label("Load available models, or enter an exact model ID.")
        modelNote.textColor = .secondaryLabelColor
        let sessionNote = label("Each provider keeps its own chat. Notes and projects are shared.")
        sessionNote.textColor = .secondaryLabelColor
        showUsage.state = draft.showCodexUsage ? .on : .off
        showUsage.toolTip = "Available with Codex app-server. API providers do not use these plan limits."
        let grid = NSGridView(views: [
            [label("Name"), name], [label("Notes editor"), row(editor, button("Choose…", self, #selector(chooseEditor)))],
            [label("Provider"), provider], [label("API key"), column([key, keyNote])],
            [label("Model"), column([model, row(refresh), modelNote])], [label("Compact at"), column([row(compactAt, label("input tokens")), label("Saved per provider and model. Leave room below its context limit.")])],
            [label("Usage display"), column([showUsage, label("Codex only. API providers show token use instead.")])],
            [label("Codex executable"), executable],
            [label("Session"), column([button("New Session…", self, #selector(startNewSession)), sessionNote])]
        ])
        grid.rowSpacing = 12; grid.columnSpacing = 12; grid.column(at: 0).xPlacement = .trailing
        error.textColor = .systemRed; error.isHidden = true
        let cancel = button("Cancel", self, #selector(cancel)); cancel.keyEquivalent = "\u{1b}"
        let save = button("Save", self, #selector(save)); save.keyEquivalent = "\r"
        let spacer = NSView(); spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = row(spacer, cancel, save)
        let filler = NSView(); filler.setContentHuggingPriority(.init(1), for: .vertical)
        grid.setContentHuggingPriority(.required, for: .vertical)
        let stack = column([grid, error, filler, buttons]); pin(stack, in: window.contentView!, inset: 24)
        buttons.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        displayProvider(); window.center()
    }
    func show() { window.makeKeyAndOrderFront(nil) }
    private func capture() {
        rememberCompaction()
        if selected == .codex { draft.model = model.stringValue }
        else { draft.providerModels[selected.rawValue] = model.stringValue }
        keys[selected] = key.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private func displayProvider() {
        draft.provider = selected
        model.removeAllItems()
        model.stringValue = draft.activeModel
        shownModel = model.stringValue; compactAt.stringValue = String(draft.compactionLimit(for: shownModel))
        key.stringValue = keys[selected] ?? ""; key.isEnabled = selected != .codex
        keyNote.stringValue = selected == .codex ? "Uses the installed CLI's sign-in." : "Leave blank to keep the saved key. Stored in macOS Keychain."
        executable.isEnabled = selected == .codex
        showUsage.isEnabled = selected == .codex
        refresh.isEnabled = true; refresh.title = "Load models"; fetching = false; error.isHidden = true
    }
    private func rememberCompaction() {
        if let value = Int(compactAt.stringValue.replacingOccurrences(of: ",", with: "")), value > 0 {
            draft.compactionLimits[draft.compactionKey(for: shownModel)] = value
        }
    }
    private func modelChanged() {
        guard shownModel != model.stringValue else { return }
        rememberCompaction(); shownModel = model.stringValue
        compactAt.stringValue = String(draft.compactionLimit(for: shownModel))
    }
    func comboBoxSelectionDidChange(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.modelChanged() }
    }
    func controlTextDidEndEditing(_ notification: Notification) { modelChanged() }
    @objc private func providerPicked() {
        capture(); requestGeneration += 1
        selected = Provider(rawValue: provider.selectedItem?.representedObject as? String ?? "") ?? .gemini
        displayProvider()
    }
    @objc private func loadModels() {
        guard !fetching else { return }
        capture(); fetching = true; refresh.isEnabled = false; refresh.title = "Loading…"
        let generation = requestGeneration
        let done: (Result<[(id: String, name: String)], Error>) -> Void = { [weak self] result in
            guard let self = self, self.requestGeneration == generation else { return }
            self.fetching = false; self.refresh.isEnabled = true; self.refresh.title = "Load models"
            do {
                let list = try result.get()
                guard !list.isEmpty else { throw AppError.message("No models found. Enter a model ID, or check your key and connection.") }
                let current = self.model.stringValue
                for combo in [self.model] { combo.removeAllItems(); combo.addItems(withObjectValues: list.map(\.id)) }
                self.model.stringValue = current; self.error.isHidden = true
            } catch { self.showError(error) }
        }
        if selected == .codex { codexModels { done(.success($0)) }; return }
        do {
            let value = keys[selected] ?? ""
            let apiKey = try value.isEmpty ? ProviderKeys.read(selected) : value
            guard !apiKey.isEmpty else { throw AppError.message("Paste your API key to load models.") }
            APITransport(provider: selected, key: apiKey).models(completion: done)
        } catch { done(.failure(error)) }
    }
    private func showError(_ value: Error) { error.stringValue = value.localizedDescription; error.isHidden = false }
    @objc private func chooseEditor() {
        let panel = NSOpenPanel(); panel.allowedFileTypes = ["app"]; panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url { editor.stringValue = url.deletingPathExtension().lastPathComponent }
    }
    @objc private func startNewSession() { window.close(); newSession?() }
    @objc private func cancel() { window.close() }
    @objc private func save() {
        modelChanged()
        guard let limit = Int(compactAt.stringValue.replacingOccurrences(of: ",", with: "")), limit > 0 else { showError(AppError.message("Enter a positive token count for compaction.")); return }
        draft.showCodexUsage = showUsage.state == .on
        capture(); draft.title = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.editor = editor.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.codex = executable.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try store.validate(draft)
            if selected != .codex {
                guard !draft.activeModel.isEmpty else { throw AppError.message("Choose or enter a model ID.") }
                let valid = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._:")
                for value in [draft.activeModel] where !value.isEmpty {
                    guard value.unicodeScalars.allSatisfy({ valid.contains($0) }) else { throw AppError.message("Use an exact model ID without spaces or slashes.") }
                }
                let value = keys[selected] ?? ""
                let apiKey = try value.isEmpty ? ProviderKeys.read(selected) : value
                guard !apiKey.isEmpty else { throw AppError.message("Enter your API key.") }
            }
            let old = store.settings
            let changed = old.provider != selected || old.activeModel != draft.activeModel || old.codex != draft.codex || old.compactionLimits != draft.compactionLimits || !(keys[selected] ?? "").isEmpty
            for (provider, value) in keys where provider != .codex && !value.isEmpty { try ProviderKeys.save(value, provider: provider) }
            if old.provider != selected { try store.switchProvider(to: draft) }
            else {
                store.settings = draft
                do { try store.saveSettings() } catch { store.settings = old; throw error }
            }
            window.close(); saved?(changed)
        } catch { showError(error) }
    }
}
