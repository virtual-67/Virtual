import AppKit
import Carbon
import WebKit
import CoreGraphics

/// Browser als Overlay: eine frei wählbare Tastenkombination blendet ein Browserfenster ein,
/// das über allen Fenstern liegt – auch über Vollbild-Spielen, auf jedem Schreibtisch und
/// wenn Virtual nur im Hintergrund läuft. Ein Klick ins Spiel lässt es nicht nach hinten fallen.
/// Die Verfügbarkeit hängt nicht von Prozessnamen oder dem aktiven Windows-Desktop ab.
final class BrowserOverlay: NSObject {
    static let shared = BrowserOverlay()
    static let hotkeyID: UInt32 = 2

    private var hotkey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var panel: OverlayPanel?
    private weak var previousApp: NSRunningApplication?

    private override init() {
        super.init()
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard id.signature == OverlayController.hotkeySignature, id.id == BrowserOverlay.hotkeyID else {
                return OSStatus(eventNotHandledErr)
            }
            let overlay = Unmanaged<BrowserOverlay>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { overlay.toggle() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    /// Beim Start und nach Änderungen in den Einstellungen.
    func update() {
        guard !ShortcutRecorder.isCapturing else { return }
        if Settings.shared.browserOverlayEnabled {
            do { try configure(Settings.shared.browserOverlayShortcut) }
            catch { NSLog("Virtual: Browser-Tastenkombination nicht registriert: %@", error.localizedDescription) }
        } else {
            if let hotkey { UnregisterEventHotKey(hotkey) }
            hotkey = nil
            registered = nil
            hide()
        }
    }

    private var registered: (UInt32, UInt32)?

    func unregisterShortcut() {
        if let hotkey { UnregisterEventHotKey(hotkey) }
        hotkey = nil
        registered = nil
    }

    /// Prüft eine neue Kombination und ersetzt die aktive erst, wenn sie frei ist.
    func configure(_ shortcut: OverlayController.Shortcut) throws {
        if let registered, hotkey != nil, registered.0 == shortcut.key && registered.1 == shortcut.modifiers { return }
        var candidate: EventHotKeyRef?
        let id = EventHotKeyID(signature: OverlayController.hotkeySignature, id: Self.hotkeyID)
        let status = RegisterEventHotKey(shortcut.key, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &candidate)
        guard status == noErr else { throw OverlayController.OverlayError.shortcut(status) }
        if let hotkey { UnregisterEventHotKey(hotkey) }
        hotkey = candidate
        registered = (shortcut.key, shortcut.modifiers)
    }

    func toggle() {
        if let panel, panel.isVisible { hide() } else { show() }
    }

    func show() {
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() {
            previousApp = front
        }
        let panel = self.panel ?? OverlayPanel()
        self.panel = panel
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.focusAddressIfEmpty()
        panel.watchDrags(true)
    }

    func hide() {
        panel?.watchDrags(false)
        panel?.resignKey()
        panel?.orderOut(nil)
        if let prev = previousApp, !prev.isTerminated {
            prev.activate(options: [])
        }
        previousApp = nil
    }
}

/// Schwebendes Browserfenster. Nicht aktivierend: Tippen geht in den Browser, ein Klick ins
/// Spiel gibt die Tastatur dorthin zurück, das Fenster bleibt trotzdem oben.
final class OverlayPanel: NSPanel, WKNavigationDelegate, WKUIDelegate, NSTextFieldDelegate {
    /// Captured Wine windows can reach shielding + 2. Stay above them without
    /// requesting a level outside the window server's supported range.
    static var presentationLevel: NSWindow.Level {
        NSWindow.Level(rawValue: min(Int(CGShieldingWindowLevel()) + 3,
                                     Int(CGWindowLevelForKey(.maximumWindow))))
    }
    /// macOS CoreDrag platziert das Zieh-Bild auf Ebene `kCGDraggingWindowLevel` (500)
    /// und liefert native Drops nur an Fenster strikt darunter (499).
    /// 499 liegt trotzdem noch über allen normalen Fenstern, Vollbild-Apps, Dock, Menüleiste und Menüs.
    static var dropLevel: NSWindow.Level {
        NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.draggingWindow)) - 1)
    }
    /// Ebene des macOS-Zieh-Bilds selbst (500). Erst fremde Fenster strikt darüber (z. B. Kiosk/SEB/
    /// geschirmte Vollbild-Spiele) erzwingen `presentationLevel` + JS-Brücke.
    static var dragImageLevelRawValue: Int {
        Int(CGWindowLevelForKey(.draggingWindow))
    }
    private let web: WKWebView
    private var dragMonitors: [Any] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var windowObservers: [NSObjectProtocol] = []
    private var dragWatchTimer: Timer?
    private var dragPollTickCount = 0
    private var externalDragTimer: Timer?
    private var highLevelDragBridgeEnabled = false
    private var lastDragPasteboardCount = NSPasteboard(name: .drag).changeCount
    private var activeExternalDragSnapshot: BrowserDragPayload.Snapshot?
    private var activeExternalDragPreview: BrowserDragPayload?
    private var activeExternalDragInsideWeb = false
    private var lastExternalDragPoint: CGPoint?
    private var lastExternalDragMoveAt: TimeInterval = 0
    private let address = NSTextField()
    private let addressIcon = NSImageView()
    private let opacity = NSSlider(value: 1, minValue: 0.05, maxValue: 1, target: nil, action: nil)
    private let back = NSButton()
    private let forward = NSButton()

    private enum Key {
        static let url = "browserOverlayURL"
        static let alpha = "browserOverlayAlpha"
    }

    init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.applicationNameForUserAgent = "Version/18.4 Safari/605.1.15"
        config.userContentController.addUserScript(BrowserDragBridge.makeUserScript())
        web = WKWebView(frame: .zero, configuration: config)
        super.init(contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
                   styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        title = "Browser"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isFloatingPanel = true
        level = Self.presentationLevel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        canHide = false
        becomesKeyOnlyIfNeeded = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = false
        minSize = NSSize(width: 360, height: 240)
        setFrameAutosaveName("VirtualBrowserOverlay")
        if frame.origin == .zero { center() }

        let alpha = UserDefaults.standard.object(forKey: Key.alpha) as? Double ?? 1
        opacity.doubleValue = alpha
        alphaValue = CGFloat(alpha)
        build()
        web.navigationDelegate = self
        web.uiDelegate = self
        let start = UserDefaults.standard.string(forKey: Key.url).flatMap(URL.init(string:))
        if let start { web.load(URLRequest(url: start)) }
    }

    deinit {
        dragMonitors.forEach(NSEvent.removeMonitor)
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        dragWatchTimer?.invalidate()
        externalDragTimer?.invalidate()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Schließen blendet nur aus; Seite und Anmeldungen bleiben erhalten.
    override func close() { BrowserOverlay.shared.hide() }

    // MARK: Drag & Drop
    // Ohne fremdes Fenster über Ebene 500 bleibt das Overlay im sichtbaren Zustand direkt auf Ebene 499
    // (strikt unter dem CoreDrag-Zieh-Bild auf 500, aber weiter über allen normalen Fenstern, Vollbild-Apps,
    // Dock und Menüleiste), damit natives macOS CoreDrag ohne Verzögerung funktioniert.
    // Sobald ein fremdes Fenster > 500 (Kiosk/SEB/geschirmtes Vollbild-Spiel) das Overlay überdeckt,
    // wechselt das Overlay sofort auf `presentationLevel` darüber und die JS-/Pasteboard-Brücke übernimmt
    // sowohl HTML5-Drag-&-Drop in der Seite als auch externe Drops aus macOS.

    func watchDrags(_ on: Bool) {
        dragMonitors.forEach(NSEvent.removeMonitor)
        dragMonitors = []
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        workspaceObservers = []
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        dragWatchTimer?.invalidate()
        dragWatchTimer = nil
        dragPollTickCount = 0
        stopExternalDragTracking(sendLeave: true)
        if !on {
            setHighLevelDragBridge(false)
            restoreLevel(force: true)
            return
        }

        let pb = NSPasteboard(name: .drag)
        let leftPressed = NSEvent.pressedMouseButtons & 1 != 0
        lastDragPasteboardCount = leftPressed ? (pb.changeCount - 1) : pb.changeCount
        syncDragBridgeMode()

        let pressedOrDragged: (NSEvent) -> Void = { [weak self] _ in self?.handleMouseDownOrDrag() }
        let released: (NSEvent) -> Void = { [weak self] _ in self?.handleMouseReleased() }
        let downOrDrag: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged]
        let up: NSEvent.EventTypeMask = [.leftMouseUp, .mouseMoved]
        [NSEvent.addGlobalMonitorForEvents(matching: downOrDrag, handler: pressedOrDragged),
         NSEvent.addGlobalMonitorForEvents(matching: up, handler: released),
         NSEvent.addLocalMonitorForEvents(matching: downOrDrag) { [weak self] event in
             self?.handleMouseDownOrDrag()
             return event
         },
         NSEvent.addLocalMonitorForEvents(matching: up) { released($0); return $0 }]
            .compactMap { $0 }.forEach { dragMonitors.append($0) }

        let wsCenter = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            workspaceObservers.append(wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.syncDragBridgeMode()
            })
        }
        let nc = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            windowObservers.append(nc.addObserver(forName: name, object: self, queue: .main) { [weak self] _ in
                self?.syncDragBridgeMode()
            })
        }

        // Schneller, leichter Check (33 Hz) für Maustaste & Drag-Pasteboard; die teurere Fensterliste
        // wird nur alle ~240 ms sowie bei App-/Space-/Fenster-Wechseln geprüft.
        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in
            self?.pollDragState()
        }
        RunLoop.main.add(timer, forMode: .common)
        dragWatchTimer = timer
    }

    private func handleMouseDownOrDrag() {
        syncDragBridgeMode()
        if highLevelDragBridgeEnabled || level > Self.dropLevel {
            checkExternalHighLevelDrag()
        }
    }

    private func handleMouseReleased() {
        guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
        if activeExternalDragSnapshot != nil {
            finishExternalDrag()
        }
        if highLevelDragBridgeEnabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                guard let self, self.highLevelDragBridgeEnabled, NSEvent.pressedMouseButtons & 1 == 0 else { return }
                self.web.evaluateJavaScript("window.__virtualDragBridge && window.__virtualDragBridge.onNativeMouseUp();",
                                            completionHandler: nil)
            }
        }
    }

    private func pollDragState() {
        dragPollTickCount &+= 1
        if dragPollTickCount % 8 == 0 {
            syncDragBridgeMode()
        }
        let leftPressed = NSEvent.pressedMouseButtons & 1 != 0
        let pb = NSPasteboard(name: .drag)
        let currentCount = pb.changeCount

        if !leftPressed {
            if activeExternalDragSnapshot != nil {
                finishExternalDrag(pasteboard: pb)
            } else {
                lastDragPasteboardCount = currentCount
            }
            return
        }

        if activeExternalDragSnapshot == nil, currentCount != lastDragPasteboardCount {
            if highLevelDragBridgeEnabled || level > Self.dropLevel {
                startExternalDragTrackingIfNeeded(pasteboard: pb)
            }
        }
    }

    private func syncDragBridgeMode() {
        let blocked = Self.foreignWindowAboveDropLevel(overlapping: frame)
        setHighLevelDragBridge(blocked)
        if blocked {
            if level != Self.presentationLevel {
                level = Self.presentationLevel
                orderFrontRegardless()
            }
        } else if level != Self.dropLevel {
            level = Self.dropLevel
        }
    }

    func setHighLevelDragBridge(_ enabled: Bool) {
        guard highLevelDragBridgeEnabled != enabled else { return }
        highLevelDragBridgeEnabled = enabled
        pushDragBridgeState()
    }

    private func pushDragBridgeState() {
        let flag = highLevelDragBridgeEnabled ? "true" : "false"
        web.evaluateJavaScript("window.__virtualDragBridge && window.__virtualDragBridge.setEnabled(\(flag));",
                               completionHandler: nil)
    }

    private func checkExternalHighLevelDrag() {
        guard NSEvent.pressedMouseButtons & 1 != 0, highLevelDragBridgeEnabled || level > Self.dropLevel else { return }
        let pb = NSPasteboard(name: .drag)
        guard pb.changeCount != lastDragPasteboardCount else { return }
        startExternalDragTrackingIfNeeded(pasteboard: pb)
    }

    /// Startet das High-Level-External-Drag-Tracking und friert Dateipfade/Daten ein, sobald das Pasteboard
    /// befüllt ist. Ist es nach `clearContents()` noch leer, bleibt `lastDragPasteboardCount` bewusst unverändert,
    /// damit der folgende `writeObjects()`-Aufruf mit demselben `changeCount` noch erfasst wird.
    @discardableResult
    func startExternalDragTrackingIfNeeded(pasteboard: NSPasteboard, startTimer: Bool = true) -> Bool {
        guard activeExternalDragSnapshot == nil else { return true }
        let snapshot = BrowserDragPayload.snapshot(from: pasteboard)
        guard !snapshot.isEmpty else { return false }
        lastDragPasteboardCount = pasteboard.changeCount
        activeExternalDragSnapshot = snapshot
        activeExternalDragPreview = snapshot.preview
        activeExternalDragInsideWeb = false
        lastExternalDragPoint = nil
        lastExternalDragMoveAt = 0

        if startTimer {
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                self?.tickExternalDrag()
            }
            RunLoop.main.add(timer, forMode: .common)
            externalDragTimer = timer
            tickExternalDrag()
        }
        return true
    }

    private func tickExternalDrag() {
        guard let preview = activeExternalDragPreview else {
            stopExternalDragTracking(sendLeave: false)
            return
        }
        guard NSEvent.pressedMouseButtons & 1 != 0 else {
            finishExternalDrag()
            return
        }
        if let cssPoint = webCSSPoint(forScreenPoint: NSEvent.mouseLocation) {
            let now = ProcessInfo.processInfo.systemUptime
            let moved: Bool
            if let last = lastExternalDragPoint {
                moved = hypot(cssPoint.x - last.x, cssPoint.y - last.y) >= 0.5
            } else {
                moved = true
            }
            if !activeExternalDragInsideWeb || moved || (now - lastExternalDragMoveAt) >= 0.1 {
                activeExternalDragInsideWeb = true
                lastExternalDragPoint = cssPoint
                lastExternalDragMoveAt = now
                deliverExternalDragMove(at: cssPoint, payload: preview)
            }
        } else if activeExternalDragInsideWeb {
            activeExternalDragInsideWeb = false
            lastExternalDragPoint = nil
            deliverExternalDragLeave()
        }
    }

    func finishExternalDrag(pasteboard: NSPasteboard = NSPasteboard(name: .drag),
                            cssDropPoint: CGPoint? = nil,
                            completion: ((Bool) -> Void)? = nil) {
        let snapshot = activeExternalDragSnapshot
        let dropPoint = cssDropPoint ?? webCSSPoint(forScreenPoint: NSEvent.mouseLocation)
        lastDragPasteboardCount = pasteboard.changeCount
        stopExternalDragTracking(sendLeave: false)
        guard let snapshot else {
            completion?(false)
            return
        }

        if let dropPoint {
            var fullPayload = snapshot.full()
            if fullPayload.isEmpty {
                fullPayload = BrowserDragPayload.full(from: pasteboard)
            }
            if !fullPayload.isEmpty {
                deliverExternalDragDrop(at: dropPoint, payload: fullPayload, completion: completion)
            } else {
                deliverExternalDragLeave()
                completion?(false)
            }
        } else {
            deliverExternalDragLeave()
            completion?(false)
        }
    }

    private func stopExternalDragTracking(sendLeave: Bool) {
        externalDragTimer?.invalidate()
        externalDragTimer = nil
        let wasInside = activeExternalDragInsideWeb
        activeExternalDragSnapshot = nil
        activeExternalDragPreview = nil
        activeExternalDragInsideWeb = false
        lastExternalDragPoint = nil
        if sendLeave && wasInside {
            deliverExternalDragLeave()
        }
    }

    private func webCSSPoint(forScreenPoint screenPoint: NSPoint) -> CGPoint? {
        guard isVisible else { return nil }
        let windowPoint = convertPoint(fromScreen: screenPoint)
        let webPoint = web.convert(windowPoint, from: nil)
        guard web.bounds.contains(webPoint) else { return nil }
        let zoom = max(web.pageZoom, 0.01)
        let y = web.isFlipped ? webPoint.y : (web.bounds.height - webPoint.y)
        return CGPoint(x: webPoint.x / zoom, y: y / zoom)
    }

    func deliverExternalDragMove(at cssPoint: CGPoint, payload: BrowserDragPayload) {
        web.callAsyncJavaScript(
            "return window.__virtualDragBridge ? window.__virtualDragBridge.externalMove(x, y, payload) : false;",
            arguments: ["x": Double(cssPoint.x), "y": Double(cssPoint.y), "payload": payload.jsDictionary()],
            in: nil, in: .page, completionHandler: nil
        )
    }

    func deliverExternalDragDrop(at cssPoint: CGPoint, payload: BrowserDragPayload,
                                 completion: ((Bool) -> Void)? = nil) {
        web.callAsyncJavaScript(
            "return window.__virtualDragBridge ? window.__virtualDragBridge.externalDrop(x, y, payload) : false;",
            arguments: ["x": Double(cssPoint.x), "y": Double(cssPoint.y), "payload": payload.jsDictionary()],
            in: nil, in: .page
        ) { result in
            if case .success(let value) = result {
                completion?(value as? Bool ?? false)
            } else {
                completion?(false)
            }
        }
    }

    func deliverExternalDragLeave() {
        web.evaluateJavaScript("window.__virtualDragBridge && window.__virtualDragBridge.externalLeave();",
                               completionHandler: nil)
    }

    private func restoreLevel(force: Bool) {
        guard level != Self.presentationLevel, force || NSEvent.pressedMouseButtons & 1 == 0 else { return }
        level = Self.presentationLevel
    }

    /// Ein sichtbares Fenster eines anderen Programms über Ebene 500, das dieses Overlay überdeckt
    /// (z. B. Kiosk-Modus oder Spiel mit belegtem Bildschirm).
    static func foreignWindowAboveDropLevel(overlapping panelFrame: NSRect? = nil) -> Bool {
        let own = Int(getpid())
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let panelQuartzRect = panelFrame.map(quartzRect(for:))
        return hasForeignWindowAboveDropLevel(in: windows, ownPID: own, overlapping: panelQuartzRect)
    }

    static func quartzRect(for appKitRect: NSRect) -> CGRect {
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        return CGRect(x: appKitRect.origin.x,
                      y: primaryHeight - appKitRect.maxY,
                      width: appKitRect.width,
                      height: appKitRect.height)
    }

    static func hasForeignWindowAboveDropLevel(in windows: [[String: Any]], ownPID: Int,
                                               overlapping panelQuartzRect: CGRect?) -> Bool {
        windows.contains { info in
            let owner = info[kCGWindowOwnerName as String] as? String
            guard (info[kCGWindowOwnerPID as String] as? Int) != ownPID,
                  (info[kCGWindowLayer as String] as? Int ?? 0) > dragImageLevelRawValue,
                  owner != "Window Server",
                  owner != "screencaptureui" else { return false }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0 { return false }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  !bounds.isEmpty else { return false }
            if let panelQuartzRect {
                return bounds.intersects(panelQuartzRect)
            }
            return true
        }
    }

    private func build() {
        func iconButton(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
            let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
                                    .withSymbolConfiguration(.init(pointSize: 13, weight: .medium)) ?? NSImage(),
                                  target: self, action: action)
            button.isBordered = false
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: 28).isActive = true
            return button
        }
        /// Glas-Kapsel um eine Gruppe von Bedienelementen (ab macOS 26 echtes Liquid Glass).
        func capsule(_ views: [NSView], spacing: CGFloat = 2, insets: NSEdgeInsets) -> GlassChromeView {
            let glass = GlassChromeView(cornerRadius: 16)
            let row = NSStackView(views: views)
            row.orientation = .horizontal
            row.distribution = .fill
            row.alignment = .centerY
            row.spacing = spacing
            glass.contentContainer.addSubview(row)
            pin(row, to: glass.contentContainer, insets: insets)
            glass.heightAnchor.constraint(equalToConstant: 32).isActive = true
            return glass
        }

        back.image = NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: "Zurück")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        back.target = self; back.action = #selector(goBack); back.isBordered = false; back.toolTip = "Zurück"
        forward.image = NSImage(systemSymbolName: "chevron.forward", accessibilityDescription: "Vor")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        forward.target = self; forward.action = #selector(goForward); forward.isBordered = false; forward.toolTip = "Vor"
        for button in [back, forward] {
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: 28).isActive = true
        }
        let navigation = capsule([back, forward], insets: NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4))

        // Adressfeld wie in Safari: eine Kapsel mit Symbol, Text und Neu-laden.
        address.placeholderString = "Adresse oder Suchbegriff"
        address.isBordered = false
        address.drawsBackground = false
        address.focusRingType = .none
        address.font = .systemFont(ofSize: 13)
        address.delegate = self
        address.target = self
        address.action = #selector(openAddress)
        address.lineBreakMode = .byTruncatingTail
        address.cell?.isScrollable = true
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)
        address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addressIcon.contentTintColor = .secondaryLabelColor
        addressIcon.setContentHuggingPriority(.required, for: .horizontal)
        updateAddressIcon()
        let reload = iconButton("arrow.clockwise", "Neu laden", #selector(reloadPage))
        let addressBar = capsule([addressIcon, address, reload], spacing: 6,
                                 insets: NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 4))
        addressBar.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let eye = NSImageView(image: NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: "Durchsichtigkeit") ?? NSImage())
        eye.contentTintColor = .secondaryLabelColor
        eye.setContentHuggingPriority(.required, for: .horizontal)
        opacity.target = self
        opacity.action = #selector(opacityChanged)
        opacity.controlSize = .small
        opacity.toolTip = "Durchsichtigkeit"
        opacity.setAccessibilityLabel("Durchsichtigkeit")
        opacity.widthAnchor.constraint(equalToConstant: 90).isActive = true
        let opacityGroup = capsule([eye, opacity], spacing: 8, insets: NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 12))

        let bar = NSStackView(views: [navigation, addressBar, opacityGroup])
        bar.orientation = .horizontal
        bar.distribution = .fill
        bar.spacing = 8
        bar.alignment = .centerY
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 78, bottom: 0, right: 10)

        let content = NSView()
        let chrome: NSView
        if #available(macOS 26.0, *) {
            // Tahoe: Glas nur auf den Bedien-Kapseln, darunter die ruhige Fensterfläche.
            chrome = CanvasView(color: .windowBackgroundColor)
        } else {
            let effect = NSVisualEffectView()
            effect.material = .titlebar
            effect.blendingMode = .behindWindow
            effect.state = .active
            chrome = effect
        }
        chrome.translatesAutoresizingMaskIntoConstraints = false
        let sep = HairlineView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        web.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(chrome)
        chrome.addSubview(bar)
        content.addSubview(sep)
        content.addSubview(web)
        NSLayoutConstraint.activate([
            chrome.topAnchor.constraint(equalTo: content.topAnchor),
            chrome.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            chrome.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            chrome.heightAnchor.constraint(equalToConstant: 48),
            bar.leadingAnchor.constraint(equalTo: chrome.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: chrome.trailingAnchor),
            bar.centerYAnchor.constraint(equalTo: chrome.centerYAnchor),
            sep.topAnchor.constraint(equalTo: chrome.bottomAnchor),
            sep.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            web.topAnchor.constraint(equalTo: sep.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])
        contentView = content
        updateButtons()
    }

    /// Schloss bei verschlüsselten Seiten, sonst Lupe – wie das Adressfeld in Safari.
    private func updateAddressIcon() {
        let secure = web.url?.scheme?.lowercased() == "https"
        let name = web.url == nil ? "magnifyingglass" : (secure ? "lock.fill" : "globe")
        addressIcon.image = NSImage(systemSymbolName: name, accessibilityDescription: secure ? "Sichere Verbindung" : nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
    }

    func focusAddressIfEmpty() {
        if web.url == nil { makeFirstResponder(address) }
    }

    @objc private func openAddress() {
        let text = address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let url: URL?
        if text.contains("://") {
            url = URL(string: text)
        } else if text.contains("."), !text.contains(" ") {
            url = URL(string: "https://" + text)
        } else {
            var search = URLComponents(string: "https://duckduckgo.com/")!
            search.queryItems = [URLQueryItem(name: "q", value: text)]
            url = search.url
        }
        guard let url else { NSSound.beep(); return }
        web.load(URLRequest(url: url))
        makeFirstResponder(web)
    }

    @objc private func goBack() { web.goBack() }
    @objc private func goForward() { web.goForward() }
    @objc private func reloadPage() { web.reload() }

    @objc private func opacityChanged() {
        alphaValue = CGFloat(opacity.doubleValue)
        UserDefaults.standard.set(opacity.doubleValue, forKey: Key.alpha)
    }

    private func updateButtons() {
        back.isEnabled = web.canGoBack
        forward.isEnabled = web.canGoForward
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        pushDragBridgeState()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let url = webView.url {
            address.stringValue = url.absoluteString
            UserDefaults.standard.set(url.absoluteString, forKey: Key.url)
        }
        updateButtons()
        pushDragBridgeState()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if let url = webView.url { address.stringValue = url.absoluteString }
        updateAddressIcon()
        updateButtons()
        pushDragBridgeState()
    }

    /// Links, die ein neues Fenster wollen, im Overlay selbst öffnen.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.targetFrame == nil {
            webView.load(navigationAction.request)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    // MARK: Fenster und Dialoge der Seite
    // Alles als Sheet am Overlay: ein eigenes Fenster läge unter dem Overlay und über Spielen unsichtbar.

    /// window.open (z. B. „Mit Google anmelden“) im Overlay selbst öffnen.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }

    /// Datei-Upload (<input type="file">).
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let open = NSOpenPanel()
        open.allowsMultipleSelection = parameters.allowsMultipleSelection
        open.canChooseDirectories = parameters.allowsDirectories
        open.canChooseFiles = true
        open.beginSheetModal(for: self) { completionHandler($0 == .OK ? open.urls : nil) }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.beginSheetModal(for: self) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Abbrechen")
        alert.beginSheetModal(for: self) { completionHandler($0 == .alertFirstButtonReturn) }
    }

    /// Esc im Adressfeld springt zurück zur Seite; ⌘L ins Adressfeld; ⌘W blendet aus.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
            switch key {
            case "l": makeFirstResponder(address); address.selectText(nil); return true
            case "w": BrowserOverlay.shared.hide(); return true
            case "r": web.reload(); return true
            case "[": web.goBack(); return true
            case "]": web.goForward(); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            address.stringValue = web.url?.absoluteString ?? ""
            makeFirstResponder(web)
            return true
        }
        return false
    }
}
