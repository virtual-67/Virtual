import AppKit

/// User preferences never change the Windows features available in a room.
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private var autoUpdateBox: NSButton!
    private var overlayBox: NSButton!
    private var hudBox: NSButton!
    private var cleanupBox: NSButton!
    private var shortcutRecorder: ShortcutRecorder!
    private var browserBox: NSButton!
    private var browserRecorder: ShortcutRecorder!

    convenience init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 570, height: 680),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Einstellungen"
        self.init(window: window)
        build()
    }

    private func build() {
        guard let root = window?.contentView else { return }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        func explanation(_ text: String) -> NSTextField {
            let field = NSTextField(wrappingLabelWithString: text)
            field.font = .systemFont(ofSize: 12)
            field.textColor = .secondaryLabelColor
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return field
        }
        let title = NSTextField(labelWithString: "Eine Windows-Basis für alle Räume")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        stack.addArrangedSubview(title)
        stack.addArrangedSubview(explanation("Räume trennen Programme und Dateien. Laufzeiten, Systemfunktionen und Grafik werden für alle Räume gemeinsam von Virtual verwaltet und bei Updates automatisch angeglichen."))

        autoUpdateBox = NSButton(checkboxWithTitle: "Automatisch nach Updates suchen", target: nil, action: nil)
        autoUpdateBox.state = Settings.shared.autoUpdate ? .on : .off
        stack.addArrangedSubview(autoUpdateBox)

        overlayBox = NSButton(checkboxWithTitle: "Kiosk-Apps als Overlay über anderen Apps", target: nil, action: nil)
        overlayBox.state = Settings.shared.overlayEnabled ? .on : .off
        stack.addArrangedSubview(overlayBox)
        shortcutRecorder = ShortcutRecorder()
        let shortcutLabel = NSTextField(labelWithString: "Verkleinern / Vergrößern:")
        let shortcutRow = NSStackView(views: [shortcutLabel, shortcutRecorder])
        shortcutRow.spacing = 12
        shortcutRow.alignment = .centerY
        stack.addArrangedSubview(shortcutRow)

        browserBox = NSButton(checkboxWithTitle: "Browser als Overlay über allen Fenstern", target: nil, action: nil)
        browserBox.state = Settings.shared.browserOverlayEnabled ? .on : .off
        stack.addArrangedSubview(browserBox)
        browserRecorder = ShortcutRecorder(shortcut: Settings.shared.browserOverlayShortcut,
                                           label: "Tastenkombination für das Browser-Overlay")
        let browserLabel = NSTextField(labelWithString: "Ein- / Ausblenden:")
        let browserRow = NSStackView(views: [browserLabel, browserRecorder])
        browserRow.spacing = 12
        browserRow.alignment = .centerY
        stack.addArrangedSubview(browserRow)
        stack.addArrangedSubview(explanation("Bleibt auch über Spielen im Vollbild oben und funktioniert, wenn Virtual im Hintergrund läuft. Die Durchsichtigkeit stellst du direkt im Browser ein."))

        hudBox = NSButton(checkboxWithTitle: "Leistungsanzeige (FPS) in Spielen einblenden", target: nil, action: nil)
        hudBox.state = Settings.shared.metalHUD ? .on : .off
        stack.addArrangedSubview(hudBox)
        stack.addArrangedSubview(explanation("Gilt für alle gestarteten Programme ab ihrem nächsten Start."))

        cleanupBox = NSButton(checkboxWithTitle: "Leerlaufende Räume automatisch beenden", target: nil, action: nil)
        cleanupBox.state = Settings.shared.autoCleanup ? .on : .off
        stack.addArrangedSubview(cleanupBox)
        stack.addArrangedSubview(explanation("Wenn keine App und kein Fenster mehr offen sind, beendet Virtual übrig gebliebene Hintergrundprozesse nach fünf Minuten."))

        let save = NSButton(title: "Sichern", target: self, action: #selector(saveAndClose))
        save.keyEquivalent = "\r"
        save.bezelStyle = .rounded
        save.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(save)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: save.topAnchor, constant: -20),
            save.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            save.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20)
        ])
    }

    @objc private func saveAndClose() {
        if overlayBox.state == .on, browserBox.state == .on,
           shortcutRecorder.shortcut.key == browserRecorder.shortcut.key,
           shortcutRecorder.shortcut.modifiers == browserRecorder.shortcut.modifiers {
            let alert = NSAlert()
            alert.messageText = "Tastenkombination doppelt belegt"
            alert.informativeText = "Browser-Overlay und Kiosk-Verkleinerung brauchen unterschiedliche Tastenkombinationen."
            alert.runModal()
            return
        }
        OverlayController.shared.unregisterShortcut()
        BrowserOverlay.shared.unregisterShortcut()
        do {
            if overlayBox.state == .on { try OverlayController.shared.configure(shortcutRecorder.shortcut) }
            if browserBox.state == .on { try BrowserOverlay.shared.configure(browserRecorder.shortcut) }
        } catch {
            OverlayController.shared.unregisterShortcut()
            BrowserOverlay.shared.unregisterShortcut()
            OverlayController.shared.update()
            BrowserOverlay.shared.update()
            NSAlert(error: error).runModal()
            return
        }
        Settings.shared.autoUpdate = autoUpdateBox.state == .on
        Settings.shared.overlayEnabled = overlayBox.state == .on
        Settings.shared.metalHUD = hudBox.state == .on
        Settings.shared.autoCleanup = cleanupBox.state == .on
        Settings.shared.overlayShortcut = shortcutRecorder.shortcut
        OverlayController.shared.update()
        Settings.shared.browserOverlayEnabled = browserBox.state == .on
        Settings.shared.browserOverlayShortcut = browserRecorder.shortcut
        BrowserOverlay.shared.update()
        window?.performClose(nil)
    }
}
