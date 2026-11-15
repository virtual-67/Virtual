import AppKit

/// Apples D3DMetal (aus dem Game Porting Toolkit) übersetzt DirectX 11/12 direkt auf Metal und
/// macht viele Spiele deutlich schneller als DXVK. Apples Lizenz erlaubt nicht, dass Virtual es
/// mitliefert: Jeder lädt das Toolkit selbst bei Apple (kostenlos, Apple-ID), Virtual übernimmt
/// es aus der heruntergeladenen DMG nach ~/Library/Application Support/Virtual/D3DMetal/<Version>.
/// Dazu gehört eine eigene Spiele-Engine (Klon der Engine mit passender ntdll.so), siehe
/// `GamesEngine`.
enum D3DMetal {
    static let didChange = Notification.Name("WinMacVirtual.d3dmetal.didChange")
    /// Apples Download-Seite (Anmeldung mit Apple-ID); dort „Game Porting Toolkit“ laden.
    static let downloadPage = URL(string: "https://developer.apple.com/download/all/?q=Game%20Porting%20Toolkit")!

    static var support: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Virtual", isDirectory: true)
    }
    static var root: URL {
        if let path = ProcessInfo.processInfo.environment["VIRTUAL_D3DMETAL_ROOT"] { return URL(fileURLWithPath: path) }
        return support.appendingPathComponent("D3DMetal", isDirectory: true)
    }

    /// D3DMetal läuft nur auf Macs mit Apple-Chip und ab macOS 14 (Apples Game Porting Toolkit 2/3).
    static var isSupported: Bool {
        EngineSetup.isAppleSilicon && ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0))
    }
    /// DXMT (winemetal.so) braucht macOS 15.
    static var dxmtSupported: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0))
    }

    static func isValid(_ folder: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: folder.appendingPathComponent("wine/x86_64-windows/d3d11.dll").path)
            && fm.fileExists(atPath: folder.appendingPathComponent("external/D3DMetal.framework").path)
            && fm.fileExists(atPath: folder.appendingPathComponent("external/libd3dshared.dylib").path)
    }

    static var installedVersions: [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { isValid(root.appendingPathComponent($0)) }.sorted { isNewer($0, than: $1) }
    }
    static var isInstalled: Bool { !installedVersions.isEmpty }

    /// Die zuletzt übernommene Version, sonst die neueste. setup-graphics.sh bekommt sie als
    /// VIRTUAL_D3DMETAL_VERSION (es selbst würde „4.0b3“ für neuer als „4.0“ halten).
    static var activeVersion: String? {
        let chosen = (try? String(contentsOf: root.appendingPathComponent("current"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let chosen, isValid(root.appendingPathComponent(chosen)) { return chosen }
        return installedVersions.first
    }

    // MARK: Versionen

    /// „Game_Porting_Toolkit_4.0_beta_3.dmg“, „Evaluation environment for Windows games 3.0.dmg“ → 4.0b3, 3.0
    static func version(fromName name: String) -> String? {
        let pattern = #"([0-9]+(?:\.[0-9]+)+)(?:[ _-]*beta[ _-]*([0-9]+))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
              let number = Range(match.range(at: 1), in: name) else { return nil }
        var version = String(name[number])
        if let beta = Range(match.range(at: 2), in: name) { version += "b" + name[beta] }
        return version
    }

    /// Zahlen von vorn vergleichen; eine Beta ist älter als die fertige Version derselben Nummer.
    static func isNewer(_ a: String, than b: String) -> Bool {
        func key(_ v: String) -> ([Int], Int) {
            let parts = v.split(separator: "b", maxSplits: 1)
            let numbers = parts.first.map { $0.split(separator: ".").map { Int($0) ?? 0 } } ?? []
            return (numbers, parts.count > 1 ? Int(parts[1]) ?? 0 : Int.max)
        }
        let (na, ba) = key(a), (nb, bb) = key(b)
        for i in 0..<max(na.count, nb.count) {
            let x = i < na.count ? na[i] : 0, y = i < nb.count ? nb[i] : 0
            if x != y { return x > y }
        }
        return ba > bb
    }

    static func looksLikeToolkit(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased().replacingOccurrences(of: "_", with: " ")
        return url.pathExtension.lowercased() == "dmg"
            && (name.hasPrefix("game porting toolkit") || name.hasPrefix("evaluation environment for windows games"))
    }

    /// Neueste vollständig geladene Toolkit-DMG in „Downloads“ (Safari/Chrome legen während des
    /// Ladens .download/.crdownload an, die zählen nicht).
    static func downloadedToolkit() -> URL? {
        let downloads = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: downloads, includingPropertiesForKeys: nil)) ?? []
        return files.filter(looksLikeToolkit)
            .compactMap { url in version(fromName: url.lastPathComponent).map { (url, $0) } }
            .sorted { isNewer($0.1, than: $1.1) }
            .first?.0
    }

    // MARK: Import

    /// Übernimmt D3DMetal aus Apples DMG (äußeres „Game Porting Toolkit“ oder inneres
    /// „Evaluation environment“). Gibt die Version zurück. Läuft im Hintergrund.
    @discardableResult
    static func importToolkit(from dmg: URL, progress: @escaping (String) -> Void = { _ in }) throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let work = root.appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        var mounts: [URL] = []
        defer {
            for mount in mounts.reversed() { try? Updater.run("/usr/bin/hdiutil", ["detach", "-force", mount.path]) }
            try? fm.removeItem(at: work)
        }
        func attach(_ image: URL) throws -> URL {
            let mount = work.appendingPathComponent("mount\(mounts.count)", isDirectory: true)
            try fm.createDirectory(at: mount, withIntermediateDirectories: true)
            do {
                try Updater.run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noverify", "-noautoopen",
                                                      "-mountpoint", mount.path, image.path])
            } catch { throw ImportError("„\(image.lastPathComponent)“ ließ sich nicht öffnen. Ist der Download vollständig?") }
            mounts.append(mount)
            return mount
        }

        progress("Öffne \(dmg.lastPathComponent) …")
        var mount = try attach(dmg)
        var versionName = dmg.lastPathComponent
        if !fm.fileExists(atPath: mount.appendingPathComponent("redist/lib").path) {
            let inner = ((try? fm.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil)) ?? [])
                .first { $0.pathExtension.lowercased() == "dmg" && $0.lastPathComponent.lowercased().hasPrefix("evaluation environment") }
            guard let inner else { throw ImportError("In „\(dmg.lastPathComponent)“ ist kein D3DMetal. Bitte das „Game Porting Toolkit“ von Apple wählen.") }
            progress("Öffne \(inner.lastPathComponent) …")
            versionName = inner.lastPathComponent
            mount = try attach(inner)
        }
        let lib = mount.appendingPathComponent("redist/lib", isDirectory: true)
        guard let version = version(fromName: versionName) ?? version(fromName: dmg.lastPathComponent) else {
            throw ImportError("Die Version von „\(versionName)“ ist nicht erkennbar.")
        }

        progress("Übernehme D3DMetal \(version) …")
        let stage = work.appendingPathComponent(version, isDirectory: true)
        // ditto behält Apples Symlinks (x86_64-unix/*.so → libd3dshared.dylib); Kopien davon stürzen ab.
        try Updater.run("/usr/bin/ditto", [lib.path, stage.path])
        for extra in ["License.rtf", "Acknowledgements.rtf"] {
            let file = mount.appendingPathComponent(extra)
            if fm.fileExists(atPath: file.path) { try? fm.copyItem(at: file, to: stage.appendingPathComponent(extra)) }
        }
        guard isValid(stage) else { throw ImportError("Das Toolkit ist unvollständig (D3DMetal.framework oder d3d11.dll fehlt).") }
        // Apples Unix-Teile müssen Links auf libd3dshared.dylib bleiben (zwei Kopien = Absturz).
        let unix = stage.appendingPathComponent("wine/x86_64-unix", isDirectory: true)
        for name in (try? fm.contentsOfDirectory(atPath: unix.path)) ?? [] where name.hasSuffix(".so") {
            let type = try? fm.attributesOfItem(atPath: unix.appendingPathComponent(name).path)[.type] as? FileAttributeType
            guard type == .typeSymbolicLink else { throw ImportError("Das Toolkit ist beschädigt (\(name) ist kein Verweis auf libd3dshared.dylib).") }
        }
        // Von Apple signiert; ohne Quarantäne fragt macOS beim ersten Spiel nicht nach.
        try? Updater.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", stage.path])

        let target = root.appendingPathComponent(version, isDirectory: true)
        if fm.fileExists(atPath: target.path) {
            _ = try fm.replaceItemAt(target, withItemAt: stage)
        } else {
            try fm.moveItem(at: stage, to: target)
        }
        // Die gerade übernommene Version nimmt setup-graphics.sh ab jetzt (sonst die neueste).
        try? version.write(to: root.appendingPathComponent("current"), atomically: true, encoding: .utf8)
        DispatchQueue.main.async { NotificationCenter.default.post(name: didChange, object: nil) }
        return version
    }

    struct ImportError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}

/// Die Spiele-Engine für D3DMetal: ein APFS-Klon der Engine, dessen ntdll.so CrossOvers
/// TEB-Spiegelung behält (ohne Patch 0028), weil D3DMetal Mach-O- und PE-Code direkt mischt.
/// Die passende ntdll.so liegt in der App (Resources/D3DMetal, gebaut von
/// scripts/build-d3dmetal-ntdll.sh) und gehört genau zu einer Engine-ntdll.so („pairs-with“).
/// Virtual legt die Spiele-Engine selbst an und erneuert sie nach Engine-Updates, aber nie,
/// solange noch ein Programm daraus läuft.
enum GamesEngine {
    static var folder: URL {
        if let path = ProcessInfo.processInfo.environment["VIRTUAL_GAMES_ENGINE"] { return URL(fileURLWithPath: path) }
        return D3DMetal.support.appendingPathComponent("Engines/d3dmetal", isDirectory: true)
    }
    static let ntdllPath = "wine-build/lib/wine/x86_64-unix/ntdll.so"
    private static var bundled: URL? { Bundle.main.resourceURL?.appendingPathComponent("D3DMetal", isDirectory: true) }
    private static var marker: URL { folder.appendingPathComponent(".virtual-base") }

    /// Kennung aus Engine-Version und passender ntdll; ändert sich bei jedem Engine-Update.
    static func expectedBase() -> String? {
        let runtime = Settings.shared.runtimePath
        guard let bundled, let pairs = try? String(contentsOf: bundled.appendingPathComponent("pairs-with"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
              FileManager.default.fileExists(atPath: bundled.appendingPathComponent("ntdll.so").path),
              let engineSo = try? Updater.sha256(of: runtime.appendingPathComponent(ntdllPath)),
              engineSo == pairs else { return nil }
        return "\(Updater.engineVersion(at: Settings.shared.assetsRoot) ?? "dev")|\(pairs)"
    }

    static var isCurrent: Bool {
        guard let base = expectedBase() else { return false }
        return (try? String(contentsOf: marker, encoding: .utf8)) == base
            && FileManager.default.isExecutableFile(atPath: folder.appendingPathComponent("runtime/bin/virtual").path)
    }

    static var isInUse: Bool {
        let prefix = folder.resolvingSymlinksInPath().path + "/"
        return Housekeeper.wineProcesses().contains { URL(fileURLWithPath: $0.executable).standardized.path.hasPrefix(prefix) }
    }

    /// Legt die Spiele-Engine an oder erneuert sie. Läuft im Hintergrund.
    static func build() throws {
        guard let base = expectedBase(), let bundled else {
            throw D3DMetal.ImportError("Diese Virtual-Version bringt keine passende Spiele-Engine für ihre Windows-Engine mit. Bitte Virtual aktualisieren (Virtual → Nach Updates suchen…).")
        }
        guard !isInUse else {
            throw D3DMetal.ImportError("Aus der Spiele-Engine laufen noch Programme. Bitte zuerst die Spiele beenden.")
        }
        let fm = FileManager.default
        let parent = folder.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let stage = parent.appendingPathComponent(".d3dmetal-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }
        // APFS-Klon: kostet praktisch keinen Platz und dauert Sekunden.
        try Updater.run("/bin/cp", ["-cR", Settings.shared.runtimePath.path, stage.appendingPathComponent("runtime").path])
        let so = stage.appendingPathComponent("runtime").appendingPathComponent(ntdllPath)
        try fm.removeItem(at: so)
        try fm.copyItem(at: bundled.appendingPathComponent("ntdll.so"), to: so)
        try """
        Virtual Spiele-Engine (von Virtual angelegt, nicht verteilen)
        Klon der Windows-Engine mit ntdll.so ohne Patch 0028 (macOS-TEB/GSBASE), weil Apples
        D3DMetal PE- und Mach-O-Code direkt mischt. D3DMetal liegt unter ../../D3DMetal/<Version>.

        """.write(to: stage.appendingPathComponent("VIRTUAL-ENGINE.txt"), atomically: true, encoding: .utf8)
        try base.write(to: stage.appendingPathComponent(".virtual-base"), atomically: true, encoding: .utf8)
        if fm.fileExists(atPath: folder.path) {
            _ = try fm.replaceItemAt(folder, withItemAt: stage)
        } else {
            try fm.moveItem(at: stage, to: folder)
        }
    }

    /// Nach einem Engine-Update: vorhandene Spiele-Engine still erneuern, sobald nichts daraus läuft.
    static func refreshIfNeeded() {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        DispatchQueue.global(qos: .utility).async {
            guard expectedBase() != nil, !isCurrent, !isInUse else { return }
            do { try build() } catch { NSLog("Virtual: Spiele-Engine nicht erneuert: \(error.localizedDescription)") }
        }
    }
}

/// Führt durch die Einrichtung: Toolkit finden oder bei Apple laden lassen, übernehmen,
/// Spiele-Engine anlegen. Danach stellt der Aufrufer den Raum auf D3DMetal um.
final class D3DMetalSetup {
    static let shared = D3DMetalSetup()
    private var waiting: WaitingWindow?
    private var busy = false

    /// `ready` läuft auf dem Hauptthread, sobald Toolkit und Spiele-Engine bereitstehen.
    func prepare(_ ready: @escaping () -> Void) {
        guard D3DMetal.isSupported else {
            Self.show("D3DMetal geht auf diesem Mac nicht", "Apples D3DMetal gibt es nur für Macs mit Apple-Chip (M1 oder neuer) ab macOS 14. Auf diesem Mac nutzt Virtual DXVK.")
            return
        }
        guard !busy else { return }
        if D3DMetal.isInstalled { buildEngine(then: ready); return }
        if let dmg = D3DMetal.downloadedToolkit() { importToolkit(dmg, then: ready); return }

        let alert = NSAlert()
        alert.messageText = "Apple D3DMetal einrichten"
        alert.informativeText = "Mit D3DMetal laufen DirectX-11- und DirectX-12-Spiele direkt über Metal, meist deutlich schneller. Apple erlaubt nicht, dass Virtual es mitliefert – du lädst Apples „Game Porting Toolkit“ einmal selbst (kostenlos, Anmeldung mit deiner Apple-ID).\n\nVirtual übernimmt es danach automatisch aus „Downloads“ und stellt diesen Raum um."
        alert.addButton(withTitle: "Bei Apple laden")
        alert.addButton(withTitle: "Datei auswählen…")
        alert.addButton(withTitle: "Abbrechen")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            NSWorkspace.shared.open(D3DMetal.downloadPage)
            waitForDownload(then: ready)
        case .alertSecondButtonReturn:
            let panel = NSOpenPanel()
            panel.message = "Apples „Game Porting Toolkit“ (DMG) auswählen"
            panel.allowedContentTypes = [.diskImage]
            panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
            if panel.runModal() == .OK, let url = panel.url { importToolkit(url, then: ready) }
        default: break
        }
    }

    /// Eine aufs Dock-Symbol gezogene oder mit Virtual geöffnete Toolkit-DMG.
    func open(_ dmg: URL) {
        guard D3DMetal.isSupported else { prepare {}; return }
        importToolkit(dmg) {
            Self.show("D3DMetal ist eingerichtet", "Wähle in einem Raum unter „…“ → Grafik → „Apple D3DMetal“, um es für dessen Spiele zu nutzen.")
        }
    }

    private func waitForDownload(then ready: @escaping () -> Void) {
        waiting?.close()
        var lastSize: Int64 = -1
        let window = WaitingWindow(text: "Lade bei Apple das „Game Porting Toolkit“ herunter. Sobald es in „Downloads“ liegt, übernimmt Virtual es automatisch.")
        waiting = window
        window.onCancel = { [weak self] in self?.waiting = nil }
        window.poll(every: 2) { [weak self] in
            guard let self, let dmg = D3DMetal.downloadedToolkit() else { return false }
            let size = (try? dmg.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            defer { lastSize = size }
            guard size > 0, size == lastSize else { return false }   // erst, wenn die Datei fertig ist
            self.waiting = nil
            self.importToolkit(dmg, then: ready)
            return true
        }
    }

    private func importToolkit(_ dmg: URL, then ready: @escaping () -> Void) {
        busy = true
        let window = UpdateProgressWindow(title: "D3DMetal wird eingerichtet")
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try D3DMetal.importToolkit(from: dmg) { text in DispatchQueue.main.async { window.update(text, nil) } } }
            DispatchQueue.main.async {
                window.close()
                self.busy = false
                switch result {
                case .failure(let error): Self.show("D3DMetal nicht übernommen", error.localizedDescription)
                case .success: self.buildEngine(then: ready)
                }
            }
        }
    }

    private func buildEngine(then ready: @escaping () -> Void) {
        if GamesEngine.isCurrent { ready(); return }
        busy = true
        let window = UpdateProgressWindow(title: "D3DMetal wird eingerichtet")
        window.update("Bereite die Spiele-Engine vor …", nil)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try GamesEngine.build() }
            DispatchQueue.main.async {
                window.close()
                self.busy = false
                switch result {
                case .failure(let error): Self.show("Spiele-Engine nicht bereit", error.localizedDescription)
                case .success: ready()
                }
            }
        }
    }

    /// `Virtual --setup-d3dmetal [Toolkit.dmg]`: ohne Fenster übernehmen (sonst aus „Downloads“)
    /// und die Spiele-Engine anlegen. Den Raum stellt danach `setup-graphics.sh --d3dmetal` um.
    static func runFromCommandLine(dmg: URL?) -> Int32 {
        do {
            guard D3DMetal.isSupported else { throw D3DMetal.ImportError("D3DMetal braucht einen Mac mit Apple-Chip.") }
            if let source = dmg ?? (D3DMetal.isInstalled ? nil : D3DMetal.downloadedToolkit()) {
                let version = try D3DMetal.importToolkit(from: source) { print($0) }
                print("D3DMetal \(version) übernommen: \(D3DMetal.root.appendingPathComponent(version).path)")
            }
            guard D3DMetal.isInstalled else {
                throw D3DMetal.ImportError("Kein Game Porting Toolkit gefunden. Bitte bei Apple laden: \(D3DMetal.downloadPage.absoluteString)")
            }
            if !GamesEngine.isCurrent { print("Lege die Spiele-Engine an …"); try GamesEngine.build() }
            print("Spiele-Engine bereit: \(GamesEngine.folder.path)")
            return 0
        } catch {
            FileHandle.standardError.write("D3DMetal nicht eingerichtet: \(error.localizedDescription)\n".data(using: .utf8)!)
            return 1
        }
    }

    static func show(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}

/// Kleines Fenster „Warte auf …“ mit Abbrechen, das regelmäßig eine Bedingung prüft.
final class WaitingWindow {
    private let window: NSWindow
    private var timer: Timer?
    var onCancel: (() -> Void)?

    init(text: String) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Warte auf den Download"
        window.isReleasedWhenClosed = false
        let label = NSTextField(wrappingLabelWithString: text)
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        let cancel = NSButton(title: "Abbrechen", target: nil, action: nil)
        cancel.keyEquivalent = "\u{1b}"
        let content = NSView()
        window.contentView = content
        for view in [label, spinner, cancel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            spinner.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            spinner.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            label.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            label.leadingAnchor.constraint(equalTo: spinner.trailingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            cancel.topAnchor.constraint(greaterThanOrEqualTo: label.bottomAnchor, constant: 12),
            cancel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            cancel.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        ])
        cancel.target = self
        cancel.action = #selector(cancelled)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    /// `check` gibt true zurück, wenn das Warten vorbei ist; nach einer Stunde gibt es auf.
    func poll(every seconds: TimeInterval, _ check: @escaping () -> Bool) {
        let deadline = Date().addingTimeInterval(3600)
        // Hält das Fenster, bis close() den Timer beendet (auch wenn der Besitzer es schon losließ).
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [self] _ in
            if check() || Date() > deadline { close() }
        }
    }

    @objc private func cancelled() { close(); onCancel?() }

    func close() {
        timer?.invalidate()
        timer = nil
        window.close()
    }
}
