import XCTest
@testable import Virtual

final class ExecutableRequirementsTests: XCTestCase {
    private var directory: URL!
    private var room: Room!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("PE requirements \(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        room = Room(name: "Test", prefixPath: directory.appendingPathComponent("prefix").path)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    static func fixtureData(imports: [String], clr: Bool = false, x64: Bool = true) -> Data {
        let namesOffset = max(768, ((512 + (imports.count + 1) * 20 + 127) / 128) * 128)
        var bytes = [UInt8](repeating: 0, count: max(2048, namesOffset + imports.count * 128))
        func word(_ offset: Int, _ value: UInt16) { bytes[offset] = UInt8(truncatingIfNeeded: value); bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8) }
        func dword(_ offset: Int, _ value: UInt32) { word(offset, UInt16(truncatingIfNeeded: value)); word(offset + 2, UInt16(truncatingIfNeeded: value >> 16)) }
        word(0, 0x5a4d); dword(0x3c, 0x80); dword(0x80, 0x4550)
        word(0x84, x64 ? 0x8664 : 0x14c); word(0x86, 1)
        word(0x94, x64 ? 240 : 224); word(0x98, x64 ? 0x20b : 0x10b)
        let directories = 0x98 + (x64 ? 112 : 96)
        dword(directories + 8, 0x1000)
        if clr { dword(directories + 14 * 8, 0x1400) }
        let section = 0x98 + (x64 ? 240 : 224)
        dword(section + 8, UInt32(bytes.count - 512)); dword(section + 12, 0x1000)
        dword(section + 16, UInt32(bytes.count - 512)); dword(section + 20, 512)
        for (index, name) in imports.enumerated() {
            let offset = namesOffset + index * 128
            dword(512 + index * 20 + 12, UInt32(0x1000 + offset - 512))
            for (i, byte) in name.utf8.enumerated() { bytes[offset + i] = byte }
        }
        if clr {
            for (i, byte) in "PresentationFramework".utf8.enumerated() { bytes[1800 + i] = byte }
        }
        return Data(bytes)
    }

    private func fixture(imports: [String], clr: Bool = false, x64: Bool = true) throws -> URL {
        let url = directory.appendingPathComponent("Example.exe")
        try Self.fixtureData(imports: imports, clr: clr, x64: x64).write(to: url)
        return url
    }

    func testRecognizesOlderRuntimesAndDirectXHelpers() throws {
        let url = try fixture(imports: ["MSVCR90.dll", "msvbvm60.dll", "d3dx11_43.dll", "PhysXLoader.dll", "msxml6.dll"])
        XCTAssertEqual(ExecutableRequirements.inspect(url, in: room).components,
                       ["d3dx11_43", "msxml6", "physx", "vb6run", "vcrun2008"])
    }

    func testRecognizesVcAndDirectXImports() throws {
        let url = try fixture(imports: ["MSVCP140.dll", "VCRUNTIME140_1.dll", "D3DCOMPILER_47.dll"])
        XCTAssertEqual(ExecutableRequirements.inspect(url, in: room).components, ["d3dcompiler_47", "vcrun2026"])
    }
    func testLegacyVcAndD3dxRecipes() throws {
        let url = try fixture(imports: ["MSVCR120.dll", "D3DX9_43.dll"])
        XCTAssertEqual(ExecutableRequirements.inspect(url, in: room).components, ["d3dx9", "vcrun2013"])
    }

    /// Jede d3dx10/11-Fassung bekommt das winetricks-Rezept, das genau diese DLL liefert.
    func testD3dxVersionsUseTheMatchingWinetricksRecipe() throws {
        let expected = [
            "D3DX10_43.dll": "d3dx10_43", "d3dx10_42.dll": "d3dx10", "d3dx10_33.dll": "d3dx10",
            "D3DX11_42.dll": "d3dx11_42", "d3dx11_43.dll": "d3dx11_43",
            "d3dx10_99.dll": "d3dx10_43", "d3dx11_99.dll": "d3dx11_43",
        ]
        for (dll, recipe) in expected {
            XCTAssertEqual(ExecutableRequirements.components(forLibraries: [dll]), [recipe], dll)
        }
        let url = try fixture(imports: ["d3dx10_41.dll", "d3dx11_42.dll"])
        XCTAssertEqual(ExecutableRequirements.inspect(url, in: room).components, ["d3dx10", "d3dx11_42"])
        let log = "err:module:import_dll Library d3dx11_42.dll (which is needed) not found"
        XCTAssertEqual(LaunchDiagnostics.missingComponents(output: log), ["d3dx11_42"])
    }

    /// setup-dependencies.sh nimmt nur bekannte Komponenten an; jedes d3dx-Rezept muss dort stehen.
    func testDependencyScriptAcceptsEveryD3dxRecipe() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: repository.appendingPathComponent("scripts/setup-dependencies.sh"), encoding: .utf8)
        let accepted = Set(script.components(separatedBy: .newlines).filter { $0.hasSuffix(") ;;") }.flatMap {
            $0.trimmingCharacters(in: .whitespaces).dropLast(4).split(separator: "|").map(String.init)
        })
        let libraries = (33...43).map { "d3dx10_\($0).dll" } + ["d3dx11_42.dll", "d3dx11_43.dll"]
        let recipes = Set(ExecutableRequirements.components(forLibraries: libraries))
        XCTAssertEqual(recipes, ["d3dx10", "d3dx10_43", "d3dx11_42", "d3dx11_43"])
        XCTAssertTrue(recipes.isSubset(of: accepted), "\(recipes.subtracting(accepted))")
    }
    func testModernDesktopConfigChoosesArchitectureAndDoesNotReplaceMono() throws {
        let url = try fixture(imports: [], clr: true, x64: false)
        let config = #"{"runtimeOptions":{"frameworks":[{"name":"Microsoft.NETCore.App","version":"8.0.0"},{"name":"Microsoft.WindowsDesktop.App","version":"8.0.0"}]}}"#
        try Data(config.utf8).write(to: url.deletingPathExtension().appendingPathExtension("runtimeconfig.json"))
        let result = ExecutableRequirements.inspect(url, in: room)
        XCTAssertEqual(result.components, ["dotnetdesktop8-x86@8.0.0"])
        XCTAssertFalse(result.needsDotNet48)
    }
    func testClassicWpfRequiresNativeDotNet48() throws {
        let url = try fixture(imports: ["mscoree.dll"], clr: true)
        XCTAssertTrue(ExecutableRequirements.inspect(url, in: room).needsDotNet48)
    }
    func testMalformedPeDoesNotCrashOrGuessDependencies() throws {
        let url = directory.appendingPathComponent("Broken.exe")
        for bytes in [Data(), Data([0x4d, 0x5a]), Data(repeating: 0xff, count: 100)] {
            try bytes.write(to: url)
            XCTAssertEqual(ExecutableRequirements.inspect(url, in: room).components, [])
        }
    }

    func testDependenciesInAdjacentDllAreDiscovered() throws {
        let url = try fixture(imports: ["engine.dll"])
        try Self.fixtureData(imports: ["vcruntime140_1.dll"]).write(to: directory.appendingPathComponent("engine.dll"))
        XCTAssertEqual(ExecutableRequirements.inspect(url, in: room).components, ["vcrun2026"])
    }

    func testSystemImportsDoNotHideDependenciesInALaterLocalLibrary() throws {
        let url = try fixture(imports: (0..<40).map { "system\($0).dll" } + ["engine.dll"])
        try Self.fixtureData(imports: ["vcruntime140_1.dll"]).write(to: directory.appendingPathComponent("engine.dll"))
        XCTAssertEqual(ExecutableRequirements.inspect(url, in: room).components, ["vcrun2026"])
    }

    func testImportPathsCannotReadOutsideAppDirectory() throws {
        let url = try fixture(imports: ["../engine.dll"])
        XCTAssertEqual(ExecutableRequirements.inspect(url, in: room).components, [])
    }

    func testDiagnosticRepairOnlyRecognizesKnownDependencies() {
        let output = "err:module:import_dll Library VCRUNTIME140_1.dll (which is needed) not found\nerr:module:import_dll Library vendor_private.dll (which is needed) not found"
        XCTAssertEqual(LaunchDiagnostics.missingComponents(output: output), ["vcrun2026"])
        XCTAssertEqual(LaunchDiagnostics.missingComponents(output: "Please install VCRUNTIME140.dll"), [])
    }

    func testMissingForwardTargetIsNamed() {
        let output = "0124:err:module:find_forwarded_export function not found for forward 'icu.ucnv_open' used by L\"C:\\\\Program Files\\\\Audacity\\\\icuuc.dll\". If you are using builtin L\"icuuc.dll\", try using the native one instead."
        XCTAssertTrue(LaunchDiagnostics.message(status: 1, output: output).contains("icu.dll"))
    }

    func testKernelAntiCheatIsFoundInTheGameFolder() throws {
        let game = directory.appendingPathComponent("Game")
        let exe = game.appendingPathComponent("Binaries/Win64/Game-Win64-Shipping.exe")
        try FileManager.default.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: exe)
        XCTAssertNil(LaunchDiagnostics.kernelAntiCheat(near: exe))
        let setup = game.appendingPathComponent("EasyAntiCheat/EasyAntiCheat_EOS_Setup.exe")
        try FileManager.default.createDirectory(at: setup.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: setup)
        XCTAssertEqual(LaunchDiagnostics.kernelAntiCheat(near: exe), "Easy Anti-Cheat")
        XCTAssertTrue(LaunchDiagnostics.message(status: 1, output: "", antiCheat: "Easy Anti-Cheat").contains("Kerneltreiber"))
    }
}
