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
    /// Über der Zieh-Ebene (500) liefert macOS keine nativen Drops; `dropLevel` muss strikt
    /// darunter (499) liegen und beim Ausblenden wieder auf `presentationLevel` zurückkehren.
    func testDropLevelIsStrictlyBelowDraggingWindowAndRestores() {
        XCTAssertEqual(OverlayPanel.dropLevel.rawValue, Int(CGWindowLevelForKey(.draggingWindow)) - 1)
        XCTAssertLessThan(OverlayPanel.dropLevel.rawValue, OverlayPanel.dragImageLevelRawValue)
        XCTAssertGreaterThan(OverlayPanel.presentationLevel.rawValue, OverlayPanel.dragImageLevelRawValue)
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
            win(pid: 99, layer: Int(CGWindowLevelForKey(.screenSaverWindow)), owner: "screencaptureui"),
            win(pid: 99, layer: 1000, alpha: 0),
            win(pid: 99, layer: 1000, bounds: .zero),
            win(pid: 99, layer: 1000, bounds: CGRect(x: 900, y: 100, width: 400, height: 400)),
            win(pid: 99, layer: OverlayPanel.dropLevel.rawValue),
            win(pid: 99, layer: OverlayPanel.dragImageLevelRawValue),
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

    /// Regressions-Test für die beiden Hauptursachen verlorener externer Drops über hohen Ebenen:
    /// 1) `clearContents()` erhöht `changeCount` vor `writeObjects()` -> leerer Zwischenzustand darf den Drag nicht verwerfen.
    /// 2) Finder/CoreDrag leert `NSPasteboard(.drag)` beim Loslassen -> der gespeicherte Snapshot muss den Drop trotzdem liefern,
    ///    inkl. funktionierendem `webkitGetAsEntry().file()`.
    func testExternalDropSurvivesPasteboardClearAndSupportsWebkitGetAsEntry() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("abgabe.txt")
        try Data("Hallo aus Kiosk-Drop".utf8).write(to: fileURL)

        let panel = OverlayPanel()
        defer { panel.orderOut(nil) }
        let web = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? WKWebView }.first)

        let html = """
        <!doctype html><html><body style="margin:0">
          <div id="zone" style="position:fixed;left:10px;top:10px;width:220px;height:120px">Dropzone</div>
          <script>
            window.entryResult = null;
            const zone = document.getElementById('zone');
            zone.addEventListener('dragover', (e) => e.preventDefault());
            zone.addEventListener('drop', (e) => {
              e.preventDefault();
              const item = e.dataTransfer.items[0];
              const entry = item && item.webkitGetAsEntry ? item.webkitGetAsEntry() : null;
              if (!entry) { window.entryResult = 'no-entry'; return; }
              entry.file(async (file) => {
                window.entryResult = file.name + ':' + (await file.text());
              }, (err) => {
                window.entryResult = 'err:' + String(err);
              });
            });
          </script>
        </body></html>
        """
        loadHTML(html, in: web)

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        // 1) clearContents() erhöht changeCount, Pasteboard ist aber noch leer -> darf nicht hängen bleiben.
        pb.clearContents()
        XCTAssertFalse(panel.startExternalDragTrackingIfNeeded(pasteboard: pb, startTimer: false))

        // 2) Quelle schreibt Datei mit demselben changeCount -> Snapshot greift.
        let item = NSPasteboardItem()
        item.setString(fileURL.absoluteString, forType: .fileURL)
        pb.writeObjects([item])
        XCTAssertTrue(panel.startExternalDragTrackingIfNeeded(pasteboard: pb, startTimer: false))

        // 3) Finder/CoreDrag leert das Drag-Pasteboard sofort beim Loslassen.
        pb.clearContents()

        // 4) Drop muss trotzdem die echten Dateibytes und ein funktionierendes webkitGetAsEntry liefern.
        let dropDone = expectation(description: "dropAfterClear")
        panel.finishExternalDrag(pasteboard: pb, cssDropPoint: CGPoint(x: 60, y: 50)) { ok in
            XCTAssertTrue(ok)
            dropDone.fulfill()
        }
        wait(for: [dropDone], timeout: 5)

        let entryResult = try evalJS("new Promise(r => setTimeout(() => r(window.entryResult), 50))", in: web) as? String
        XCTAssertEqual(entryResult, "abgabe.txt:Hallo aus Kiosk-Drop")
    }

    /// Testet echtes In-Page-Drag-&-Drop über echte NSEvents (Mousedown/Dragged/Mouseup)
    /// auf `presentationLevel` inkl. Capture-Phase `stopPropagation()` und `onNativeMouseUp`-Aufräumen.
    func testInPageRealMouseDragAndNativeMouseUpCleanupAtPresentationLevel() throws {
        let panel = OverlayPanel()
        defer { panel.orderOut(nil) }
        panel.level = OverlayPanel.presentationLevel
        panel.orderFrontRegardless()
        panel.makeKey()
        let web = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? WKWebView }.first)

        let html = """
        <!doctype html><html><body style="margin:0">
          <div id="src" draggable="true" style="position:fixed;left:20px;top:20px;width:80px;height:40px">Card</div>
          <div id="dst" style="position:fixed;left:180px;top:20px;width:120px;height:80px">Drop</div>
          <script>
            window.log = [];
            const src = document.getElementById('src');
            const dst = document.getElementById('dst');
            document.addEventListener('dragstart', (e) => {
              e.dataTransfer.setData('text/plain', 'real-drag-1');
              e.dataTransfer.setData('application/x-tag', '');
              e.stopPropagation();
            }, true);
            src.addEventListener('dragend', (e) => window.log.push('end:' + e.dataTransfer.dropEffect));
            dst.addEventListener('dragover', (e) => { e.preventDefault(); e.dataTransfer.dropEffect = 'copy'; });
            dst.addEventListener('drop', (e) => {
              e.preventDefault();
              window.log.push('drop:' + e.dataTransfer.getData('text/plain') + ':hasTag=' + e.dataTransfer.types.includes('application/x-tag'));
            });
          </script>
        </body></html>
        """
        loadHTML(html, in: web)
        panel.setHighLevelDragBridge(true)
        _ = try evalJS("window.__virtualDragBridge.isEnabled()", in: web)

        func send(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat) {
            let webPt = NSPoint(x: x, y: web.isFlipped ? y : (web.bounds.height - y))
            let winPt = web.convert(webPt, to: nil)
            let ev = NSEvent.mouseEvent(with: type,
                                        location: winPt,
                                        modifierFlags: [],
                                        timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: panel.windowNumber,
                                        context: nil,
                                        eventNumber: 1,
                                        clickCount: 1,
                                        pressure: type == .leftMouseUp ? 0 : 1)!
            panel.sendEvent(ev)
            RunLoop.current.run(until: Date().addingTimeInterval(0.04))
        }

        send(.leftMouseDown, x: 50, y: 40)
        send(.leftMouseDragged, x: 75, y: 40)
        send(.leftMouseDragged, x: 220, y: 50)
        send(.leftMouseUp, x: 220, y: 50)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))

        let logJSON = try evalJS("JSON.stringify(window.log)", in: web) as? String
        XCTAssertEqual(logJSON, #"["drop:real-drag-1:hasTag=true","end:copy"]"#)

        // Startet man einen Drag und lässt außerhalb los, räumt onNativeMouseUp sauber auf.
        send(.leftMouseDown, x: 50, y: 40)
        send(.leftMouseDragged, x: 75, y: 40)
        let cleanupLog = try evalJS("""
            (function() {
              window.log = [];
              window.__virtualDragBridge.onNativeMouseUp();
              return JSON.stringify(window.log);
            })();
            """, in: web) as? String
        XCTAssertEqual(cleanupLog, #"["end:none"]"#)
    }

    /// Schmale/mobile Seiten (z. B. ChatGPT < 768 px) deaktivieren eigene dragover/drop-Handler,
    /// haben aber versteckte <input type="file"> im Composer. Der Fallback muss die Datei trotzdem
    /// annehmen (ohne Kamera-Inputs zu wählen und ohne bei eigenen drop-Handlern doppelt auszulösen).
    func testNarrowLayoutHiddenFileInputFallbackForPNGDrops() throws {
        let panel = OverlayPanel()
        defer { panel.orderOut(nil) }
        let web = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? WKWebView }.first)

        let html = """
        <!doctype html><html><body style="margin:0">
          <form id="composer" style="position:fixed;left:0;top:0;width:400px;height:200px">
            <input id="camera" type="file" accept="image/*" capture="environment" style="display:none" />
            <input id="files" type="file" style="display:none" />
            <div id="area" style="width:400px;height:200px">Ask</div>
          </form>
          <script>
            window.received = [];
            for (const id of ['camera', 'files']) {
              document.getElementById(id).addEventListener('change', (e) => {
                window.received.push(id + ':' + (e.target.files[0]?.name || ''));
              });
            }
          </script>
        </body></html>
        """
        loadHTML(html, in: web)

        // 1) Nativer dragover/drop ohne Seiten-Handler -> Bubble-Fallback nimmt PNG an.
        let nativeRes = try evalJS("""
            (function() {
              const dt = new DataTransfer();
              dt.items.add(new File([new Uint8Array([1, 2, 3])], 'shot.png', { type: 'image/png' }));
              const area = document.getElementById('area');
              const over = new DragEvent('dragover', { bubbles: true, cancelable: true, dataTransfer: dt });
              area.dispatchEvent(over);
              const drop = new DragEvent('drop', { bubbles: true, cancelable: true, dataTransfer: dt });
              area.dispatchEvent(drop);
              return JSON.stringify({ overDP: over.defaultPrevented, dropDP: drop.defaultPrevented, received: window.received });
            })();
            """, in: web) as? String
        XCTAssertEqual(nativeRes, #"{"overDP":true,"dropDP":true,"received":["files:shot.png"]}"#)

        // 2) High-Level-Bridge externalDrop -> greift ebenfalls auf das versteckte Composer-Input.
        let done = expectation(description: "highLevelFallback")
        let payload = BrowserDragPayload(
            files: [.init(name: "kiosk-shot.png", mimeType: "image/png", base64: Data([1, 2, 3]).base64EncodedString())],
            strings: [:]
        )
        panel.deliverExternalDragDrop(at: CGPoint(x: 100, y: 100), payload: payload) { ok in
            XCTAssertTrue(ok)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        let afterBoth = try evalJS("JSON.stringify(window.received)", in: web) as? String
        XCTAssertEqual(afterBoth, #"["files:shot.png","files:kiosk-shot.png"]"#)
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
