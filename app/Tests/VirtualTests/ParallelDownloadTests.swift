import XCTest
@testable import Virtual

final class ParallelDownloadTests: XCTestCase {
    private var root: URL!
    private var server: Process!
    private var port = ""
    private var payload: Data!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Virtual range tests \(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        payload = Data((0..<262147).map { UInt8($0 % 251) })
        try payload.write(to: root.appendingPathComponent("payload"))
        let script = #"""
import http.server, pathlib, sys
payload = pathlib.Path(sys.argv[1]).read_bytes()
class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_GET(self):
        if self.path == '/ignore':
            self.send_response(200)
            self.send_header('Content-Length', str(len(payload)))
            self.end_headers()
            try: self.wfile.write(payload)
            except (BrokenPipeError, ConnectionResetError): pass
            return
        first, last = map(int, self.headers['Range'].removeprefix('bytes=').split('-'))
        body = payload[first:last + 1]
        self.send_response(206)
        self.send_header('Content-Length', str(len(body)))
        total = len(payload) + (1 if self.path == '/bad-range' else 0)
        self.send_header('Content-Range', f'bytes {first}-{last}/{total}')
        self.end_headers()
        self.wfile.write(body)
httpd = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
print(httpd.server_port, flush=True)
httpd.serve_forever()
"""#
        let file = root.appendingPathComponent("server.py")
        try Data(script.utf8).write(to: file)
        server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = [file.path, root.appendingPathComponent("payload").path]
        let pipe = Pipe()
        server.standardOutput = pipe
        server.standardError = FileHandle.nullDevice
        try server.run()
        var line = Data()
        while let byte = try pipe.fileHandleForReading.read(upToCount: 1), !byte.isEmpty, byte[0] != 10 { line.append(byte) }
        port = String(decoding: line, as: UTF8.self)
        XCTAssertNotNil(Int(port))
    }

    override func tearDownWithError() throws {
        if server?.isRunning == true { server.terminate(); server.waitUntilExit() }
        try FileManager.default.removeItem(at: root)
    }

    func testRangesReassembleExactBytes() throws {
        let result = root.appendingPathComponent("download.zip")
        var final = 0.0
        XCTAssertTrue(try ParallelDownload.attempt(URL(string: "http://127.0.0.1:\(port)/ranges")!,
                      to: result, size: Int64(payload.count), minimumSize: 1024) { final = $0 })
        XCTAssertEqual(try Data(contentsOf: result), payload)
        XCTAssertEqual(final, 1)
    }

    func testServerIgnoringRangesRequestsFallbackWithoutPartialArchive() throws {
        let result = root.appendingPathComponent("download.zip")
        XCTAssertFalse(try ParallelDownload.attempt(URL(string: "http://127.0.0.1:\(port)/ignore")!,
                       to: result, size: Int64(payload.count), minimumSize: 1024) { _ in })
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.path))
    }

    func testWrongContentRangeIsRejected() throws {
        let result = root.appendingPathComponent("download.zip")
        XCTAssertFalse(try ParallelDownload.attempt(URL(string: "http://127.0.0.1:\(port)/bad-range")!,
                       to: result, size: Int64(payload.count), minimumSize: 1024) { _ in })
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.path))
    }
}
