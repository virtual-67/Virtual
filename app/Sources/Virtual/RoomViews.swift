import AppKit

/// Dynamischer Hintergrund für die Hauptfläche – passt sich live an Hell- und Dunkelmodus an.
final class CanvasView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }
}

/// Native Liquid-Glass-Hülle ab macOS 26 (Tahoe), darunter weiches NSVisualEffectView.
/// Nur für schwebende Bedienelemente und Statusleisten (nicht auf Inhaltsflächen).
final class GlassChromeView: NSView {
    let contentContainer = NSView()

    init(cornerRadius: CGFloat = 18, tint: NSColor? = nil) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        contentContainer.translatesAutoresizingMaskIntoConstraints = false

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            glass.tintColor = tint
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.contentView = contentContainer
            addSubview(glass)
            NSLayoutConstraint.activate([
                glass.leadingAnchor.constraint(equalTo: leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: trailingAnchor),
                glass.topAnchor.constraint(equalTo: topAnchor),
                glass.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        } else {
            let blur = NSVisualEffectView()
            blur.material = .hudWindow
            blur.blendingMode = .withinWindow
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.cornerRadius = cornerRadius
            blur.layer?.cornerCurve = .continuous
            blur.layer?.masksToBounds = true
            blur.layer?.borderWidth = 0.75
            blur.layer?.borderColor = NSColor.separatorColor.cgColor
            blur.translatesAutoresizingMaskIntoConstraints = false
            addSubview(blur)
            blur.addSubview(contentContainer)
            NSLayoutConstraint.activate([
                blur.leadingAnchor.constraint(equalTo: leadingAnchor),
                blur.trailingAnchor.constraint(equalTo: trailingAnchor),
                blur.topAnchor.constraint(equalTo: topAnchor),
                blur.bottomAnchor.constraint(equalTo: bottomAnchor),
                contentContainer.leadingAnchor.constraint(equalTo: blur.leadingAnchor),
                contentContainer.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
                contentContainer.topAnchor.constraint(equalTo: blur.topAnchor),
                contentContainer.bottomAnchor.constraint(equalTo: blur.bottomAnchor)
            ])
        }
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// Abgerundete Fläche mit kontinuierlichen Squircle-Ecken; Farben folgen Hell/Dunkel automatisch.
class CardView: NSView {
    var fill: NSColor = .controlBackgroundColor { didSet { needsDisplay = true } }
    var border: NSColor = .separatorColor { didSet { needsDisplay = true } }
    var borderWidth: CGFloat = 0.75 { didSet { needsDisplay = true } }
    var showsElevationShadow = false { didSet { needsDisplay = true } }

    init(radius: CGFloat = 14) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = fill.cgColor
        layer?.borderColor = border.cgColor
        layer?.borderWidth = border == .clear ? 0 : borderWidth
        if showsElevationShadow {
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 0.24 : 0.06
            layer?.shadowRadius = 10
            layer?.shadowOffset = CGSize(width: 0, height: -2)
        } else {
            layer?.shadowOpacity = 0
        }
    }
}

/// Feine Trennlinie wie in macOS Systemeinstellungen.
final class HairlineView: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 1).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.65).cgColor
    }
}

/// Anklickbare Kachel mit sanftem nativen Hover- und Druckzustand.
class TileButton: CardView {
    var onClick: (() -> Void)?
    var isEnabled = true {
        didSet { alphaValue = isEnabled ? 1 : 0.48; setAccessibilityEnabled(isEnabled); updateState() }
    }
    var baseFill: NSColor = .controlBackgroundColor { didSet { updateState() } }
    var baseBorder: NSColor = .separatorColor.withAlphaComponent(0.65) { didSet { updateState() } }
    private var hovering = false
    private var pressed = false
    private var tracking: NSTrackingArea?

    override init(radius: CGFloat = 14) {
        super.init(radius: radius)
        fill = baseFill
        border = baseBorder
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Klicks gehen an die Kachel, nur eingebettete Knöpfe bleiben selbst anklickbar.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is NSButton ? hit : self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; updateState() }
    override func mouseExited(with event: NSEvent) { hovering = false; pressed = false; updateState() }
    override func mouseDown(with event: NSEvent) { guard isEnabled else { return }; pressed = true; updateState() }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        let wasPressed = pressed
        pressed = false
        updateState()
        if wasPressed && inside && isEnabled { onClick?() }
    }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onClick?()
        return true
    }

    func updateState() {
        let active = isEnabled && (hovering || pressed)
        let targetFill = active
            ? NSColor.controlAccentColor.withAlphaComponent(pressed ? 0.16 : 0.075)
            : baseFill
        let targetBorder = active
            ? NSColor.controlAccentColor.withAlphaComponent(pressed ? 0.55 : 0.35)
            : baseBorder
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            fill = targetFill
            border = targetBorder
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            fill = targetFill
            border = targetBorder
        }
    }
}

/// Farbiges Squircle-Symbol wie in den macOS Systemeinstellungen (dezenter oberer Lichtglanz, kein Glow).
final class SymbolBadgeView: NSView {
    private let tint: NSColor
    private let gradient = CAGradientLayer()

    init(_ symbol: String, tint: NSColor, size: CGFloat = 32, pointSize: CGFloat = 15) {
        self.tint = tint
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        layer?.cornerRadius = size * 0.24
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.addSublayer(gradient)

        let image = NSImageView()
        image.translatesAutoresizingMaskIntoConstraints = false
        image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .semibold))
        image.contentTintColor = .white
        addSubview(image)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
            image.centerXAnchor.constraint(equalTo: centerXAnchor),
            image.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        gradient.frame = bounds
        updateGradientColors()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateGradientColors()
    }
    private func updateGradientColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let top = tint.blended(withFraction: 0.14, of: .white) ?? tint
            let bottom = tint.blended(withFraction: 0.10, of: .black) ?? tint
            gradient.colors = [top.cgColor, bottom.cgColor]
            gradient.startPoint = CGPoint(x: 0.5, y: 1.0)
            gradient.endPoint = CGPoint(x: 0.5, y: 0.0)
        }
    }
}

func symbolBadge(_ symbol: String, tint: NSColor, size: CGFloat = 32, pointSize: CGFloat = 15) -> NSView {
    SymbolBadgeView(symbol, tint: tint, size: size, pointSize: pointSize)
}

/// Einzelne Zeile in einer gruppierten Werkzeug-Karte (macOS Systemeinstellungen-Stil).
final class ToolRowButton: TileButton {
    init(title: String, subtitle: String, symbol: String, tint: NSColor, action: @escaping () -> Void) {
        super.init(radius: 10)
        baseFill = .clear
        baseBorder = .clear
        fill = .clear
        border = .clear
        onClick = action
        setAccessibilityLabel(title)
        setAccessibilityHelp(subtitle)
        toolTip = subtitle

        let badge = symbolBadge(symbol, tint: tint, size: 28, pointSize: 13)
        let name = NSTextField(labelWithString: title)
        name.font = .systemFont(ofSize: 13, weight: .medium)
        name.lineBreakMode = .byTruncatingTail
        let detail = NSTextField(labelWithString: subtitle)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        for label in [name, detail] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        let text = NSStackView(views: [name, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let chevron = NSImageView()
        chevron.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        chevron.contentTintColor = .tertiaryLabelColor
        chevron.setContentHuggingPriority(.required, for: .horizontal)

        let row = NSStackView(views: [badge, text, chevron])
        row.orientation = .horizontal
        row.spacing = 10
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 48)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// Werkzeug-Kachel für Einzelnutzung (Rückwärtskompatibilität).
final class ToolTile: TileButton {
    init(title: String, subtitle: String, symbol: String, tint: NSColor, action: @escaping () -> Void) {
        super.init(radius: 14)
        onClick = action
        setAccessibilityLabel(title)
        setAccessibilityHelp(subtitle)
        toolTip = subtitle
        let badge = symbolBadge(symbol, tint: tint)
        let name = NSTextField(labelWithString: title)
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        name.lineBreakMode = .byTruncatingTail
        let detail = NSTextField(labelWithString: subtitle)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        for label in [name, detail] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        let text = NSStackView(views: [name, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        let row = NSStackView(views: [badge, text])
        row.spacing = 10
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 58)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// App-Kachel: großes echtes Windows-Icon, klarer Status, runder Start-/Stopp-Knopf.
final class AppTile: TileButton {
    private let toggle: () -> Void

    init(program: Program, running: Bool, preparing: Bool = false,
         onOpen: @escaping () -> Void, onToggle: @escaping () -> Void, menu: NSMenu) {
        toggle = onToggle
        super.init(radius: 15)
        showsElevationShadow = true
        if running {
            baseBorder = NSColor.systemGreen.withAlphaComponent(0.45)
            border = baseBorder
        }
        onClick = onOpen
        self.menu = menu
        setAccessibilityLabel(program.name)
        setAccessibilityHelp(running ? "Läuft" : "Details öffnen")
        toolTip = program.path

        let icon = NSImageView()
        icon.image = program.icon
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.wantsLayer = true
        icon.layer?.shadowColor = NSColor.black.cgColor
        icon.layer?.shadowOpacity = 0.16
        icon.layer?.shadowRadius = 4
        icon.layer?.shadowOffset = CGSize(width: 0, height: -1)
        icon.translatesAutoresizingMaskIntoConstraints = false

        let name = NSTextField(labelWithString: program.name)
        name.font = .systemFont(ofSize: 13.5, weight: .semibold)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let subtitle: String
        let subtitleColor: NSColor
        if preparing {
            subtitle = "Wird vorbereitet…"
            subtitleColor = .systemOrange
        } else if running {
            subtitle = "● Läuft"
            subtitleColor = .systemGreen
        } else if !program.exists {
            subtitle = "Datei nicht gefunden"
            subtitleColor = .systemOrange
        } else if program.stayActive == true {
            subtitle = "Bereit · Hintergrund aktiv"
            subtitleColor = .secondaryLabelColor
        } else {
            subtitle = "Bereit"
            subtitleColor = .secondaryLabelColor
        }
        let status = NSTextField(labelWithString: subtitle)
        status.font = .systemFont(ofSize: 11, weight: (running || preparing) ? .medium : .regular)
        status.textColor = subtitleColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let text = NSStackView(views: [name, status])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let symbol = running ? "stop.fill" : "play.fill"
        let button = NSButton(image: NSImage(systemSymbolName: symbol,
                                             accessibilityDescription: running ? "Beenden" : "Starten")!,
                              target: nil, action: nil)
        button.target = self
        button.action = #selector(togglePressed)
        button.bezelStyle = .circular
        button.controlSize = .regular
        button.isBordered = true
        button.contentTintColor = running ? .systemRed : .controlAccentColor
        button.isEnabled = running || program.exists
        button.toolTip = running ? "Beenden" : "Starten"
        button.setContentHuggingPriority(.required, for: .horizontal)

        let row = NSStackView(views: [icon, text, button])
        row.distribution = .fill
        row.spacing = 12
        row.alignment = .centerY
        row.setCustomSpacing(8, after: text)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 42),
            icon.heightAnchor.constraint(equalToConstant: 42),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 74)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func togglePressed() { toggle() }
}

/// Kleine Kapsel mit farbigem Punkt für den Zustand eines Raums oder Programms.
func statusPill(_ text: String, color: NSColor) -> NSView {
    let pill = CardView(radius: 10)
    pill.fill = color.withAlphaComponent(0.14)
    pill.border = color.withAlphaComponent(0.22)
    pill.borderWidth = 0.5
    let label = NSTextField(labelWithString: "● " + text)
    label.font = .systemFont(ofSize: 11, weight: .semibold)
    label.textColor = color
    label.translatesAutoresizingMaskIntoConstraints = false
    pill.addSubview(label)
    NSLayoutConstraint.activate([
        label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 9),
        label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -9),
        label.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
        pill.heightAnchor.constraint(equalToConstant: 20)
    ])
    pill.setAccessibilityElement(true)
    pill.setAccessibilityLabel(text)
    return pill
}

/// Dezente Zähler-Kapsel (z. B. Anzahl Apps in Sidebar oder Abschnitten).
func countBadge(_ count: Int) -> NSView {
    let pill = CardView(radius: 8)
    pill.fill = NSColor.labelColor.withAlphaComponent(0.08)
    pill.border = .clear
    let label = NSTextField(labelWithString: "\(count)")
    label.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
    label.textColor = .secondaryLabelColor
    label.translatesAutoresizingMaskIntoConstraints = false
    pill.addSubview(label)
    NSLayoutConstraint.activate([
        label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 6),
        label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -6),
        label.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
        pill.heightAnchor.constraint(equalToConstant: 16)
    ])
    return pill
}

/// Schwebende Liquid-Glass-Statusleiste am unteren Fensterrand, solange Apps im Raum laufen.
final class RunningDockBar: NSView {
    private let onStopAll: () -> Void
    private let onSelect: (Program) -> Void

    init(runningPrograms: [Program], onSelect: @escaping (Program) -> Void, onStopAll: @escaping () -> Void) {
        self.onSelect = onSelect
        self.onStopAll = onStopAll
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let glass = GlassChromeView(cornerRadius: 20)
        addSubview(glass)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        var items: [NSView] = []
        let dot = NSTextField(labelWithString: "●")
        dot.font = .systemFont(ofSize: 10)
        dot.textColor = .systemGreen
        items.append(dot)

        let title = NSTextField(labelWithString: runningPrograms.count == 1
                                ? "\(runningPrograms[0].name) läuft"
                                : "\(runningPrograms.count) Apps laufen")
        title.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        items.append(title)

        for program in runningPrograms.prefix(4) {
            let iconBtn = NSButton(image: program.icon, target: self, action: #selector(selectApp(_:)))
            iconBtn.isBordered = false
            iconBtn.imageScaling = .scaleProportionallyUpOrDown
            iconBtn.toolTip = "\(program.name) anzeigen"
            iconBtn.setAccessibilityLabel("\(program.name) anzeigen")
            iconBtn.tag = runningPrograms.firstIndex(where: { $0.id == program.id }) ?? 0
            iconBtn.widthAnchor.constraint(equalToConstant: 22).isActive = true
            iconBtn.heightAnchor.constraint(equalToConstant: 22).isActive = true
            items.append(iconBtn)
        }
        self.programs = runningPrograms

        let stop = NSButton(title: "Alles beenden", target: self, action: #selector(stopAllPressed))
        stop.image = NSImage(systemSymbolName: "stop.fill", accessibilityDescription: nil)
        stop.imagePosition = .imageLeading
        stop.bezelStyle = .rounded
        stop.controlSize = .small
        stop.contentTintColor = .systemRed
        items.append(stop)

        let row = NSStackView(views: items)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        glass.contentContainer.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: glass.contentContainer.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: glass.contentContainer.trailingAnchor, constant: -10),
            row.topAnchor.constraint(equalTo: glass.contentContainer.topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: glass.contentContainer.bottomAnchor, constant: -8)
        ])
    }
    private var programs: [Program] = []
    required init?(coder: NSCoder) { fatalError() }

    @objc private func stopAllPressed() { onStopAll() }
    @objc private func selectApp(_ sender: NSButton) {
        guard programs.indices.contains(sender.tag) else { return }
        onSelect(programs[sender.tag])
    }
}

/// Menüpunkt, der eine Closure ausführt.
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(_ title: String, symbol: String? = nil, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }
}

/// Inhalt der Detailseite: oben beginnend, nimmt .exe/.msi per Drag & Drop an.
final class DropDocumentView: NSView {
    var onDrop: (([URL]) -> Bool)?
    /// Meldet Breitenänderungen, damit Kachelraster ihre Spaltenzahl anpassen können.
    var onWidthChange: (() -> Void)?
    private var highlighted = false { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    private var laidOutWidth: CGFloat = 0
    override func layout() {
        super.layout()
        guard frame.width != laidOutWidth else { return }
        laidOutWidth = frame.width
        onWidthChange?()
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    private func urls(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
            .filter { Library.supportedExtensions.contains($0.pathExtension.lowercased()) || D3DMetal.looksLikeToolkit($0) }
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard onDrop != nil, !urls(sender).isEmpty else { return [] }
        highlighted = true
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { highlighted = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        highlighted = false
        let dropped = urls(sender)
        if let toolkit = dropped.first(where: D3DMetal.looksLikeToolkit) { D3DMetalSetup.shared.open(toolkit); return true }
        return onDrop?(dropped) ?? false
    }
    override func draw(_ dirtyRect: NSRect) {
        guard highlighted else { return }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 16, yRadius: 16)
        path.lineWidth = 2
        path.setLineDash([6, 4], count: 2, phase: 0)
        NSColor.controlAccentColor.withAlphaComponent(0.06).setFill()
        path.fill()
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }
}
