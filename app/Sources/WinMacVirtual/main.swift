import AppKit

// Ohne Fenster: Virtual --update  (siehe Updater.runFromCommandLine)
if CommandLine.arguments.contains("--update") {
    exit(Updater.shared.runFromCommandLine())
}
// Ohne Fenster: Virtual --install-engine  (Engine dieser Version laden, siehe EngineSetup)
if CommandLine.arguments.contains("--install-engine") {
    exit(EngineSetup.runFromCommandLine())
}

// Ohne Fenster: Virtual --setup-d3dmetal [Toolkit.dmg]  (D3DMetal übernehmen, Spiele-Engine anlegen)
if let index = CommandLine.arguments.firstIndex(of: "--setup-d3dmetal") {
    let path = CommandLine.arguments.dropFirst(index + 1).first
    exit(D3DMetalSetup.runFromCommandLine(dmg: path.map { URL(fileURLWithPath: $0) }))
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
