import AppKit

/// Einstellungen wie in den Systemeinstellungen: gruppierte Listen, Schalter rechts, keine Deko.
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
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Einstellungen"
        window.contentView = CanvasView(color: .windowBackgroundColor)
        self.init(window: window)
        build()
    }

    private func build() {
        guard let root = window?.contentView else { return }

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let doc = FlippedSettingsView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = doc

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)

        func add(_ view: NSView, spacingAfter: CGFloat? = nil) {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            if let spacingAfter { stack.setCustomSpacing(spacingAfter, after: view) }
        }

        // Kopf wie in den Systemeinstellungen: App-Symbol, Titel, kurze Erklärung.
        let appIcon = NSImageView(image: NSApp.applicationIconImage ?? NSImage())
        appIcon.imageScaling = .scaleProportionallyUpOrDown
        appIcon.translatesAutoresizingMaskIntoConstraints = false
        appIcon.widthAnchor.constraint(equalToConstant: 44).isActive = true
        appIcon.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let headerTitle = textLabel("Eine Windows-Basis für alle Räume", font: Typo.bodyEmphasized)
        let headerDesc = textLabel("Räume trennen Programme und Dateien. Laufzeiten, Systemfunktionen und Grafik werden für alle Räume gemeinsam verwaltet und bei Updates automatisch angeglichen.",
                                   font: Typo.caption, color: .secondaryLabelColor, wraps: true)
        headerDesc.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let headerTexts = NSStackView(views: [headerTitle, headerDesc])
        headerTexts.orientation = .vertical
        headerTexts.alignment = .leading
        headerTexts.spacing = 2
        let headerRow = NSStackView(views: [appIcon, headerTexts])
        headerRow.spacing = 12
        headerRow.alignment = .centerY
        let headerCard = CardView(radius: 12)
        headerCard.addSubview(headerRow)
        pin(headerRow, to: headerCard, insets: NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12))
        add(headerCard, spacingAfter: 22)

        func makeSwitch(_ on: Bool, label: String) -> NSSwitch {
            let sw = NSSwitch()
            sw.state = on ? .on : .off
            sw.setAccessibilityLabel(label)
            return sw
        }

        func addGroup(title: String, rows: [NSView]) {
            let heading = textLabel(title, font: Typo.bodyEmphasized)
            add(heading, spacingAfter: 8)
            add(GroupedList(rows: rows), spacingAfter: 22)
        }

        // Gruppe 1: Overlays & Kiosk
        overlaySwitch = makeSwitch(Settings.shared.overlayEnabled, label: "Kiosk-Apps als Overlay")
        shortcutRecorder = ShortcutRecorder()
        browserSwitch = makeSwitch(Settings.shared.browserOverlayEnabled, label: "Browser als Overlay")
        browserRecorder = ShortcutRecorder(shortcut: Settings.shared.browserOverlayShortcut,
                                           label: "Tastenkombination für das Browser-Overlay")
        addGroup(title: "Kiosk und Browser-Overlay", rows: [
            formRow(title: "Kiosk-Apps als Overlay über anderen Apps",
                    subtitle: "Vollbild-Kiosk-Programme lassen sich per Tastenkombination verkleinern.",
                    control: overlaySwitch),
            formRow(title: "Kiosk verkleinern oder vergrößern", control: shortcutRecorder),
            formRow(title: "Browser als Overlay über allen Fenstern",
                    subtitle: "Bleibt auch über Vollbild-Spielen und Kiosk-Apps oben. Die Durchsichtigkeit stellst du direkt im Browser ein.",
                    control: browserSwitch),
            formRow(title: "Browser ein- und ausblenden", control: browserRecorder),
        ])

        // Gruppe 2: Leistung & Pflege
        hudSwitch = makeSwitch(Settings.shared.metalHUD, label: "Leistungsanzeige (FPS)")
        cleanupSwitch = makeSwitch(Settings.shared.autoCleanup, label: "Leerlaufende Räume automatisch beenden")
        autoUpdateSwitch = makeSwitch(Settings.shared.autoUpdate, label: "Automatisch nach Updates suchen")
        addGroup(title: "Leistung und Wartung", rows: [
            formRow(title: "Leistungsanzeige (FPS) in Spielen",
                    subtitle: "Zeigt Apples Metal-HUD ab dem nächsten Start.",
                    control: hudSwitch),
            formRow(title: "Leerlaufende Räume automatisch beenden",
                    subtitle: "Beendet verwaiste Hintergrundprozesse nach fünf Minuten ohne offene Fenster.",
                    control: cleanupSwitch),
            formRow(title: "Automatisch nach Updates suchen",
                    subtitle: "Prüft beim Start und alle vier Stunden auf neue Virtual-Versionen.",
                    control: autoUpdateSwitch),
        ])

        // Untere Aktionsleiste
        let bottomSep = HairlineView()
        let cancel = NSButton(title: "Abbrechen", target: self, action: #selector(cancelAndClose))
        cancel.keyEquivalent = "\u{1b}"
        cancel.bezelStyle = .push
        let save = NSButton(title: "Sichern", target: self, action: #selector(saveAndClose))
        save.keyEquivalent = "\r"
        save.bezelStyle = .push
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
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -4),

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
