import AppKit

/// One preparation per room, shared by every launch entry point. A second app
/// waits for the same job instead of racing wineboot or changing DLLs underneath it.
final class PrefixSetup {
    enum Task: Equatable {
        case setup, repair, dotnet48, components([String]), graphics(String)
        var script: String {
            switch self {
            case .setup, .repair: return "scripts/init-prefix.sh"
            case .dotnet48: return "scripts/setup-dotnet48.sh"
            case .components: return "scripts/setup-dependencies.sh"
            case .graphics: return "setup-graphics.sh"
            }
        }
    }
    enum UpdateState: Equatable {
        case ready
        case running(percent: Int, step: String?)
        case preparingGamesEngine
        case waitingForApps
        case pending
    }

    static let didLog = Notification.Name("Virtual.prefix.didLog")
    static let didFinish = Notification.Name("Virtual.prefix.didFinish")
    static let didChange = Notification.Name("Virtual.prefix.didChange")
    private static var active: [UUID: PrefixSetup] = [:]
    private static var waiting: [UUID: [(Error?) -> Void]] = [:]
    private static var waitTimers: [UUID: Timer] = [:]
    private static var gamesEngineCallbacks: [(Error?) -> Void] = []
    static var hasRunning: Bool { !active.isEmpty }
    static func current(in room: Room) -> PrefixSetup? { active[room.id] }

    static func updateState(for room: Room) -> UpdateState {
        if let job = active[room.id] {
            return .running(percent: job.progress.percent, step: job.progress.currentStep)
        }
        if isPrepared(room) { return .ready }
        if !gamesEngineCallbacks.isEmpty { return .preparingGamesEngine }
        if waiting[room.id] != nil || roomHasUserProcesses(room) { return .waitingForApps }
        return .pending
    }

    private static func roomHasUserProcesses(_ room: Room) -> Bool {
        if Launcher.shared.hasRunningProcesses(in: room) { return true }
        let prefix = Housekeeper.canonical(room.prefixPath)
        let processes = Housekeeper.wineProcesses().filter { $0.prefix == prefix }
        if processes.contains(where: \.isRunner) { return true }
        return !Housekeeper.visiblePIDs(among: Set(processes.filter { !$0.isServer }.map(\.pid))).isEmpty
    }

    private(set) var isRunning = false
    private var process: Process?
    private var completions: [(Error?) -> Void] = []
    private var output = ""
    private(set) var room: Room?
    private(set) var task: Task = .setup
    private(set) var progress = SetupProgress(components: [])

    static func isPrepared(_ room: Room) -> Bool {
        room.isReady && RuntimeBaseline.isInstalled(in: room)
            && (try? String(contentsOf: marker(in: room), encoding: .utf8)) == Settings.shared.preparationVersion
    }
    private static func marker(in room: Room) -> URL { room.prefixURL.appendingPathComponent(".virtual/prepared-version") }

    static func prepare(_ program: Program, completion: @escaping (Error?) -> Void) {
        prepare(program.room, completion: completion)
    }

    static func repairDependencies(_ program: Program, components: [String], completion: @escaping (Error?) -> Void) {
        let room = program.room
        if let job = active[room.id] {
            job.completions.append(completion)
            return
        }
        guard !roomHasUserProcesses(room) else {
            waitUntilIdle(room) { error in
                if let error { completion(error) }
                else { PrefixSetup().run(room, task: .repair, completion: completion) }
            }
            return
        }
        PrefixSetup().run(room, task: .repair, completion: completion)
    }

    static func prepareAllRooms() {
        guard Settings.shared.runtimeIsInstalled, !Updater.shared.isInstalling else { return }
        for room in RoomStore.shared.rooms {
            prepare(room) { error in
                if let error { NSLog("Virtual: gemeinsame Basis für %@: %@", room.name, error.localizedDescription) }
            }
        }
    }

    private static func waitUntilIdle(_ room: Room, completion: @escaping (Error?) -> Void) {
        let wasWaiting = waiting[room.id] != nil
        waiting[room.id, default: []].append(completion)
        if !wasWaiting { NotificationCenter.default.post(name: Self.didChange, object: nil) }
        guard waitTimers[room.id] == nil else { return }
        waitTimers[room.id] = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { timer in
            guard !roomHasUserProcesses(room), !Updater.shared.isInstalling else { return }
            timer.invalidate()
            waitTimers[room.id] = nil
            let callbacks = waiting.removeValue(forKey: room.id) ?? []
            NotificationCenter.default.post(name: Self.didChange, object: nil)
            prepare(room) { error in callbacks.forEach { $0(error) } }
        }
    }

    private static func prepareGamesEngineWhenIdle() {
        NotificationCenter.default.post(name: Self.didChange, object: nil)
        guard !GamesEngine.isInUse, !Updater.shared.isInstalling else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { prepareGamesEngineWhenIdle() }
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let error = Result { try GamesEngine.build() }.failure
            DispatchQueue.main.async {
                let callbacks = gamesEngineCallbacks
                gamesEngineCallbacks.removeAll()
                NotificationCenter.default.post(name: Self.didChange, object: nil)
                callbacks.forEach { $0(error) }
            }
        }
    }

    /// Main-thread API. Once per engine version, also migrates existing rooms.
    static func prepare(_ room: Room, completion: @escaping (Error?) -> Void) {
        if let job = active[room.id] {
            job.completions.append { error in
                if let error { completion(error) } else { prepare(room, completion: completion) }
            }
            return
        }
        if isPrepared(room) { completion(nil); return }
        if roomHasUserProcesses(room) {
            waitUntilIdle(room, completion: completion)
            return
        }
        // Nach einem Engine-Update braucht ein D3DMetal-Raum zuerst die passende Spiele-Engine,
        // sonst fiele setup-graphics.sh beim Einrichten auf DXVK zurück.
        if RuntimeBaseline.graphicsBackend == "d3dmetal", !GamesEngine.isCurrent, GamesEngine.expectedBase() != nil {
            gamesEngineCallbacks.append { error in
                if let error { completion(error) } else { prepare(room, completion: completion) }
            }
            guard gamesEngineCallbacks.count == 1 else { return }
            prepareGamesEngineWhenIdle()
            return
        }
        PrefixSetup().run(room, completion: completion)
    }

    func run(_ room: Room, task: Task = .setup, completion: ((Error?) -> Void)? = nil) {
        if let other = Self.active[room.id] {
            if let completion { other.completions.append(completion) }
            return
        }
        if let completion { completions.append(completion) }
        isRunning = true
        self.room = room
        self.task = task
        if let data = try? Data(contentsOf: RuntimeBaseline.manifestURL),
           let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            progress = SetupProgress(components: (manifest["components"] as? [String] ?? [])
                                     + (manifest["prerequisites"] as? [String] ?? []))
        }
        Self.active[room.id] = self
        NotificationCenter.default.post(name: Self.didChange, object: nil)

        let settings = Settings.shared
        guard !Updater.shared.isInstalling else {
            finish(status: -1, error: Launcher.LaunchError.updateInProgress)
            return
        }
        let script = settings.assetsRoot.appendingPathComponent(task.script)
        guard settings.runtimeIsInstalled, FileManager.default.fileExists(atPath: script.path),
              FileManager.default.fileExists(atPath: RuntimeBaseline.manifestURL.path) else {
            finish(status: -1, error: SetupError("Die Windows-Engine fehlt oder ist unvollständig. Virtual lädt sie über „Engine laden“ auf der Raum-Seite."))
            return
        }
        let process = Process()
        self.process = process
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        switch task {
        case .components(let components): process.arguments = [script.path] + components
        case .graphics(let backend): process.arguments = [script.path, "--" + backend]
        default: process.arguments = [script.path, RuntimeBaseline.windowsVersion]
        }
        var env = RoomStore.shared.environment(for: room)
        env["WINMAC_ROOT"] = settings.root.path
        env["WINMAC_ASSETS_ROOT"] = settings.assetsRoot.path
        env["WINMAC_RUNTIME"] = settings.runtimePath.path
        env["VIRTUAL_COMMON_GRAPHICS_BACKEND"] = RuntimeBaseline.graphicsBackend
        if task == .repair { env["VIRTUAL_REPAIR_BASELINE"] = "1" }
        if env["VIRTUAL_D3DMETAL_VERSION"] == nil, let version = D3DMetal.activeVersion { env["VIRTUAL_D3DMETAL_VERSION"] = version }
        process.environment = env

        // Services inherit stdout. Reading a growing file avoids waiting for pipe EOF.
        do {
            try FileManager.default.createDirectory(at: settings.logsPath, withIntermediateDirectories: true)
            let log = settings.logsPath.appendingPathComponent("setup-\(room.id)-\(UUID()).log")
            FileManager.default.createFile(atPath: log.path, contents: nil)
            let writer = try FileHandle(forWritingTo: log)
            let reader = try FileHandle(forReadingFrom: log)
            process.standardOutput = writer
            process.standardError = writer
            let timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                if let data = try? reader.readToEnd(), !data.isEmpty { self?.append(String(decoding: data, as: UTF8.self)) }
            }
            process.terminationHandler = { [self] proc in
                DispatchQueue.main.async {
                    timer.invalidate()
                    if let data = try? reader.readToEnd(), !data.isEmpty { self.append(String(decoding: data, as: UTF8.self)) }
                    try? reader.close()
                    try? writer.close()
                    var error: Error?
                    if proc.terminationStatus != 0 {
                        error = SetupError("Die Einrichtung von „\(room.name)“ ist fehlgeschlagen (Status \(proc.terminationStatus)).\n\n\(self.output.suffix(2000))\n\nProtokoll: \(log.path)")
                    } else if task == .setup || task == .repair {
                        do {
                            guard room.isReady, RuntimeBaseline.isInstalled(in: room) else {
                                throw SetupError("Die gemeinsame Windows-Unterstützung ist noch nicht vollständig eingerichtet.")
                            }
                            room.windowsVersion = RuntimeBaseline.windowsVersion
                            RoomStore.shared.save()
                            let marker = Self.marker(in: room)
                            try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
                            try settings.preparationVersion.write(to: marker, atomically: true, encoding: .utf8)
                        } catch let failure { error = failure }
                    }
                    self.finish(status: error == nil ? 0 : -1, error: error)
                }
            }
            do { try process.run() } catch {
                timer.invalidate()
                try? reader.close()
                try? writer.close()
                finish(status: -1, error: error)
            }
        } catch { finish(status: -1, error: error) }
    }

    func cancel() { process?.terminate() }

    private func append(_ text: String) {
        progress.receive(text)
        output = String((output + text).suffix(8000))
        NotificationCenter.default.post(name: Self.didLog, object: self, userInfo: ["line": text, "room": room!.id])
    }
    private func finish(status: Int32, error: Error?) {
        progress.finish(succeeded: status == 0 && error == nil)
        isRunning = false
        process = nil
        let roomID = room!.id
        Self.active[roomID] = nil
        if status == 0, task == .setup, roomID == RoomStore.shared.defaultRoom.id { Settings.shared.didInitPrefix = true }
        NotificationCenter.default.post(name: Self.didFinish, object: self, userInfo: ["status": status, "room": roomID])
        NotificationCenter.default.post(name: Self.didChange, object: nil)
        let callbacks = completions
        completions.removeAll()
        callbacks.forEach { $0(error) }
    }

    struct SetupError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}

private extension Result {
    var failure: Failure? { if case .failure(let error) = self { return error }; return nil }
}
