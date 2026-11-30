import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var mainController: MainWindowController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        mainController = MainWindowController()
        mainController.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        // Für Prüf-Screenshots ohne Mausklicks: VIRTUAL_SHOW=settings | browser | <Programmname>.
        if let show = ProcessInfo.processInfo.environment["VIRTUAL_SHOW"], !show.isEmpty {
            DispatchQueue.main.async { [weak self] in
                if show == "settings" { SettingsWindowController.shared.showWindow(nil) }
                else if show == "browser" { BrowserOverlay.shared.toggle() }
                else if let program = Library.shared.programs.first(where: { $0.name == show }) { self?.mainController.selectProgram(program) }
            }
        }

        NotificationCenter.default.addObserver(forName: Handoff.didSelectProgram, object: nil, queue: .main) { [weak self] note in
            guard let id = note.userInfo?["program"] as? UUID,
                  let program = Library.shared.programs.first(where: { $0.id == id }) else { return }
            self?.mainController.selectProgram(program)
            self?.mainController.window?.makeKeyAndOrderFront(nil)
        }
        RoomWatcher.shared.start()
        Housekeeper.shared.start()
        let logs = Settings.shared.logsPath
        DispatchQueue.global(qos: .utility).async { Settings.pruneLogs(in: logs, olderThan: 14) }
        _ = OverlayController.shared   // Tastenkombination für Kiosk-Apps, solange Programme laufen
        BrowserOverlay.shared.update()  // Browser-Overlay, immer per Tastenkombination erreichbar
        let urls = pendingURLs
        pendingURLs.removeAll()
        urls.forEach { Handoff.shared.open($0) }
        // Schlanke App ohne Engine: erst die Engine anbieten, dann nach Updates suchen.
        EngineSetup.shared.checkOnLaunch()
        GamesEngine.refreshIfNeeded()   // Spiele-Engine für D3DMetal nach Engine-Updates nachziehen
        Updater.shared.checkOnLaunch()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !Settings.shared.browserOverlayEnabled
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { mainController.window?.makeKeyAndOrderFront(nil) }
        return true
    }

    /// Virtual beenden lässt gestartete Windows-Programme weiterlaufen (wie ein Launcher):
    /// Sie hängen weder an Virtuals Prozess noch an einer Pipe von Virtual. Beenden kann man
    /// sie selbst oder über „Alles beenden“ auf der Raum-Seite. Räume, in denen nur noch
    /// Hintergrundprozesse ohne Fenster laufen, schließt der Housekeeper dabei gleich mit.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard mainController?.canTerminate() != false else { return .terminateCancel }
        Housekeeper.shared.cleanUpOnQuit()
        return .terminateNow
    }

    private var pendingURLs: [URL] = []

    // LaunchServices kann URLs vor applicationDidFinishLaunching zustellen.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard mainController != nil else { pendingURLs.append(contentsOf: urls); return }
        urls.forEach { Handoff.shared.open($0) }
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        application(sender, open: [URL(fileURLWithPath: filename)])
        return true
    }

    /// Standard-Infofenster mit Dank (Credits) unter der Versionsnummer.
    @objc private func showAbout() {
        let credits = NSMutableAttributedString(string: "Großer Dank an Johannes Grof für seine Hilfe bei Virtual.",
            attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                         .foregroundColor: NSColor.secondaryLabelColor])
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        credits.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: credits.length))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appItem.submenu = appMenu
        appMenu.addItem(withTitle: "Über Virtual", action: #selector(showAbout), keyEquivalent: "")
        appMenu.addItem(withTitle: "Kiosk-App verkleinern/vergrößern", action: #selector(toggleOverlay), keyEquivalent: "")
        appMenu.addItem(withTitle: "Browser-Overlay ein-/ausblenden", action: #selector(toggleBrowserOverlay), keyEquivalent: "")
        appMenu.addItem(withTitle: "Nach Updates suchen…", action: #selector(checkForUpdates), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Einstellungen…", action: #selector(openSettings), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Virtual beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let fileItem = NSMenuItem()
        mainMenu.addItem(fileItem)
        let fileMenu = NSMenu(title: "Ablage")
        fileItem.submenu = fileMenu
        fileMenu.addItem(withTitle: "Programm hinzufügen…", action: #selector(addFromMenu), keyEquivalent: "o")
        fileMenu.addItem(withTitle: "Windows-Programme importieren…", action: #selector(importFromMenu), keyEquivalent: "I")
        fileMenu.addItem(withTitle: "Schließen", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Bearbeiten")
        editItem.submenu = editMenu
        editMenu.addItem(withTitle: "Ausschneiden", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Kopieren", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Einfügen", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Alles auswählen", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        NSApp.mainMenu = mainMenu
    }

    @objc private func toggleOverlay() { OverlayController.shared.toggle() }
    @objc private func toggleBrowserOverlay() { BrowserOverlay.shared.toggle() }
    @objc private func openSettings() { SettingsWindowController.shared.showWindow(nil) }
    @objc private func checkForUpdates() { Updater.shared.check(interactive: true) }
    @objc private func importFromMenu() { mainController.importPrograms() }
    @objc private func addFromMenu() { mainController.window?.makeKeyAndOrderFront(nil); mainController.addProgram() }
}
