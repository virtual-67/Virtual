import XCTest
@testable import Virtual

final class ImportAndLaunchTests: XCTestCase {
    private var root: URL!
    private var tokens: [NSObjectProtocol] = []

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Virtual tests \(UUID())")
        let assets = root.appendingPathComponent("App assets")
        let runtime = assets.appendingPathComponent("runtime")
        setenv("WINMAC_ROOT", root.path, 1)
        setenv("WINMAC_ASSETS_ROOT", assets.path, 1)
        setenv("WINMAC_RUNTIME", runtime.path, 1)
        try write("test-engine-1", to: assets.appendingPathComponent("engine-version"))
        try write(#"{"required_files":[],"components":["vcrun2026","d3dcompiler_47"],"prerequisites":[]}"#,
                  to: assets.appendingPathComponent("support/runtime-baseline.json"))
        try write("""
        #!/bin/bash
        mkdir -p "$WINEPREFIX/drive_c/windows/system32"
        printf 'setup\\n' >> "$WINMAC_ROOT/setup-runs"
        sleep 0.2
        if [ -f "$WINMAC_ROOT/fail-setup" ]; then echo 'test: setup failed'; exit 17; fi
        if [ -f "$WINMAC_ROOT/fail-components" ]; then echo 'component install failed'; exit 23; fi
        mkdir -p "$WINEPREFIX/.virtual/components"
        touch "$WINEPREFIX/.virtual/runtime-baseline" "$WINEPREFIX/.virtual/dotnet"
        touch "$WINEPREFIX/.virtual/components/vcrun2026" "$WINEPREFIX/.virtual/components/d3dcompiler_47"
        for folder in 'Program Files' 'Program Files (x86)'; do
            for major in 6 7 8 9 10; do
                for framework in Microsoft.NETCore.App Microsoft.WindowsDesktop.App; do
                    mkdir -p "$WINEPREFIX/drive_c/$folder/dotnet/shared/$framework/$major.0.1"
                done
            done
        done
        mkdir -p "$WINEPREFIX/drive_c/Program Files (x86)/Microsoft/EdgeWebView/Application/1.0"
        touch "$WINEPREFIX/drive_c/Program Files (x86)/Microsoft/EdgeWebView/Application/1.0/msedgewebview2.exe"
        if [ "${VIRTUAL_REPAIR_BASELINE:-0}" = 1 ]; then rm -f "$WINMAC_ROOT/fail-launch"; fi
        """, to: assets.appendingPathComponent("scripts/init-prefix.sh"), executable: true)
        try write("""
        #!/bin/bash
        printf '%s\\n' "$PWD" > "$WINEPREFIX/launched-cwd"
        printf '%s\\n' "$@" > "$WINEPREFIX/launched-args"
        if [ -f "$WINMAC_ROOT/fail-unknown" ]; then echo 'err:module:import_dll Library vendor_private.dll not found'; exit 4; fi
        if [ -f "$WINMAC_ROOT/fail-launch" ]; then echo 'err:module:import_dll Library VCRUNTIME140.dll not found'; exit 4; fi
        if [ -f "$WINMAC_ROOT/fail-handoff" ]; then
            printf '\\nStartprozess meldete Erfolg, der uebergebene Prozess 42 endete aber mit Fehler 1603.\\n\\nVIRTUAL_EXIT_CODE=1603\\n'
            exit 67
        fi
        """, to: runtime.appendingPathComponent("bin/virtual"), executable: true)
    }

    override func tearDownWithError() throws {
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens.removeAll()
        try FileManager.default.removeItem(at: root)
        unsetenv("WINMAC_ROOT"); unsetenv("WINMAC_ASSETS_ROOT"); unsetenv("WINMAC_RUNTIME")
    }

    private func write(_ text: String, to url: URL, executable: Bool = false) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
    }
    private func room() -> Room { RoomStore.shared.create(name: "Test \(UUID())") }
    private func program(in room: Room, filename: String = "Portable App.EXE") throws -> Program {
        let file = root.appendingPathComponent("Downloads with spaces/\(filename)")
        try write("test executable", to: file)
        return try XCTUnwrap(Library.shared.add(url: file, to: room))
    }
    private func observe(_ name: Notification.Name, count: Int = 1, check: @escaping (Notification) -> Void = { _ in }) -> XCTestExpectation {
        let done = expectation(description: name.rawValue)
        done.expectedFulfillmentCount = count
        tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
            check(note); done.fulfill()
        })
        return done
    }
    private var setupRuns: Int {
        ((try? String(contentsOf: root.appendingPathComponent("setup-runs"))) ?? "").split(separator: "\n").count
    }

    func testFirstLaunchPreparesRoomAndPreservesWorkingDirectory() throws {
        let room = room(), app = try program(in: room)
        let done = observe(Launcher.didFinishInRoom)
        try Launcher.shared.launch(app)
        XCTAssertTrue(Launcher.shared.isPreparing(app))
        wait(for: [done], timeout: 5)
        XCTAssertTrue(PrefixSetup.isPrepared(room))
        XCTAssertEqual(setupRuns, 1)
        let cwd = try String(contentsOf: room.prefixURL.appendingPathComponent("launched-cwd")).trimmingCharacters(in: .newlines)
        XCTAssertEqual(URL(fileURLWithPath: cwd).resolvingSymlinksInPath(), app.url.deletingLastPathComponent().resolvingSymlinksInPath())
        XCTAssertFalse(Launcher.shared.isRunning(app))
    }

    func testParallelLaunchesSharePreparation() throws {
        let room = room()
        let a = try program(in: room, filename: "One.exe"), b = try program(in: room, filename: "Two.exe")
        let done = observe(Launcher.didFinishInRoom, count: 2)
        try Launcher.shared.launch(a); try Launcher.shared.launch(b)
        wait(for: [done], timeout: 5)
        XCTAssertEqual(setupRuns, 1)
    }

    func testPreparationFailureDoesNotLaunchOrMarkRoomPrepared() throws {
        try write("fail", to: root.appendingPathComponent("fail-setup"))
        let room = room(), app = try program(in: room)
        let done = observe(Launcher.didFail) { note in
            XCTAssertTrue((note.userInfo?["message"] as? String)?.contains("test: setup failed") == true)
        }
        try Launcher.shared.launch(app)
        wait(for: [done], timeout: 5)
        XCTAssertFalse(PrefixSetup.isPrepared(room))
        XCTAssertFalse(FileManager.default.fileExists(atPath: room.prefixURL.appendingPathComponent("launched-cwd").path))
        XCTAssertFalse(Launcher.shared.isRunning(app))
    }

    func testCancellingPendingLaunchDoesNotStartApp() throws {
        let room = room(), app = try program(in: room)
        let done = observe(PrefixSetup.didFinish)
        try Launcher.shared.launch(app)
        Launcher.shared.stop(app)
        wait(for: [done], timeout: 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: room.prefixURL.appendingPathComponent("launched-cwd").path))
    }

    func testEngineUpdateMigratesExistingRoomAndSameVersionIsCached() throws {
        let room = room()
        for version in ["test-engine-1", "test-engine-1", "test-engine-2"] {
            try write(version, to: Settings.shared.assetsRoot.appendingPathComponent("engine-version"))
            let done = expectation(description: "prepare \(version)")
            PrefixSetup.prepare(room) { error in XCTAssertNil(error); done.fulfill() }
            wait(for: [done], timeout: 5)
        }
        XCTAssertEqual(setupRuns, 2)
    }

    func testNormalWindowModeOverridesInheritedKioskEnvironment() throws {
        let preferences = UserDefaults.standard
        let previous = preferences.object(forKey: "overlayEnabled")
        let inherited = ProcessInfo.processInfo.environment["VIRTUAL_KIOSK_OVERLAY"]
        defer {
            if let previous { preferences.set(previous, forKey: "overlayEnabled") }
            else { preferences.removeObject(forKey: "overlayEnabled") }
            if let inherited { setenv("VIRTUAL_KIOSK_OVERLAY", inherited, 1) }
            else { unsetenv("VIRTUAL_KIOSK_OVERLAY") }
        }
        setenv("VIRTUAL_KIOSK_OVERLAY", "1", 1)
        preferences.removeObject(forKey: "overlayEnabled")
        let room = room()
        XCTAssertFalse(Settings.shared.overlayEnabled)
        XCTAssertNil(RoomStore.shared.environment(for: room)["VIRTUAL_KIOSK_OVERLAY"])
        Settings.shared.overlayEnabled = true
        XCTAssertEqual(RoomStore.shared.environment(for: room)["VIRTUAL_KIOSK_OVERLAY"], "1")
        Settings.shared.overlayEnabled = false
        XCTAssertNil(RoomStore.shared.environment(for: room)["VIRTUAL_KIOSK_OVERLAY"])
    }

    func testInstallerUsesMsiExecAfterPreparation() throws {
        let room = room(), installer = try program(in: room, filename: "An installer.msi")
        let done = observe(Launcher.didFinishInRoom)
        try Launcher.shared.launch(installer)
        wait(for: [done], timeout: 5)
        let args = try String(contentsOf: room.prefixURL.appendingPathComponent("launched-args"))
        XCTAssertTrue(args.hasPrefix("msiexec\n/i\n"))
        XCTAssertTrue(args.contains("An installer.msi"))
    }

    func testNonzeroExitProducesActionableDiagnostic() throws {
        try write("fail", to: root.appendingPathComponent("fail-unknown"))
        let room = room(), app = try program(in: room)
        let done = observe(Launcher.didFail) { note in
            let message = note.userInfo?["message"] as? String ?? ""
            XCTAssertTrue(message.contains("vendor_private.dll"))
            XCTAssertTrue(message.contains("vollständigen Windows-Installer"))
        }
        try Launcher.shared.launch(app)
        wait(for: [done], timeout: 5)
    }

    func testImportAcceptsShortcutsAndDeduplicatesPerRoom() throws {
        let a = room(), b = room()
        let shortcut = root.appendingPathComponent("My App.LNK")
        try write("shortcut", to: shortcut)
        let first = try XCTUnwrap(Library.shared.add(url: shortcut, to: a))
        XCTAssertEqual(Library.shared.add(url: shortcut, to: a)?.id, first.id)
        XCTAssertNotEqual(Library.shared.add(url: shortcut, to: b)?.id, first.id)
        XCTAssertNil(Library.shared.add(url: root.appendingPathComponent("Missing.exe"), to: a))
        let directory = root.appendingPathComponent("Folder.exe")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        XCTAssertNil(Library.shared.add(url: directory, to: a))
    }

    func testRegistryOnlyInstallationsAreDiscoveredWithoutShortcuts() throws {
        let room = room()
        let exe = room.driveC.appendingPathComponent("Program Files/Editor/editor.exe")
        try write("app", to: exe)
        let path = String(decoding: try JSONEncoder().encode("C:\\Program Files\\Editor\\editor.exe"), as: UTF8.self)
        let reg = "[Software\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\App Paths\\\\editor.exe]\n@=\(path)\n"
        try write(reg, to: room.prefixURL.appendingPathComponent("system.reg"))
        let apps = AppScanner.scan(room)
        XCTAssertEqual(apps.count, 1)
        XCTAssertEqual(apps.first?.path, exe.path)
    }

    func testDiscoveryIgnoresBrowserActivityButFindsNewShortcutFoldersAndRegistry() {
        let room = room()
        for path in ["drive_c/users/Test/AppData/Local/ExampleBrowser/Logs/client.log",
                     "drive_c/users/Test/AppData/Local/Microsoft/Edge/User Data/Cache/data_0",
                     "drive_c/windows/temp/session.tmp", "userdef.reg"] {
            XCTAssertFalse(RoomWatcher.shouldRescan(path: room.prefixURL.appendingPathComponent(path).path, in: room), path)
        }
        for path in ["system.reg", "user.reg", "drive_c/users/NewUser",
                     "drive_c/ProgramData/Microsoft/Windows/Start Menu/Programs/New App.lnk",
                     "drive_c/users/Test/AppData/Roaming/Microsoft/Windows/Start Menu",
                     "drive_c/users/Public/Desktop/App.lnk"] {
            XCTAssertTrue(RoomWatcher.shouldRescan(path: room.prefixURL.appendingPathComponent(path).path, in: room), path)
        }
        XCTAssertFalse(RoomWatcher.shouldRescan(path: room.prefixURL.path + "-other/system.reg", in: room))
    }

    func testRegistryDiscoveryKeepsAppSectionsSeparateFromUnrelatedValues() throws {
        let room = room()
        let exe = room.driveC.appendingPathComponent("Program Files/Editor/editor.exe")
        try write("app", to: exe)
        let path = String(decoding: try JSONEncoder().encode("C:\\Program Files\\Editor\\editor.exe"), as: UTF8.self)
        let reg = "[Software\\\\Unrelated]\r\n@=\(path)\r\n" +
            "[Software\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\App Paths\\\\editor.exe]\r\n@=\(path)\r\n" +
            "[Software\\\\UnrelatedAgain]\r\n@=\"missing.exe\"\r\n"
        try write(reg, to: room.prefixURL.appendingPathComponent("system.reg"))
        XCTAssertEqual(AppScanner.scan(room).map(\.path), [exe.path])
    }

    func testOnlyOldProgramLogsArePruned() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("logs \(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = folder.appendingPathComponent("Steam-old.log"), fresh = folder.appendingPathComponent("Steam-new.log")
        let report = folder.appendingPathComponent("compat-run/report.log")
        for file in [old, fresh, report] { try write("log", to: file) }
        let past = Date().addingTimeInterval(-20 * 86_400)
        for file in [old, report.deletingLastPathComponent(), report] {
            try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: file.path)
        }
        Settings.pruneLogs(in: folder, olderThan: 14)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: report.path))
    }

    func testSquirrelInstallationIsFoundThroughItsUninstallEntry() throws {
        let room = room()
        let base = room.driveC.appendingPathComponent("users/Test/AppData/Local/Discord")
        let exe = base.appendingPathComponent("Discord.exe")
        try write("stub", to: exe)
        try write("icon", to: base.appendingPathComponent("app.ico"))
        try write("updater", to: base.appendingPathComponent("Update.exe"))
        func encoded(_ s: String) throws -> String { String(decoding: try JSONEncoder().encode(s), as: UTF8.self) }
        let reg = """
        [Software\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\Uninstall\\\\Discord]
        "DisplayIcon"=\(try encoded("C:\\users\\Test\\AppData\\Local\\Discord\\app.ico"))
        "DisplayName"="Discord"
        "InstallLocation"=\(try encoded("C:\\users\\Test\\AppData\\Local\\Discord"))
        "UninstallString"=\(try encoded("C:\\users\\Test\\AppData\\Local\\Discord\\Update.exe --uninstall"))

        """
        try write(reg, to: room.prefixURL.appendingPathComponent("user.reg"))
        let apps = AppScanner.scan(room)
        XCTAssertEqual(apps.map(\.name), ["Discord"])
        XCTAssertEqual(apps.first?.path, exe.path)
    }

    func testSquirrelStubIsMatchedWhenTheExeNameDiffersFromTheDisplayName() throws {
        let room = room()
        let base = room.driveC.appendingPathComponent("users/Test/AppData/Local/GitHubDesktop")
        let exe = base.appendingPathComponent("GitHubDesktop.exe")
        try write("stub", to: exe)
        try write("updater", to: base.appendingPathComponent("Update.exe"))
        try write("helper", to: base.appendingPathComponent("squirrel.exe"))
        func encoded(_ s: String) throws -> String { String(decoding: try JSONEncoder().encode(s), as: UTF8.self) }
        let reg = """
        [Software\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\Uninstall\\\\GitHubDesktop]
        "DisplayIcon"=\(try encoded("C:\\users\\Test\\AppData\\Local\\GitHubDesktop\\app.ico"))
        "DisplayName"="GitHub Desktop"
        "InstallLocation"=\(try encoded("C:\\users\\Test\\AppData\\Local\\GitHubDesktop"))

        """
        try write(reg, to: room.prefixURL.appendingPathComponent("user.reg"))
        XCTAssertEqual(AppScanner.scan(room).first?.path, exe.path)
    }

    func testDetectedSamePathCanBelongToDifferentRooms() throws {
        let a = room(), b = room()
        let found = [(name: "Shared shortcut", path: root.appendingPathComponent("shared.lnk").path)]
        XCTAssertEqual(Library.shared.syncDetected(found, in: a).count, 1)
        XCTAssertEqual(Library.shared.syncDetected(found, in: b).count, 1)
    }

    func testFailedPreparationCanBeRetried() throws {
        let room = room()
        try write("fail", to: root.appendingPathComponent("fail-setup"))
        let failed = expectation(description: "failed setup")
        PrefixSetup.prepare(room) { error in XCTAssertNotNil(error); failed.fulfill() }
        wait(for: [failed], timeout: 5)
        try FileManager.default.removeItem(at: root.appendingPathComponent("fail-setup"))
        let ready = expectation(description: "retried setup")
        PrefixSetup.prepare(room) { error in XCTAssertNil(error); ready.fulfill() }
        wait(for: [ready], timeout: 5)
        XCTAssertTrue(PrefixSetup.isPrepared(room))
        XCTAssertEqual(setupRuns, 2)
    }

    func testToolsAlsoPrepareAnEmptyRoom() throws {
        let room = room()
        let done = observe(Launcher.didFinishInRoom)
        try Launcher.shared.runTool(["explorer"], in: room, title: "Explorer")
        wait(for: [done], timeout: 5)
        XCTAssertTrue(PrefixSetup.isPrepared(room))
        XCTAssertEqual(setupRuns, 1)
    }

    func testWindowsExitCodesArePreservedAndMsiRebootIsSuccess() {
        XCTAssertEqual(LaunchDiagnostics.exitCode(status: 194, output: "test\nVIRTUAL_EXIT_CODE=3010\n\nBeendet"), 3010)
        XCTAssertEqual(LaunchDiagnostics.exitCode(status: 53, output: "VIRTUAL_EXIT_CODE=3221225781\n"), Int32(bitPattern: 0xc0000135))
        XCTAssertTrue(LaunchDiagnostics.installerSucceeded(status: 3010, isMSI: true))
        XCTAssertTrue(LaunchDiagnostics.installerSucceeded(status: 194, isMSI: true))
        XCTAssertFalse(LaunchDiagnostics.installerSucceeded(status: 194, isMSI: false))
        XCTAssertFalse(LaunchDiagnostics.installerSucceeded(status: 1603, isMSI: true))
    }

    /// program-runner meldet den Fehler eines übergebenen Prozesses (Bootstrapper endet mit 0,
    /// der eigentliche Installer scheitert); vom Mac-Status bleibt nur das untere Byte (67).
    func testHandedOverFailureIsReportedWithFullWindowsCode() throws {
        try write("fail", to: root.appendingPathComponent("fail-handoff"))
        let room = room(), app = try program(in: room, filename: "Setup.exe")
        let failed = observe(Launcher.didFail) { note in
            XCTAssertTrue((note.userInfo?["message"] as? String)?.contains("Status 1603") == true)
        }
        try Launcher.shared.launch(app)
        wait(for: [failed], timeout: 5)
        XCTAssertFalse(Launcher.shared.isRunning(app))
    }

    /// Fake-`virtualserver`: protokolliert Aufrufe; Marker im Prefix lassen `-w` hängen
    /// oder melden bei `-k`, dass kein Server lief (Status 1).
    private func fakeServer() throws {
        try write("""
        #!/bin/bash
        printf '%s\\n' "$1" >> "$WINEPREFIX/server-calls"
        if [ "$1" = -w ] && [ -f "$WINEPREFIX/server-hangs" ]; then exec sleep 30; fi
        if [ "$1" = -k ] && [ -f "$WINEPREFIX/server-idle" ]; then exit 1; fi
        exit 0
        """, to: Settings.shared.virtualServer, executable: true)
    }
    private func stopAll(_ rooms: [Room], timeout: TimeInterval = 15) -> [UUID] {
        let done = expectation(description: "stopAll")
        var unconfirmed: [UUID] = []
        Launcher.shared.stopAll(in: rooms, timeout: timeout) { unconfirmed = $0.map(\.id); done.fulfill() }
        wait(for: [done], timeout: timeout + 5)
        return unconfirmed
    }

    func testStopAllConfirmsEndAfterKillAndWait() throws {
        try fakeServer()
        let running = room(), idle = room()
        for room in [running, idle] { try FileManager.default.createDirectory(at: room.prefixURL, withIntermediateDirectories: true) }
        try write("", to: idle.prefixURL.appendingPathComponent("server-idle"))
        XCTAssertEqual(stopAll([running, idle]), [])
        for room in [running, idle] {
            XCTAssertEqual(try String(contentsOf: room.prefixURL.appendingPathComponent("server-calls")), "-k\n-w\n")
        }
    }

    func testStopAllReportsRoomWhoseServerDoesNotEnd() throws {
        try fakeServer()
        let stuck = room(), fine = room()
        for room in [stuck, fine] { try FileManager.default.createDirectory(at: room.prefixURL, withIntermediateDirectories: true) }
        try write("", to: stuck.prefixURL.appendingPathComponent("server-hangs"))
        let start = Date()
        XCTAssertEqual(stopAll([stuck, fine], timeout: 1), [stuck.id])
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertTrue(Launcher.stopFailureMessage([stuck]).contains("„\(stuck.name)“"))
    }

    func testStopAllCannotConfirmEndWithoutServerExecutable() throws {
        let room = room()
        try FileManager.default.createDirectory(at: room.prefixURL, withIntermediateDirectories: true)
        XCTAssertEqual(stopAll([room]), [room.id])
    }

    func testStopAllReportsKillCommandErrors() throws {
        try write("#!/bin/bash\nexit 2\n", to: Settings.shared.virtualServer, executable: true)
        let room = room()
        try FileManager.default.createDirectory(at: room.prefixURL, withIntermediateDirectories: true)
        XCTAssertEqual(stopAll([room]), [room.id])
    }

    func testStopAllWaitsForTheRoomsOwnPrograms() throws {
        try fakeServer()
        try write("""
        #!/bin/bash
        exec sleep 30
        """, to: Settings.shared.virtualBinary, executable: true)
        let room = room(), app = try program(in: room)
        let started = expectation(for: NSPredicate { _, _ in Launcher.shared.hasRunningProcesses(in: room) }, evaluatedWith: nil)
        try Launcher.shared.launch(app)
        wait(for: [started], timeout: 5)
        // Der Fake-Server beendet nichts: Das Programm läuft weiter, also kein bestätigtes Ende.
        XCTAssertEqual(stopAll([room], timeout: 1), [room.id])
        var failures = 0
        tokens.append(NotificationCenter.default.addObserver(forName: Launcher.didFail, object: nil, queue: .main) { _ in failures += 1 })
        let ended = observe(Launcher.didFinishInRoom)
        Launcher.shared.stop(app)
        wait(for: [ended], timeout: 5)
        XCTAssertEqual(failures, 0)
    }

    func testErrorCodeAfterLongRunIsNoStartFailure() throws {
        let previous = Launcher.normalRunTime
        Launcher.normalRunTime = 0.3
        defer { Launcher.normalRunTime = previous }
        try write("""
        #!/bin/bash
        sleep 0.6
        echo 'VIRTUAL_EXIT_CODE=4'
        exit 4
        """, to: Settings.shared.virtualBinary, executable: true)
        let room = room(), app = try program(in: room)
        var failures = 0
        tokens.append(NotificationCenter.default.addObserver(forName: Launcher.didFail, object: nil, queue: .main) { _ in failures += 1 })
        let ended = observe(Launcher.didFinishInRoom)
        try Launcher.shared.launch(app)
        wait(for: [ended], timeout: 10)
        XCTAssertEqual(failures, 0)
    }

    func testParallelAppsReceiveTheSameCompleteBaselineBeforeEitherStarts() throws {
        let room = room()
        let first = try program(in: room, filename: "Needs VC.exe")
        let second = try program(in: room, filename: "Needs compiler.exe")
        try ExecutableRequirementsTests.fixtureData(imports: ["vcruntime140.dll"]).write(to: first.url)
        try ExecutableRequirementsTests.fixtureData(imports: ["d3dcompiler_47.dll"]).write(to: second.url)
        try write("""
        #!/bin/bash
        printf 'dependencies\\n' >> "$WINMAC_ROOT/dependency-runs"
        mkdir -p "$WINEPREFIX/.virtual/components"
        for component in "$@"; do printf '%s' "$component" > "$WINEPREFIX/.virtual/components/$component"; done
        """, to: Settings.shared.assetsRoot.appendingPathComponent("scripts/setup-dependencies.sh"), executable: true)
        let done = observe(Launcher.didFinishInRoom, count: 2)
        try Launcher.shared.launch(first); try Launcher.shared.launch(second)
        wait(for: [done], timeout: 5)
        XCTAssertEqual(setupRuns, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("dependency-runs").path),
                       "The app import table must not choose a room's feature set")
        XCTAssertTrue(FileManager.default.fileExists(atPath: room.prefixURL.appendingPathComponent(".virtual/components/vcrun2026").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: room.prefixURL.appendingPathComponent(".virtual/components/d3dcompiler_47").path))
    }

    func testDependencyInstallFailureDoesNotStartProgram() throws {
        let room = room(), app = try program(in: room)
        try ExecutableRequirementsTests.fixtureData(imports: ["vcruntime140.dll"]).write(to: app.url)
        try write("fail", to: root.appendingPathComponent("fail-components"))
        try write("#!/bin/bash\necho 'component install failed'\nexit 23\n", to: Settings.shared.assetsRoot.appendingPathComponent("scripts/setup-dependencies.sh"), executable: true)
        let done = observe(Launcher.didFail) { note in
            XCTAssertTrue((note.userInfo?["message"] as? String)?.contains("component install failed") == true)
        }
        try Launcher.shared.launch(app)
        wait(for: [done], timeout: 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: room.prefixURL.appendingPathComponent("launched-cwd").path))
    }

    func testMissingRuntimeIsInstalledAndProgramRetriesOnce() throws {
        let room = room(), app = try program(in: room)
        try write("fail", to: root.appendingPathComponent("fail-launch"))
        try write("""
        #!/bin/bash
        mkdir -p "$WINEPREFIX/.virtual/components"
        for component in "$@"; do printf '%s' "$component" > "$WINEPREFIX/.virtual/components/$component"; done
        rm "$WINMAC_ROOT/fail-launch"
        """, to: Settings.shared.assetsRoot.appendingPathComponent("scripts/setup-dependencies.sh"), executable: true)
        var failures = 0
        tokens.append(NotificationCenter.default.addObserver(forName: Launcher.didFail, object: nil, queue: .main) { _ in failures += 1 })
        let done = observe(Launcher.didFinishInRoom, count: 2)
        try Launcher.shared.launch(app)
        wait(for: [done], timeout: 5)
        XCTAssertEqual(failures, 0)
        XCTAssertFalse(Launcher.shared.isRunning(app))
        XCTAssertTrue(FileManager.default.fileExists(atPath: room.prefixURL.appendingPathComponent(".virtual/components/vcrun2026").path))
    }

    func testHelpWireNameIsNotMistakenForHelpShortcut() throws {
        let room = room()
        let link = room.driveC.appendingPathComponent("ProgramData/Microsoft/Windows/Start Menu/Programs/HelpWire.lnk")
        try write("shortcut", to: link)
        XCTAssertTrue(AppScanner.scan(room).contains { $0.name == "HelpWire" })
    }
}
