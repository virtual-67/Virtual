import XCTest
@testable import Virtual

final class SetupProgressTests: XCTestCase {
    func testChunkedLogsCompleteOnlyPreviousSuccessfulSteps() {
        var progress = SetupProgress(components: ["vcrun2026", "dotnetdesktop8-x64"])
        progress.receive("==> Richte Windows-Komponente ein: vcrun")
        XCTAssertEqual(progress.percent, 0)
        progress.receive("2026\n")
        XCTAssertEqual(progress.percent, 12)
        XCTAssertEqual(progress.currentStep, "vcrun2026")
        progress.receive("==> Richte Windows-Komponente ein: dotnetdesktop8-x64\n")
        XCTAssertEqual(progress.percent, 25)
        XCTAssertEqual(progress.currentStep, "dotnetdesktop8-x64")
        progress.receive("==> Microsoft.WindowsDesktop.App 8.0 (x64) ist eingerichtet.\n")
        XCTAssertEqual(progress.percent, 37)
    }

    func testMigrationIsMonotonicAndNeverFinishesOnLogTextAlone() {
        var progress = SetupProgress(components: ["vcrun2026"])
        progress.receive("==> Aktualisiere den bestehenden Raum auf die gemeinsame Windows-Basis…\n")
        XCTAssertEqual(progress.percent, 50)
        XCTAssertEqual(progress.currentStep, "Raum wird abgeglichen…")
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
        XCTAssertNil(progress.currentStep)
    }

    func testFastEngineReconcileAdvancesProgressSmoothlyFromZero() {
        var progress = SetupProgress(components: ["vcrun2026", "dotnetdesktop8-x64"])
        progress.receive("==> Alle Windows-Komponenten sind schon da – übernehme nur die Engine-Anpassungen…\n")
        XCTAssertEqual(progress.percent, 10)
        progress.receive("==> Lege Windows-Umgebung an (virtualboot)…\n")
        XCTAssertEqual(progress.percent, 25)
        progress.receive("==> Setze Version und Fingerprint-Registry (Windows 10 Pro / Build 19045)…\n")
        XCTAssertEqual(progress.percent, 55)
        progress.receive("==> Prüfe Registry…\n")
        XCTAssertEqual(progress.percent, 70)
        progress.receive("==> Richte DirectX 10/11 ein…\n")
        XCTAssertEqual(progress.percent, 80)
        progress.receive("     Grafik-Runtime eingerichtet (D3DMetal 4.0b3 über Metal).\n")
        XCTAssertEqual(progress.percent, 92)
        progress.receive("==> Einrichtung abgeschlossen.\n")
        XCTAssertEqual(progress.percent, 96)
        progress.receive("==> Gemeinsame Windows-Unterstützung ist vollständig eingerichtet.\n")
        XCTAssertEqual(progress.percent, 99)
        progress.finish(succeeded: true)
        XCTAssertEqual(progress.percent, 100)
    }
}
