import XCTest
@testable import Virtual

/// Updates dürfen die Zertifikat-Signatur nicht durch ad-hoc ersetzen, sonst fragt macOS
/// alle Freigaben neu ab.
final class ResealTests: XCTestCase {
    private func makeApp(in dir: URL) throws -> URL {
        let app = dir.appendingPathComponent("Probe.app")
        let macos = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: macos.appendingPathComponent("Probe"))
        let plist: [String: Any] = ["CFBundleIdentifier": "com.oezdek.virtual.resealprobe", "CFBundleExecutable": "Probe",
                                    "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }

    func testResealKeepsCertificateAfterEngineIsAdded() throws {
        let identities = try Updater.output("/usr/bin/security", ["find-identity", "-v", "-p", "codesigning"])
        guard let line = identities.split(separator: "\n").first(where: { $0.contains("\"Apple Development:") || $0.contains("\"Developer ID Application:") }),
              let name = line.split(separator: "\"").dropFirst().first.map(String.init)
        else { throw XCTSkip("Kein Signier-Zertifikat auf diesem Mac") }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = try makeApp(in: dir)
        try Updater.run("/usr/bin/codesign", ["--force", "--deep", "--sign", name, app.path])
        XCTAssertEqual(Updater.signingAuthority(of: app), name)

        // Unverändert: nichts tun.
        Updater.reseal(app)
        XCTAssertEqual(Updater.signingAuthority(of: app), name)

        // Engine eingesetzt: Siegel gebrochen, neu mit demselben Zertifikat.
        let engine = app.appendingPathComponent("Contents/Resources/Engine")
        try FileManager.default.createDirectory(at: engine, withIntermediateDirectories: true)
        try "0.9".write(to: engine.appendingPathComponent("VERSION"), atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try Updater.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]))
        Updater.reseal(app)
        XCTAssertEqual(Updater.signingAuthority(of: app), name)
        XCTAssertNoThrow(try Updater.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]))
    }

    func testAdHocAppHasNoAuthority() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = try makeApp(in: dir)
        try Updater.run("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", app.path])
        XCTAssertNil(Updater.signingAuthority(of: app))
    }
}
