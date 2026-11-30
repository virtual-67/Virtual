import XCTest
import Carbon
@testable import Virtual

final class ShortcutTests: XCTestCase {
    func testBrowserDefaultUsesControlOptionAndLayoutAwareZ() {
        let value = OverlayController.Shortcut.browserStandard
        XCTAssertEqual(value.modifiers, UInt32(controlKey | optionKey))
        XCTAssertEqual(value.key, OverlayController.Shortcut.standard.key)
        XCTAssertEqual(value.title, "⌃⌥Z")
    }

    func testOldStockBrowserShortcutMigratesWithoutOverwritingCustomBindings() {
        let defaults = UserDefaults.standard
        let names = ["browserOverlayKey", "browserOverlayModifiers", "browserOverlayTitle"]
        let saved = names.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(names, saved) {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }
        defaults.set(kVK_ANSI_B, forKey: names[0])
        defaults.set(Int(controlKey | optionKey), forKey: names[1])
        defaults.set("⌃⌥B", forKey: names[2])
        XCTAssertEqual(Settings.shared.browserOverlayShortcut, .browserStandard)
        let custom = OverlayController.Shortcut(key: 18, modifiers: UInt32(cmdKey | controlKey), title: "⌃⌘1")
        Settings.shared.browserOverlayShortcut = custom
        XCTAssertEqual(Settings.shared.browserOverlayShortcut, custom)
    }

    func testLegacyBundlePreferencesMigrateOnceWithoutOverwritingExistingValues() {
        let legacySuite = "com.oezdek.virtual.test.legacy.\(UUID().uuidString)"
        let targetSuite = "com.oezdek.virtual.test.target.\(UUID().uuidString)"
        let legacy = UserDefaults(suiteName: legacySuite)!
        let target = UserDefaults(suiteName: targetSuite)!
        defer {
            legacy.removePersistentDomain(forName: legacySuite)
            target.removePersistentDomain(forName: targetSuite)
        }

        legacy.set(true, forKey: "overlayEnabled")
        legacy.set("https://example.org", forKey: "browserOverlayURL")
        target.set("https://kept.example", forKey: "browserOverlayURL")

        Settings.migrateLegacyPreferencesIfNeeded(into: target, legacySuiteName: legacySuite,
                                                  bundleIdentifier: "com.oezdek.virtual")

        XCTAssertEqual(target.bool(forKey: "overlayEnabled"), true)
        XCTAssertEqual(target.string(forKey: "browserOverlayURL"), "https://kept.example")

        // Zweiter Lauf überschreibt nichts mehr (Migration läuft genau einmal).
        target.set(false, forKey: "overlayEnabled")
        Settings.migrateLegacyPreferencesIfNeeded(into: target, legacySuiteName: legacySuite,
                                                  bundleIdentifier: "com.oezdek.virtual")
        XCTAssertEqual(target.bool(forKey: "overlayEnabled"), false)
    }
}
