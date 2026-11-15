import Foundation
import CryptoKit

/// Rooms separate user data. The engine defines one system profile for all of them.
enum RuntimeBaseline {
    private struct Manifest: Decodable {
        let requiredFiles: [String]
        let components: [String]
        let prerequisites: [String]
        enum CodingKeys: String, CodingKey {
            case requiredFiles = "required_files"
            case components, prerequisites
        }
    }

    static let windowsVersion = "win10"
    static var manifestURL: URL { Settings.shared.assetsRoot.appendingPathComponent("support/runtime-baseline.json") }
    static var revision: String {
        guard let data = try? Data(contentsOf: manifestURL) else { return "missing-baseline" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static var graphicsBackend: String { D3DMetal.activeVersion == nil ? "dxvk" : "d3dmetal" }

    static func isInstalled(in room: Room) -> Bool {
        guard let bytes = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: bytes),
              FileManager.default.fileExists(atPath: room.prefixURL.appendingPathComponent(".virtual/runtime-baseline").path)
        else { return false }
        guard manifest.requiredFiles.allSatisfy({
            FileManager.default.fileExists(atPath: room.driveC.appendingPathComponent($0).path)
        }), (manifest.components + manifest.prerequisites).allSatisfy({
            FileManager.default.fileExists(atPath: room.prefixURL.appendingPathComponent(".virtual/components/\($0)").path)
        }) else { return false }
        for folder in ["Program Files", "Program Files (x86)"] {
            for major in 6...10 {
                for framework in ["Microsoft.NETCore.App", "Microsoft.WindowsDesktop.App"] {
                    let location = room.driveC.appendingPathComponent("\(folder)/dotnet/shared/\(framework)")
                    guard let versions = try? FileManager.default.contentsOfDirectory(atPath: location.path),
                          versions.contains(where: { $0.hasPrefix("\(major).0.") }) else { return false }
                }
            }
        }
        return ["Program Files", "Program Files (x86)"].contains { folder in
            let location = room.driveC.appendingPathComponent("\(folder)/Microsoft/EdgeWebView/Application")
            guard let versions = try? FileManager.default.contentsOfDirectory(atPath: location.path) else { return false }
            return versions.contains {
                FileManager.default.fileExists(atPath: location.appendingPathComponent("\($0)/msedgewebview2.exe").path)
            }
        }
    }
}
