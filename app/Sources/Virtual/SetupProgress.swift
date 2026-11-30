import Foundation

/// Completed setup steps; this deliberately does not estimate remaining time.
struct SetupProgress {
    private let components: Set<String>
    private var completed: Set<String> = []
    private var component: String?
    private var pending = ""
    private var updatingRoom = false
    private(set) var fraction: Double = 0
    var percent: Int { Int(fraction * 100) }

    init(components: [String]) { self.components = Set(components) }

    mutating func receive(_ text: String) {
        pending += text.replacingOccurrences(of: "\r", with: "\n")
        while let end = pending.firstIndex(of: "\n") {
            consume(String(pending[..<end]).trimmingCharacters(in: .whitespaces))
            pending.removeSubrange(...end)
        }
        if pending.count > 8192 { pending = String(pending.suffix(8192)) }
    }

    private mutating func finishComponent() {
        if let component { completed.insert(component) }
        component = nil
    }

    private mutating func consume(_ line: String) {
        if line.hasPrefix("==> Aktualisiere den bestehenden Raum") {
            updatingRoom = true
            completed.removeAll()
            component = nil
            fraction = max(fraction, 0.5)
        } else if line.hasPrefix("==> Übernehme die vollständige gemeinsame Basis in den neuen Raum")
                    || line.hasPrefix("==> Gemeinsame Windows-Unterstützung ist vollständig eingerichtet.") {
            fraction = max(fraction, 0.99)
        } else if line.hasPrefix("==> Richte Windows-Komponente ein: ") {
            let name = String(line.dropFirst("==> Richte Windows-Komponente ein: ".count))
            guard components.contains(name) else { return }
            finishComponent()
            completed.insert("configuration")
            component = name
        } else if line.hasPrefix("==> Installiere .NET Framework 4.") {
            finishComponent()
            completed.insert("configuration")
        } else if line.hasPrefix("==> Fertig: .NET Framework 4.8") {
            completed.insert("native-dotnet")
        } else if line.hasPrefix("==> Microsoft."), line.contains(" ist eingerichtet.")
                    || line.contains(" ist vorhanden.") {
            finishComponent()
        }
        let portion = Double(completed.count) / Double(components.count + 2)
        let value = updatingRoom ? 0.5 + 0.49 * portion : 0.5 * portion
        fraction = min(0.99, max(fraction, value))
    }

    mutating func finish(succeeded: Bool) {
        if succeeded { fraction = 1 }
    }
}
