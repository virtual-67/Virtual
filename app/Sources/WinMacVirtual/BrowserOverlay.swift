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
        if Settings.shared.browserOverlayEnabled {
            try? configure(Settings.shared.browserOverlayShortcut)
        } else {
            if let hotkey { UnregisterEventHotKey(hotkey) }
            hotkey = nil
            registered = nil
            hide()
        }
    }

    private var registered: (UInt32, UInt32)?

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
        let panel = self.panel ?? OverlayPanel()
        self.panel = panel
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.focusAddressIfEmpty()
    }

    func hide() {
        panel?.orderOut(nil)
    }
}

/// Schwebendes Browserfenster. Nicht aktivierend: Tippen geht in den Browser, ein Klick ins
/// Spiel gibt die Tastatur dorthin zurück, das Fenster bleibt trotzdem oben.
final class OverlayPanel: NSPanel, WKNavigationDelegate, NSTextFieldDelegate {
    /// Captured Wine windows can reach shielding + 2. Stay above them without
    /// requesting a level outside the window server's supported range.
    static var presentationLevel: NSWindow.Level {
        NSWindow.Level(rawValue: min(Int(CGShieldingWindowLevel()) + 3,
                                     Int(CGWindowLevelForKey(.maximumWindow))))
    }
    private let web: WKWebView
    private let address = NSTextField()
    private let opacity = NSSlider(value: 1, minValue: 0.2, maxValue: 1, target: nil, action: nil)
    private let back = NSButton()
    private let forward = NSButton()

    private enum Key {
        static let url = "browserOverlayURL"
        static let alpha = "browserOverlayAlpha"
    }

    init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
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
        let start = UserDefaults.standard.string(forKey: Key.url).flatMap(URL.init(string:))
        if let start { web.load(URLRequest(url: start)) }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Schließen blendet nur aus; Seite und Anmeldungen bleiben erhalten.
    override func close() { BrowserOverlay.shared.hide() }

    private func build() {
        func iconButton(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
            let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(),
                                  target: self, action: action)
            button.bezelStyle = .texturedRounded
            button.isBordered = false
            button.toolTip = label
            button.setAccessibilityLabel(label)
            return button
        }
        back.image = NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: "Zurück")
        back.target = self; back.action = #selector(goBack); back.isBordered = false; back.toolTip = "Zurück"
        forward.image = NSImage(systemSymbolName: "chevron.forward", accessibilityDescription: "Vor")
        forward.target = self; forward.action = #selector(goForward); forward.isBordered = false; forward.toolTip = "Vor"
        let reload = iconButton("arrow.clockwise", "Neu laden", #selector(reloadPage))

        address.placeholderString = "Adresse oder Suchbegriff"
        address.bezelStyle = .roundedBezel
        address.delegate = self
        address.target = self
        address.action = #selector(openAddress)
        address.lineBreakMode = .byTruncatingTail
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let eye = NSImageView(image: NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: "Durchsichtigkeit") ?? NSImage())
        eye.contentTintColor = .secondaryLabelColor
        opacity.target = self
        opacity.action = #selector(opacityChanged)
        opacity.toolTip = "Durchsichtigkeit"
        opacity.setAccessibilityLabel("Durchsichtigkeit")
        opacity.widthAnchor.constraint(equalToConstant: 110).isActive = true

        let bar = NSStackView(views: [back, forward, reload, address, eye, opacity])
        bar.orientation = .horizontal
        bar.spacing = 8
        bar.alignment = .centerY
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 78, bottom: 0, right: 12)

        let content = NSView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        web.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(bar)
        content.addSubview(web)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: content.topAnchor, constant: 4),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 30),
            web.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 4),
            web.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])
        contentView = content
        updateButtons()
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

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let url = webView.url {
            address.stringValue = url.absoluteString
            UserDefaults.standard.set(url.absoluteString, forKey: Key.url)
        }
        updateButtons()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if let url = webView.url { address.stringValue = url.absoluteString }
        updateButtons()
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
