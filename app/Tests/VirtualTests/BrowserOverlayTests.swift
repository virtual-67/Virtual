import XCTest
import AppKit
import CoreGraphics
import WebKit
@testable import Virtual

final class BrowserOverlayTests: XCTestCase {
    func testPresentationLevelStaysAboveCapturedWineWindowsWithinQuartzLimit() {
        XCTAssertGreaterThan(OverlayPanel.presentationLevel.rawValue, Int(CGShieldingWindowLevel()) + 2)
        XCTAssertLessThanOrEqual(OverlayPanel.presentationLevel.rawValue, Int(CGWindowLevelForKey(.maximumWindow)))
    }

    func testClosingMainWindowKeepsEnabledBrowserHotkeyHostAlive() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "browserOverlayEnabled")
        defer {
            if let previous { defaults.set(previous, forKey: "browserOverlayEnabled") }
            else { defaults.removeObject(forKey: "browserOverlayEnabled") }
        }
        let delegate = AppDelegate()
        Settings.shared.browserOverlayEnabled = true
        XCTAssertFalse(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
        Settings.shared.browserOverlayEnabled = false
        XCTAssertTrue(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
    }
}

final class BrowserOverlayDialogTests: XCTestCase {
    /// Ohne UI-Delegate tun Datei-Upload, window.open und alert() in WebKit nichts.
    func testPanelHandlesPageDialogsAndPopups() {
        let panel = OverlayPanel()
        defer { panel.orderOut(nil) }
        let web = panel.contentView?.subviews.compactMap { $0 as? WKWebView }.first
        XCTAssertNotNil(web)
        XCTAssertTrue(web?.uiDelegate === panel)
        let delegate = panel as WKUIDelegate
        XCTAssertTrue(delegate.responds(to: #selector(WKUIDelegate.webView(_:runOpenPanelWith:initiatedByFrame:completionHandler:))))
        XCTAssertTrue(delegate.responds(to: #selector(WKUIDelegate.webView(_:createWebViewWith:for:windowFeatures:))))
        XCTAssertTrue(delegate.responds(to: #selector(WKUIDelegate.webView(_:runJavaScriptAlertPanelWithMessage:initiatedByFrame:completionHandler:))))
    }
}

final class BrowserOverlayDragTests: XCTestCase {
    /// Über der Zieh-Ebene liefert macOS keine Drops; das Overlay muss beim Ziehen darauf sinken
    /// und danach wieder über Spielen liegen.
    func testDropLevelIsBelowPresentationLevelAndRestores() {
        XCTAssertEqual(OverlayPanel.dropLevel.rawValue, Int(CGWindowLevelForKey(.draggingWindow)))
        XCTAssertGreaterThan(OverlayPanel.presentationLevel.rawValue, OverlayPanel.dropLevel.rawValue)
        let panel = OverlayPanel()
        defer { panel.orderOut(nil) }
        panel.watchDrags(true)
        panel.level = OverlayPanel.dropLevel
        panel.watchDrags(false)
        XCTAssertEqual(panel.level, OverlayPanel.presentationLevel)
    }

    func testForeignWindowDetectionOnlyFlagsVisibleOverlappingHighLevelWindows() {
        let panelRect = CGRect(x: 100, y: 100, width: 600, height: 400)
        func win(pid: Int, layer: Int, owner: String = "KioskApp", alpha: Double = 1,
                 bounds: CGRect = CGRect(x: 0, y: 0, width: 1440, height: 900)) -> [String: Any] {
            [
                kCGWindowOwnerPID as String: pid,
                kCGWindowLayer as String: layer,
                kCGWindowOwnerName as String: owner,
                kCGWindowAlpha as String: alpha,
                kCGWindowBounds as String: bounds.dictionaryRepresentation as NSDictionary,
            ]
        }

        // Own process, Window Server, invisible, non-overlapping, or <= dropLevel do not block lowering.
        let nonBlocking = [
            win(pid: 42, layer: Int(CGShieldingWindowLevel())),
            win(pid: 99, layer: Int(CGShieldingWindowLevel()), owner: "Window Server"),
            win(pid: 99, layer: 1000, alpha: 0),
            win(pid: 99, layer: 1000, bounds: .zero),
            win(pid: 99, layer: 1000, bounds: CGRect(x: 900, y: 100, width: 400, height: 400)),
            win(pid: 99, layer: OverlayPanel.dropLevel.rawValue),
        ]
        XCTAssertFalse(OverlayPanel.hasForeignWindowAboveDropLevel(in: nonBlocking, ownPID: 42, overlapping: panelRect))

        // A visible kiosk/shielding window overlapping the panel blocks lowering so the bridge takes over.
        let kiosk = [win(pid: 99, layer: Int(CGWindowLevelForKey(.screenSaverWindow)))]
        XCTAssertTrue(OverlayPanel.hasForeignWindowAboveDropLevel(in: kiosk, ownPID: 42, overlapping: panelRect))
    }

    func testDragPayloadExtractsFilePreviewFullBytesAndText() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("notiz.txt")
        let content = Data("Hallo Kiosk".utf8)
        try content.write(to: fileURL)

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(fileURL.absoluteString, forType: .fileURL)
        item.setString("Fallback Text", forType: .string)
        pb.writeObjects([item])

        let preview = BrowserDragPayload.preview(from: pb)
        XCTAssertEqual(preview.files.count, 1)
        XCTAssertEqual(preview.files[0].name, "notiz.txt")
        XCTAssertEqual(preview.files[0].mimeType, "text/plain")
        XCTAssertEqual(preview.files[0].base64, "")
        XCTAssertEqual(preview.strings["text/plain"], "Fallback Text")

        let full = BrowserDragPayload.full(from: pb)
        XCTAssertEqual(full.files.count, 1)
        XCTAssertEqual(Data(base64Encoded: full.files[0].base64), content)
    }

    func testInPageDragAndDropWorksViaHighLevelBridgeInKioskMode() throws {
        let panel = OverlayPanel()
        defer { panel.orderOut(nil) }
        let web = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? WKWebView }.first)

        let html = """
        <!doctype html><html><body style="margin:0">
          <div id="src" draggable="true" style="position:fixed;left:10px;top:10px;width:80px;height:40px">Card</div>
          <div id="dst" style="position:fixed;left:140px;top:10px;width:120px;height:80px">Drop</div>
          <script>
            window.log = [];
            const src = document.getElementById('src');
            const dst = document.getElementById('dst');
            src.addEventListener('dragstart', (e) => {
              e.stopPropagation();
              e.dataTransfer.setData('text/plain', 'card-99');
              e.dataTransfer.setData('application/x-kiosk', 'ok');
              e.dataTransfer.effectAllowed = 'move';
              window.log.push('start');
            });
            src.addEventListener('dragend', (e) => {
              window.log.push('end:' + e.dataTransfer.dropEffect);
            });
            dst.addEventListener('dragenter', (e) => { e.preventDefault(); window.log.push('enter'); });
            dst.addEventListener('dragover', (e) => { e.preventDefault(); e.dataTransfer.dropEffect = 'move'; });
            dst.addEventListener('drop', (e) => {
              e.preventDefault();
              window.log.push('drop:' + e.dataTransfer.getData('text/plain') + ':' + e.dataTransfer.getData('application/x-kiosk'));
            });
          </script>
        </body></html>
        """
        loadHTML(html, in: web)

        // Im Kiosk-Modus (Bridge an): dragstart wird abgefangen und via Mouse-Events bis drop/dragend geliefert.
        panel.setHighLevelDragBridge(true)
        let enabledResult = try evalJS("""
            (function() {
              const src = document.getElementById('src');
              const dt = new DataTransfer();
              const startEv = new DragEvent('dragstart', { bubbles: true, cancelable: true, clientX: 30, clientY: 25, dataTransfer: dt });
              src.dispatchEvent(startEv);
              window.dispatchEvent(new MouseEvent('mousemove', { bubbles: true, cancelable: true, clientX: 180, clientY: 40, buttons: 1 }));
              window.dispatchEvent(new MouseEvent('mouseup', { bubbles: true, cancelable: true, clientX: 180, clientY: 40, buttons: 0 }));
              return JSON.stringify({ prevented: startEv.defaultPrevented, log: window.log });
            })();
            """, in: web) as? String
        XCTAssertEqual(enabledResult, #"{"prevented":true,"log":["start","enter","drop:card-99:ok","end:move"]}"#)

        // Außerhalb des Kiosk-Modus (Bridge aus): nativer dragstart bleibt unberührt.
        panel.setHighLevelDragBridge(false)
        let disabledResult = try evalJS("""
            (function() {
              const src = document.getElementById('src');
              const dt = new DataTransfer();
              const startEv = new DragEvent('dragstart', { bubbles: true, cancelable: true, clientX: 30, clientY: 25, dataTransfer: dt });
              src.dispatchEvent(startEv);
              return startEv.defaultPrevented;
            })();
            """, in: web) as? Bool
        XCTAssertEqual(disabledResult, false)
    }

    func testExternalFileAndTextDropsWorkAtPresentationLevel() throws {
        let panel = OverlayPanel()
        defer { panel.orderOut(nil) }
        let web = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? WKWebView }.first)

        let html = """
        <!doctype html><html><body style="margin:0">
          <div id="zone" style="position:fixed;left:10px;top:10px;width:140px;height:80px">Zone</div>
          <input id="fileInput" type="file" style="position:fixed;left:10px;top:110px;width:140px;height:40px" />
          <textarea id="editor" style="position:fixed;left:10px;top:170px;width:140px;height:40px"></textarea>
          <script>
            window.zoneResult = null;
            window.fileInputChanged = false;
            const zone = document.getElementById('zone');
            zone.addEventListener('dragover', (e) => e.preventDefault());
            zone.addEventListener('drop', async (e) => {
              e.preventDefault();
              const f = e.dataTransfer.files[0];
              window.zoneResult = f ? { name: f.name, type: f.type, text: await f.text() } : null;
            });
            document.getElementById('fileInput').addEventListener('change', (e) => {
              window.fileInputChanged = e.target.files.length === 1 && e.target.files[0].name === 'beleg.txt';
            });
          </script>
        </body></html>
        """
        loadHTML(html, in: web)

        let filePayload = BrowserDragPayload(
            files: [.init(name: "beleg.txt", mimeType: "text/plain", base64: Data("Kiosk-Datei".utf8).base64EncodedString())],
            strings: [:]
        )

        // 1) Drop auf eine eigene Dropzone
        let dropZoneDone = expectation(description: "dropZone")
        panel.deliverExternalDragMove(at: CGPoint(x: 50, y: 40), payload: BrowserDragPayload(
            files: [.init(name: "beleg.txt", mimeType: "text/plain", base64: "")], strings: [:]
        ))
        panel.deliverExternalDragDrop(at: CGPoint(x: 50, y: 40), payload: filePayload) { ok in
            XCTAssertTrue(ok)
            dropZoneDone.fulfill()
        }
        wait(for: [dropZoneDone], timeout: 5)

        // Warten bis async f.text() im drop-Handler durchgelaufen ist.
        let zoneJSON = try evalJS("new Promise(r => setTimeout(() => r(JSON.stringify(window.zoneResult)), 50))", in: web) as? String
        XCTAssertEqual(zoneJSON, #"{"name":"beleg.txt","type":"text/plain","text":"Kiosk-Datei"}"#)

        // 2) Drop direkt auf <input type="file">
        let fileInputDone = expectation(description: "fileInput")
        panel.deliverExternalDragDrop(at: CGPoint(x: 50, y: 125), payload: filePayload) { ok in
            XCTAssertTrue(ok)
            fileInputDone.fulfill()
        }
        wait(for: [fileInputDone], timeout: 5)
        XCTAssertEqual(try evalJS("window.fileInputChanged", in: web) as? Bool, true)

        // 3) Text-Drop in <textarea>
        let textDone = expectation(description: "textDrop")
        panel.deliverExternalDragDrop(at: CGPoint(x: 50, y: 185),
                                      payload: BrowserDragPayload(files: [], strings: ["text/plain": "Eingefügt"])) { ok in
            XCTAssertTrue(ok)
            textDone.fulfill()
        }
        wait(for: [textDone], timeout: 5)
        XCTAssertEqual(try evalJS("document.getElementById('editor').value", in: web) as? String, "Eingefügt")
    }

    private func loadHTML(_ html: String, in web: WKWebView) {
        let loaded = expectation(description: "loadHTML")
        final class Loader: NSObject, WKNavigationDelegate {
            let onFinish: () -> Void
            init(_ onFinish: @escaping () -> Void) { self.onFinish = onFinish }
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onFinish() }
        }
        let previous = web.navigationDelegate
        let loader = Loader { loaded.fulfill() }
        web.navigationDelegate = loader
        web.loadHTMLString(html, baseURL: nil)
        wait(for: [loaded], timeout: 5)
        web.navigationDelegate = previous
        _ = loader
    }

    private func evalJS(_ script: String, in web: WKWebView) throws -> Any? {
        let done = expectation(description: "evalJS")
        var output: Any?
        var evalError: Error?
        web.callAsyncJavaScript("return \(script);", arguments: [:], in: nil, in: .page) { result in
            switch result {
            case .success(let value): output = value
            case .failure(let error): evalError = error
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        if let evalError { throw evalError }
        return output
    }
}
