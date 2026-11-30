import AppKit

/// Benutzereinstellungen im nativen macOS-Systemeinstellungen-Stil (gruppierte Karten, NSSwitch).
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private var autoUpdateSwitch: NSSwitch!
    private var overlaySwitch: NSSwitch!
    private var hudSwitch: NSSwitch!
    private var cleanupSwitch: NSSwitch!
    private var shortcutRecorder: ShortcutRecorder!
    private var browserSwitch: NSSwitch!
    private var browserRecorder: ShortcutRecorder!

    convenience init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 660),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Einstellungen"
        window.titlebarAppearsTransparent = false
        window.contentView = CanvasView()
        self.init(window: window)
        build()
    }

    private func build() {
        guard let root = window?.contentView else { return }

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let doc = FlippedSettingsView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = doc

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)

        // Kopfbereich: gemeinsame Windows-Basis
        let headerCard = CardView(radius: 14)
        headerCard.fill = NSColor.controlAccentColor.withAlphaComponent(0.08)
        headerCard.border = NSColor.controlAccentColor.withAlphaComponent(0.22)
        let headerTitle = NSTextField(labelWithString: "Eine Windows-Basis für alle Räume")
        headerTitle.font = .systemFont(ofSize: 13.5, weight: .semibold)
        let headerDesc = NSTextField(wrappingLabelWithString: "Räume trennen Programme und Dateien. Laufzeiten, Systemfunktionen und Grafik werden für alle Räume gemeinsam verwaltet und bei Updates automatisch angeglichen.")
        headerDesc.font = .systemFont(ofSize: 11.5)
        headerDesc.textColor = .secondaryLabelColor
        headerDesc.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let headerTexts = NSStackView(views: [headerTitle, headerDesc])
        headerTexts.orientation = .vertical
        headerTexts.alignment = .leading
        headerTexts.spacing = 2
        let headerRow = NSStackView(views: [symbolBadge("square.stack.3d.up.fill", tint: .controlAccentColor, size: 34, pointSize: 16), headerTexts])
        headerRow.spacing = 12
        headerRow.alignment = .centerY
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerCard.addSubview(headerRow)
        NSLayoutConstraint.activate([
            headerRow.leadingAnchor.constraint(equalTo: headerCard.leadingAnchor, constant: 14),
            headerRow.trailingAnchor.constraint(equalTo: headerCard.trailingAnchor, constant: -14),
            headerRow.topAnchor.constraint(equalTo: headerCard.topAnchor, constant: 12),
            headerRow.bottomAnchor.constraint(equalTo: headerCard.bottomAnchor, constant: -12)
        ])
        stack.addArrangedSubview(headerCard)
        headerCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Hilfsfunktionen für macOS-Systemeinstellungen-Gruppen
        func makeSwitch(_ on: Bool, label: String) -> NSSwitch {
            let sw = NSSwitch()
            sw.state = on ? .on : .off
            sw.setAccessibilityLabel(label)
            return sw
        }

        func settingRow(symbol: String, tint: NSColor, title: String, subtitle: String? = nil, control: NSView) -> NSView {
            let badge = symbolBadge(symbol, tint: tint, size: 26, pointSize: 12.5)
            let name = NSTextField(labelWithString: title)
            name.font = .systemFont(ofSize: 13, weight: .medium)
            name.lineBreakMode = .byTruncatingTail
            var labelViews: [NSView] = [name]
            if let subtitle {
                let sub = NSTextField(wrappingLabelWithString: subtitle)
                sub.font = .systemFont(ofSize: 11.5)
                sub.textColor = .secondaryLabelColor
                sub.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                labelViews.append(sub)
            }
            let textStack = NSStackView(views: labelViews)
            textStack.orientation = .vertical
            textStack.alignment = .leading
            textStack.spacing = 2
            textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
            control.setContentHuggingPriority(.required, for: .horizontal)

            let row = NSStackView(views: [badge, textStack, control])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 12
            row.translatesAutoresizingMaskIntoConstraints = false

            let container = NSView()
            container.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
                row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
                row.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
                row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10)
            ])
            return container
        }

        func addGroup(title: String, rows: [NSView]) {
            let group = NSStackView()
            group.orientation = .vertical
            group.alignment = .leading
            group.spacing = 6

            let heading = NSTextField(labelWithString: title)
            heading.font = .systemFont(ofSize: 12, weight: .semibold)
            heading.textColor = .secondaryLabelColor
            group.addArrangedSubview(heading)

            let card = CardView(radius: 14)
            card.fill = .controlBackgroundColor
            card.border = NSColor.separatorColor.withAlphaComponent(0.6)
            let list = NSStackView()
            list.orientation = .vertical
            list.alignment = .leading
            list.spacing = 0
            list.translatesAutoresizingMaskIntoConstraints = false
            for (idx, row) in rows.enumerated() {
                list.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
                if idx < rows.count - 1 {
                    let sepWrap = NSView()
                    sepWrap.translatesAutoresizingMaskIntoConstraints = false
                    let sep = HairlineView()
                    sepWrap.addSubview(sep)
                    NSLayoutConstraint.activate([
                        sep.leadingAnchor.constraint(equalTo: sepWrap.leadingAnchor, constant: 52),
                        sep.trailingAnchor.constraint(equalTo: sepWrap.trailingAnchor, constant: -14),
                        sep.topAnchor.constraint(equalTo: sepWrap.topAnchor),
                        sep.bottomAnchor.constraint(equalTo: sepWrap.bottomAnchor)
                    ])
                    list.addArrangedSubview(sepWrap)
                    sepWrap.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
                }
            }
            card.addSubview(list)
            NSLayoutConstraint.activate([
                list.leadingAnchor.constraint(equalTo: card.leadingAnchor),
                list.trailingAnchor.constraint(equalTo: card.trailingAnchor),
                list.topAnchor.constraint(equalTo: card.topAnchor),
                list.bottomAnchor.constraint(equalTo: card.bottomAnchor)
            ])
            group.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true

            stack.addArrangedSubview(group)
            group.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        // Gruppe 1: Overlays & Kiosk
        overlaySwitch = makeSwitch(Settings.shared.overlayEnabled, label: "Kiosk-Apps als Overlay")
        shortcutRecorder = ShortcutRecorder()
        browserSwitch = makeSwitch(Settings.shared.browserOverlayEnabled, label: "Browser als Overlay")
        browserRecorder = ShortcutRecorder(shortcut: Settings.shared.browserOverlayShortcut,
                                           label: "Tastenkombination für das Browser-Overlay")
        addGroup(title: "Kiosk & Browser-Overlay", rows: [
            settingRow(symbol: "rectangle.inset.filled", tint: .systemIndigo,
                       title: "Kiosk-Apps als Overlay über anderen Apps",
                       subtitle: "Vollbild-Kiosk-Programme lassen sich per Tastenkombination verkleinern.",
                       control: overlaySwitch),
            settingRow(symbol: "command", tint: .systemGray,
                       title: "Kiosk verkleinern / vergrößern",
                       control: shortcutRecorder),
            settingRow(symbol: "globe", tint: .systemBlue,
                       title: "Browser als Overlay über allen Fenstern",
                       subtitle: "Bleibt auch über Vollbild-Spielen und Kiosk-Apps oben. Durchsichtigkeit direkt im Browser einstellbar.",
                       control: browserSwitch),
            settingRow(symbol: "keyboard", tint: .systemGray,
                       title: "Browser ein- / ausblenden",
                       control: browserRecorder),
        ])

        // Gruppe 2: Leistung & Pflege
        hudSwitch = makeSwitch(Settings.shared.metalHUD, label: "Leistungsanzeige (FPS)")
        cleanupSwitch = makeSwitch(Settings.shared.autoCleanup, label: "Leerlaufende Räume automatisch beenden")
        autoUpdateSwitch = makeSwitch(Settings.shared.autoUpdate, label: "Automatisch nach Updates suchen")
        addGroup(title: "Leistung & Wartung", rows: [
            settingRow(symbol: "gauge.with.dots.needle.67percent", tint: .systemOrange,
                       title: "Leistungsanzeige (FPS) in Spielen",
                       subtitle: "Zeigt Apples Metal-HUD ab dem nächsten Start.",
                       control: hudSwitch),
            settingRow(symbol: "leaf.fill", tint: .systemGreen,
                       title: "Leerlaufende Räume automatisch beenden",
                       subtitle: "Beendet verwaiste Hintergrundprozesse nach fünf Minuten ohne offene Fenster.",
                       control: cleanupSwitch),
            settingRow(symbol: "arrow.triangle.2.circlepath", tint: .systemTeal,
                       title: "Automatisch nach Updates suchen",
                       subtitle: "Prüft beim Start und alle vier Stunden auf neue Virtual-Versionen.",
                       control: autoUpdateSwitch),
        ])

        // Untere Aktionsleiste
        let bottomSep = HairlineView()
        let cancel = NSButton(title: "Abbrechen", target: self, action: #selector(cancelAndClose))
        cancel.keyEquivalent = "\u{1b}"
        cancel.bezelStyle = .rounded
        let save = NSButton(title: "Sichern", target: self, action: #selector(saveAndClose))
        save.keyEquivalent = "\r"
        save.bezelStyle = .rounded
        save.bezelColor = .controlAccentColor
        let actions = NSStackView(views: [cancel, save])
        actions.spacing = 10
        actions.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(scroll)
        root.addSubview(bottomSep)
        root.addSubview(actions)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomSep.topAnchor),

            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -18),

            bottomSep.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottomSep.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomSep.bottomAnchor.constraint(equalTo: actions.topAnchor, constant: -12),

            actions.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            actions.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14)
        ])
    }

    @objc private func cancelAndClose() {
        window?.performClose(nil)
    }

    @objc private func saveAndClose() {
        if overlaySwitch.state == .on, browserSwitch.state == .on,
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
            if overlaySwitch.state == .on { try OverlayController.shared.configure(shortcutRecorder.shortcut) }
            if browserSwitch.state == .on { try BrowserOverlay.shared.configure(browserRecorder.shortcut) }
        } catch {
            OverlayController.shared.unregisterShortcut()
            BrowserOverlay.shared.unregisterShortcut()
            OverlayController.shared.update()
            BrowserOverlay.shared.update()
            NSAlert(error: error).runModal()
            return
        }
        Settings.shared.autoUpdate = autoUpdateSwitch.state == .on
        Settings.shared.overlayEnabled = overlaySwitch.state == .on
        Settings.shared.metalHUD = hudSwitch.state == .on
        Settings.shared.autoCleanup = cleanupSwitch.state == .on
        Settings.shared.overlayShortcut = shortcutRecorder.shortcut
        OverlayController.shared.update()
        Settings.shared.browserOverlayEnabled = browserSwitch.state == .on
        Settings.shared.browserOverlayShortcut = browserRecorder.shortcut
        BrowserOverlay.shared.update()
        window?.performClose(nil)
    }
}

private final class FlippedSettingsView: NSView {
    override var isFlipped: Bool { true }
}
