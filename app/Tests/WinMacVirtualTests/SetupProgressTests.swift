import XCTest
@testable import WinMacVirtual

final class SetupProgressTests: XCTestCase {
    func testChunkedLogsCompleteOnlyPreviousSuccessfulSteps() {
        var progress = SetupProgress(components: ["vcrun2026", "dotnetdesktop8-x64"])
        progress.receive("==> Richte Windows-Komponente ein: vcrun")
        XCTAssertEqual(progress.percent, 0)
        progress.receive("2026\n")
        XCTAssertEqual(progress.percent, 12)
        progress.receive("==> Richte Windows-Komponente ein: dotnetdesktop8-x64\n")
        XCTAssertEqual(progress.percent, 25)
        progress.receive("==> Microsoft.WindowsDesktop.App 8.0 (x64) ist eingerichtet.\n")
        XCTAssertEqual(progress.percent, 37)
    }

    func testMigrationIsMonotonicAndNeverFinishesOnLogTextAlone() {
        var progress = SetupProgress(components: ["vcrun2026"])
        progress.receive("==> Aktualisiere den bestehenden Raum auf die gemeinsame Windows-Basis…\n")
        XCTAssertEqual(progress.percent, 50)
        progress.receive("==> Richte Windows-Komponente ein: vcrun2026\n")
        let previous = progress.percent
        progress.receive("==> Aktualisiere den bestehenden Raum auf die gemeinsame Windows-Basis…\n")
        XCTAssertGreaterThanOrEqual(progress.percent, previous)
        progress.receive("==> Gemeinsame Windows-Unterstützung ist vollständig eingerichtet.\n")
        XCTAssertEqual(progress.percent, 99)
        progress.finish(succeeded: false)
        XCTAssertEqual(progress.percent, 99)
        progress.finish(succeeded: true)
        XCTAssertEqual(progress.percent, 100)
    }
}
