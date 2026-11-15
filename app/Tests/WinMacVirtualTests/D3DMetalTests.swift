import XCTest
@testable import WinMacVirtual

final class D3DMetalTests: XCTestCase {
    func testVersionFromApplesFileNames() {
        XCTAssertEqual(D3DMetal.version(fromName: "Game_Porting_Toolkit_3.0.dmg"), "3.0")
        XCTAssertEqual(D3DMetal.version(fromName: "Game_Porting_Toolkit_4.0_beta_3.dmg"), "4.0b3")
        XCTAssertEqual(D3DMetal.version(fromName: "Evaluation environment for Windows games 4.0 beta 3.dmg"), "4.0b3")
        XCTAssertEqual(D3DMetal.version(fromName: "Evaluation_environment_for_Windows_games_2.1.dmg"), "2.1")
        XCTAssertNil(D3DMetal.version(fromName: "Game_Porting_Toolkit.dmg"))
    }

    func testFinalReleaseIsNewerThanItsBeta() {
        XCTAssertTrue(D3DMetal.isNewer("4.0", than: "4.0b3"))
        XCTAssertTrue(D3DMetal.isNewer("4.0b3", than: "3.0"))
        XCTAssertTrue(D3DMetal.isNewer("4.0b3", than: "4.0b2"))
        XCTAssertTrue(D3DMetal.isNewer("3.0.1", than: "3.0"))
        XCTAssertFalse(D3DMetal.isNewer("3.0", than: "3.0"))
    }

    func testOnlyToolkitImagesAreRecognised() {
        XCTAssertTrue(D3DMetal.looksLikeToolkit(URL(fileURLWithPath: "/x/Game_Porting_Toolkit_3.0.dmg")))
        XCTAssertTrue(D3DMetal.looksLikeToolkit(URL(fileURLWithPath: "/x/Evaluation environment for Windows games 3.0.dmg")))
        XCTAssertFalse(D3DMetal.looksLikeToolkit(URL(fileURLWithPath: "/x/Game_Porting_Toolkit_3.0.dmg.download")))
        XCTAssertFalse(D3DMetal.looksLikeToolkit(URL(fileURLWithPath: "/x/Steam.dmg")))
    }

    func testBrokenToolkitFolderIsNotValid() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("wine/x86_64-windows"), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder.appendingPathComponent("wine/x86_64-windows/d3d11.dll").path, contents: Data())
        XCTAssertFalse(D3DMetal.isValid(folder))
    }
}
