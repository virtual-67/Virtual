import Foundation
import Carbon

/// Zentrale Einstellungen und Pfade. Werte liegen in UserDefaults,
/// mit sinnvollen Vorgaben relativ zu ~/WinMac_Virtual.
final class Settings {
    static let shared = Settings()

    private let defaults = UserDefaults.standard

    private init() {
        Self.migrateLegacyPreferencesIfNeeded(into: defaults)
    }

    /// Übernimmt einmalig bestehende Einstellungen aus der früheren Bundle-ID,
    /// ohne bereits unter `com.oezdek.virtual` gesetzte Werte zu überschreiben.
    static func migrateLegacyPreferencesIfNeeded(into defaults: UserDefaults,
                                                 legacySuiteName: String = "com.oezdek.winmacvirtual",
                                                 bundleIdentifier: String? = Bundle.main.bundleIdentifier) {
        let marker = "didMigrateLegacyBundleDefaults"
        guard bundleIdentifier == "com.oezdek.virtual", !defaults.bool(forKey: marker) else { return }
        if let legacy = UserDefaults(suiteName: legacySuiteName)?.persistentDomain(forName: legacySuiteName) {
            for (key, value) in legacy where defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
        }
        defaults.set(true, forKey: marker)
    }

    enum Key {
        static let runtimePath = "runtimePath"
        static let prefixPath   = "prefixPath"
        static let windowsVersion = "windowsVersion"
        static let didInitPrefix  = "didInitPrefix"
        static let autoUpdate     = "autoUpdate"
        static let lastUpdateCheck = "lastUpdateCheck"
    }

    /// ~/WinMac_Virtual – fester Wurzelordner des Projekts.
    var root: URL {
        if let path = ProcessInfo.processInfo.environment["WINMAC_ROOT"] { return URL(fileURLWithPath: path) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("WinMac_Virtual")
    }

    /// Read-only setup assets shipped with the app; user data always stays in root.
    var assetsRoot: URL {
        if let path = ProcessInfo.processInfo.environment["WINMAC_ASSETS_ROOT"] { return URL(fileURLWithPath: path) }
        if let engine = Bundle.main.resourceURL?.appendingPathComponent("Engine"),
           FileManager.default.fileExists(atPath: engine.appendingPathComponent("engine-version").path) { return engine }
        // Schlanke App (Release-Download): die von Virtual geladene Engine unter Application Support.
        if FileManager.default.fileExists(atPath: EngineStore.folder.appendingPathComponent("engine-version").path) { return EngineStore.folder }
        return root
    }

    var preparationVersion: String {
        let engine = (try? String(contentsOf: assetsRoot.appendingPathComponent("engine-version"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let paths = [assetsRoot.appendingPathComponent("scripts/init-prefix.sh"),
                     runtimePath.appendingPathComponent("wine-build/lib/wine/x86_64-unix/ntdll.so")]
        let dates = paths.map { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0).description }
        return "3|\(RuntimeBaseline.revision)|\(RuntimeBaseline.graphicsBackend)|\(D3DMetal.activeVersion ?? "")|\(runtimePath.path)|\(engine ?? dates.joined(separator: "|"))"
    }

    /// Ordner mit den `virtual*`-Befehlen (erzeugt von build-wine.sh bzw. make-runtime-from-brew.sh).
    var runtimePath: URL {
        get {
            if let path = ProcessInfo.processInfo.environment["WINMAC_RUNTIME"] { return URL(fileURLWithPath: path) }
            return assetsRoot.appendingPathComponent("runtime")
        }
        set { defaults.set(newValue.path, forKey: Key.runtimePath) }
    }

    /// Das `virtual`-Startprogramm im Runtime-Ordner.
    var virtualBinary: URL { runtimePath.appendingPathComponent("bin/virtual") }
    var virtualBoot: URL { runtimePath.appendingPathComponent("bin/virtualboot") }
    var virtualServer: URL { runtimePath.appendingPathComponent("bin/virtualserver") }

    /// Windows-Umgebung (WINEPREFIX).
    var prefixPath: URL {
        get {
            if let s = defaults.string(forKey: Key.prefixPath), !s.isEmpty {
                return URL(fileURLWithPath: (s as NSString).expandingTildeInPath)
            }
            return root.appendingPathComponent("prefix")
        }
        set { defaults.set(newValue.path, forKey: Key.prefixPath) }
    }

    var logsPath: URL { root.appendingPathComponent("logs") }

    /// Löscht Programm-Protokolle (*.log direkt im Ordner), die älter als `days` Tage sind.
    /// Unterordner wie Testberichte bleiben unberührt.
    static func pruneLogs(in folder: URL, olderThan days: Int) {
        let fm = FileManager.default
        let limit = Date().addingTimeInterval(-Double(days) * 86_400)
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return }
        for file in files where file.pathExtension.lowercased() == "log" {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let date = values.contentModificationDate, date < limit else { continue }
            try? fm.removeItem(at: file)
        }
    }

    /// Vorgegebene Windows-Version (für Erststart-Einrichtung).
    var windowsVersion: String {
        get { defaults.string(forKey: Key.windowsVersion) ?? "win10" }
        set { defaults.set(newValue, forKey: Key.windowsVersion) }
    }

    var didInitPrefix: Bool {
        get { defaults.bool(forKey: Key.didInitPrefix) }
        set { defaults.set(newValue, forKey: Key.didInitPrefix) }
    }

    /// Beim Start und danach alle paar Stunden auf GitHub nach einer neueren Version suchen.
    var autoUpdate: Bool {
        get { defaults.object(forKey: Key.autoUpdate) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.autoUpdate) }
    }

    var lastUpdateCheck: Date? {
        get { defaults.object(forKey: Key.lastUpdateCheck) as? Date }
        set { defaults.set(newValue, forKey: Key.lastUpdateCheck) }
    }

    var overlayEnabled: Bool {
        get { defaults.object(forKey: "overlayEnabled") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "overlayEnabled") }
    }
    /// Räume ohne Programm und Fenster nach einer Weile beenden, verwaiste Wine-Prozesse entfernen (Housekeeper).
    var autoCleanup: Bool {
        get { defaults.object(forKey: "autoCleanup") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "autoCleanup") }
    }
    /// Apples Metal-Leistungsanzeige (FPS, GPU-Zeit) in gestarteten Programmen.
    var metalHUD: Bool {
        get { defaults.object(forKey: "metalHUD") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "metalHUD") }
    }
    /// Browser-Overlay über allen Fenstern (eigene Tastenkombination, Standard ⌃⌥Z).
    var browserOverlayEnabled: Bool {
        get { defaults.object(forKey: "browserOverlayEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "browserOverlayEnabled") }
    }

    var browserOverlayShortcut: OverlayController.Shortcut {
        get {
            guard defaults.object(forKey: "browserOverlayKey") != nil else {
                return .browserStandard
            }
            if defaults.integer(forKey: "browserOverlayKey") == kVK_ANSI_B,
               defaults.integer(forKey: "browserOverlayModifiers") == Int(controlKey | optionKey),
               defaults.string(forKey: "browserOverlayTitle") == "⌃⌥B" { return .browserStandard }
            return .init(key: UInt32(defaults.integer(forKey: "browserOverlayKey")),
                         modifiers: UInt32(defaults.integer(forKey: "browserOverlayModifiers")),
                         title: defaults.string(forKey: "browserOverlayTitle") ?? "⌃⌥Z")
        }
        set {
            defaults.set(Int(newValue.key), forKey: "browserOverlayKey")
            defaults.set(Int(newValue.modifiers), forKey: "browserOverlayModifiers")
            defaults.set(newValue.title, forKey: "browserOverlayTitle")
        }
    }

    var overlayShortcut: OverlayController.Shortcut {
        get {
            guard defaults.object(forKey: "overlayKey") != nil else { return .standard }
            return .init(key: UInt32(defaults.integer(forKey: "overlayKey")),
                         modifiers: UInt32(defaults.integer(forKey: "overlayModifiers")),
                         title: defaults.string(forKey: "overlayTitle") ?? "⌥⌘Z")
        }
        set {
            defaults.set(Int(newValue.key), forKey: "overlayKey")
            defaults.set(Int(newValue.modifiers), forKey: "overlayModifiers")
            defaults.set(newValue.title, forKey: "overlayTitle")
        }
    }

    /// Prüft, ob eine lauffähige Runtime vorhanden ist.
    var runtimeIsInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: virtualBinary.path)
    }
}
