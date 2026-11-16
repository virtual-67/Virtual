import XCTest
import AppKit
import CoreGraphics
@testable import WinMacVirtual

final class BrowserOverlayTests: XCTestCase {
    func testPresentationLevelStaysAboveCapturedWineWindowsWithinQuartzLimit() {
        XCTAssertGreaterThan(OverlayPanel.presentationLevel.rawValue, Int(CGShieldingWindowLevel()) + 2)
        XCTAssertLessThanOrEqual(OverlayPanel.presentationLevel.rawValue, Int(CGWindowLevelForKey(.maximumWindow)))
    }

    func testClosingMainWindowKeepsEnabledBrowserHotkeyHostAlive() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "browserOverlayEnabled")
        defer {
            if let previous { defaults.set(previous, forKey: "browserOverlayEnabled") }
            else { defaults.removeObject(forKey: "browserOverlayEnabled") }
        }
        let delegate = AppDelegate()
        Settings.shared.browserOverlayEnabled = true
        XCTAssertFalse(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
        Settings.shared.browserOverlayEnabled = false
        XCTAssertTrue(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
    }
}
