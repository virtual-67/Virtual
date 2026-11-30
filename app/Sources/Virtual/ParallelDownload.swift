import Foundation

/// Large archives use four verified byte ranges; unsupported servers fall back.
/// The caller still verifies the SHA-256 of the complete archive.
enum ParallelDownload {
    static func attempt(_ url: URL, to destination: URL, size: Int64,
                        minimumSize: Int64 = 64 * 1024 * 1024,
                        progress: @escaping (Double) -> Void) throws -> Bool {
        guard size >= minimumSize, url.scheme == "https" || url.host == "127.0.0.1" else { return false }
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw CocoaError(.fileWriteFileExists) }
        let work = fm.temporaryDirectory.appendingPathComponent("Virtual-download-\(UUID())")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let count: Int64 = 4
        let chunk = (size + count - 1) / count
        let group = DispatchGroup()
        let lock = NSLock()
        var outcomes = Array(repeating: false, count: Int(count))
        for index in 0..<Int(count) {
            let start = Int64(index) * chunk
            let end = min(size - 1, start + chunk - 1)
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                defer { group.leave() }
                let part = work.appendingPathComponent("part-\(index)")
                let headers = work.appendingPathComponent("headers-\(index)")
                let reply = work.appendingPathComponent("reply-\(index)")
                fm.createFile(atPath: reply.path, contents: nil)
                do {
                    let output = try FileHandle(forWritingTo: reply)
                    defer { try? output.close() }
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
                    var arguments = ["--fail", "--location", "--silent", "--show-error", "--retry", "2",
                                     "--connect-timeout", "20", "--max-time", "1800",
                                     "--range", "\(start)-\(end)", "--max-filesize", "\(end - start + 1)",
                                     "--header", "Accept-Encoding: identity", "--dump-header", headers.path,
                                     "--output", part.path, "--write-out", "%{http_code}", url.absoluteString]
                    if url.scheme == "https" { arguments.insert(contentsOf: ["--proto", "=https", "--proto-redir", "=https"], at: 0) }
                    process.arguments = arguments
                    process.standardOutput = output
                    process.standardError = FileHandle.nullDevice
                    try process.run()
                    process.waitUntilExit()
                    try output.synchronize()
                    let status = (try? String(contentsOf: reply, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let header = (try? String(contentsOf: headers, encoding: .utf8))?.lowercased()
                    let range = "content-range: bytes \(start)-\(end)/\(size)"
                    let bytes = (try? part.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
                    let valid = process.terminationStatus == 0 && status == "206" && bytes == end - start + 1
                        && header?.components(separatedBy: .newlines).contains(where: {
                            $0.trimmingCharacters(in: .whitespacesAndNewlines) == range
                        }) == true
                    lock.lock(); outcomes[index] = valid; lock.unlock()
                } catch {
                    NSLog("Virtual: paralleler Download-Teil nicht verfügbar: %@", error.localizedDescription)
                }
            }
        }
        while group.wait(timeout: .now() + 0.2) == .timedOut {
            let bytes = (0..<Int(count)).reduce(Int64(0)) { sum, index in
                let p = work.appendingPathComponent("part-\(index)")
                let written = (try? p.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                return sum + min(chunk, written)
            }
            progress(min(0.99, Double(bytes) / Double(size)))
        }
        guard outcomes.allSatisfy({ $0 }) else { progress(0); return false }
        guard fm.createFile(atPath: destination.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let output = try FileHandle(forWritingTo: destination)
        do {
            for index in 0..<Int(count) {
                let input = try FileHandle(forReadingFrom: work.appendingPathComponent("part-\(index)"))
                do {
                    while let data = try input.read(upToCount: 1024 * 1024), !data.isEmpty { try output.write(contentsOf: data) }
                    try input.close()
                } catch { try? input.close(); throw error }
            }
            try output.close()
        } catch {
            try? output.close()
            try? fm.removeItem(at: destination)
            throw error
        }
        progress(1)
        return true
    }
}
