import AppKit

// MARK: - Schrift und Farben

/// Systemschriften wie in Apples eigenen Mac-Apps: SF Pro über Textstile, SF Mono für Pfade und Protokolle,
/// gleich breite Ziffern für alles, was zählt oder sich ändert.
enum Typo {
    static func style(_ style: NSFont.TextStyle, _ weight: NSFont.Weight = .regular) -> NSFont {
        let base = NSFont.preferredFont(forTextStyle: style)
        guard weight != .regular else { return base }
        return NSFont.systemFont(ofSize: base.pointSize, weight: weight)
    }
    /// Großer Seitentitel wie in Musik, Spiele oder App Store.
    static var largeTitle: NSFont { .systemFont(ofSize: 26, weight: .bold) }
    /// Abschnittstitel auf Inhaltsseiten.
    static var sectionTitle: NSFont { .systemFont(ofSize: 17, weight: .bold) }
    static var body: NSFont { style(.body) }
    static var bodyEmphasized: NSFont { style(.body, .semibold) }
    static var caption: NSFont { style(.subheadline) }
    static var digits: NSFont { .monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .regular) }
    static var mono: NSFont { .monospacedSystemFont(ofSize: 11, weight: .regular) }
}

extension NSColor {
    /// Fläche gruppierter Listen wie in den Systemeinstellungen: hell ein Hauch Grau, dunkel ein Hauch Weiß.
    static let groupFill = NSColor(name: "VirtualGroupFill") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.055)
            : NSColor(white: 0, alpha: 0.04)
    }
    /// Hover-Fläche für Zeilen und Kacheln.
    static let rowHover = NSColor(name: "VirtualRowHover") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.07)
            : NSColor(white: 0, alpha: 0.05)
    }
    static let rowPressed = NSColor(name: "VirtualRowPressed") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.12)
            : NSColor(white: 0, alpha: 0.09)
    }
}

func textLabel(_ text: String, font: NSFont = Typo.body, color: NSColor = .labelColor, wraps: Bool = false) -> NSTextField {
    let label = wraps ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
    label.font = font
    label.textColor = color
    if !wraps { label.lineBreakMode = .byTruncatingTail }
    return label
}

func symbolView(_ name: String, pointSize: CGFloat = 13, weight: NSFont.Weight = .regular,
                color: NSColor? = nil, scale: NSImage.SymbolScale = .medium) -> NSImageView {
    let view = NSImageView()
    view.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: pointSize, weight: weight, scale: scale))
    view.contentTintColor = color
    view.setContentHuggingPriority(.required, for: .horizontal)
    view.setContentCompressionResistancePriority(.required, for: .horizontal)
    return view
}

// MARK: - Flächen

/// Hintergrund der Hauptfläche – folgt Hell und Dunkel live.
final class CanvasView: NSView {
    var color: NSColor = .windowBackgroundColor { didSet { needsDisplay = true } }

    convenience init(color: NSColor) {
        self.init(frame: .zero)
        self.color = color
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = color.cgColor
        }
    }
}

/// Echtes Liquid Glass ab macOS 26 (Tahoe), darunter das passende HUD-Material.
/// Nur für schwebende Bedienelemente – nie für Inhaltsflächen.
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
            pin(glass, to: self)
        } else {
            let blur = NSVisualEffectView()
            blur.material = .hudWindow
            blur.blendingMode = .withinWindow
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.cornerRadius = cornerRadius
            blur.layer?.cornerCurve = .continuous
            blur.layer?.masksToBounds = true
            blur.layer?.borderWidth = 0.5
            blur.layer?.borderColor = NSColor.separatorColor.cgColor
            blur.translatesAutoresizingMaskIntoConstraints = false
            addSubview(blur)
            blur.addSubview(contentContainer)
            pin(blur, to: self)
            pin(contentContainer, to: blur)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
}

func pin(_ view: NSView, to container: NSView, insets: NSEdgeInsets = NSEdgeInsetsZero) {
    view.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
        view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: insets.left),
        view.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -insets.right),
        view.topAnchor.constraint(equalTo: container.topAnchor, constant: insets.top),
        view.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -insets.bottom)
    ])
}

/// Abgerundete Fläche mit kontinuierlichen Ecken; Farben folgen Hell/Dunkel automatisch.
class CardView: NSView {
    var fill: NSColor = .groupFill { didSet { needsDisplay = true } }
    var border: NSColor = .clear { didSet { needsDisplay = true } }
    var borderWidth: CGFloat = 0.5 { didSet { needsDisplay = true } }

    init(radius: CGFloat = 12) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fill.cgColor
            layer?.borderColor = border.cgColor
        }
        layer?.borderWidth = border == .clear ? 0 : borderWidth
    }
}

/// Feine Trennlinie wie in den Systemeinstellungen.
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
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.separatorColor.cgColor
        }
    }
}

/// Gruppierte Liste wie in den Systemeinstellungen: eine Fläche, Zeilen mit eingerückten Trennlinien.
final class GroupedList: CardView {
    private let stack = NSStackView()

    init(rows: [NSView], separatorInset: CGFloat = 12) {
        super.init(radius: 12)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        addSubview(stack)
        pin(stack, to: self, insets: NSEdgeInsets(top: 4, left: 0, bottom: 4, right: 0))
        for (index, row) in rows.enumerated() {
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            guard index < rows.count - 1 else { continue }
            let wrap = NSView()
            wrap.translatesAutoresizingMaskIntoConstraints = false
            let line = HairlineView()
            wrap.addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: separatorInset),
                line.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -12),
                line.topAnchor.constraint(equalTo: wrap.topAnchor),
                line.bottomAnchor.constraint(equalTo: wrap.bottomAnchor)
            ])
            stack.addArrangedSubview(wrap)
            wrap.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// Zeile einer gruppierten Liste: Titel, optional Beschreibung, Bedienelement rechts.
func formRow(title: String, subtitle: String? = nil, value: NSView? = nil, control: NSView? = nil) -> NSView {
    let name = textLabel(title)
    var texts: [NSView] = [name]
    if let subtitle {
        let detail = textLabel(subtitle, font: Typo.caption, color: .secondaryLabelColor, wraps: true)
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        texts.append(detail)
    }
    let textStack = NSStackView(views: texts)
    textStack.orientation = .vertical
    textStack.alignment = .leading
    textStack.spacing = 2
    textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
    textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    var views: [NSView] = [textStack]
    if let value {
        value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        views.append(value)
    }
    if let control {
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        views.append(control)
    }
    let row = NSStackView(views: views)
    row.orientation = .horizontal
    row.distribution = .fill
    row.alignment = .centerY
    row.spacing = 12
    let container = NSView()
    container.addSubview(row)
    pin(row, to: container, insets: NSEdgeInsets(top: 9, left: 12, bottom: 9, right: 12))
    container.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
    return container
}

// MARK: - Status

/// Zustand als farbiger Punkt plus Text – wie in Systemeinstellungen und Aktivitätsanzeige.
func statusLine(_ text: String, color: NSColor, extras: [String] = []) -> NSView {
    let dot = symbolView("circle.fill", pointSize: 7, color: color)
    let label = textLabel(text, font: Typo.style(.subheadline, .medium), color: .secondaryLabelColor)
    var views: [NSView] = [dot, label]
    for extra in extras {
        views.append(textLabel("·", font: Typo.caption, color: .tertiaryLabelColor))
        views.append(textLabel(extra, font: Typo.digits, color: .secondaryLabelColor))
    }
    let stack = NSStackView(views: views)
    stack.spacing = 5
    stack.setCustomSpacing(6, after: dot)
    stack.alignment = .centerY
    stack.setAccessibilityElement(true)
    stack.setAccessibilityRole(.staticText)
    stack.setAccessibilityLabel(([text] + extras).joined(separator: ", "))
    return stack
}

// MARK: - Knöpfe

/// Hauptaktion einer Seite: Kapsel in Akzentfarbe (ab macOS 26 die neue Kapselform).
func prominentButton(_ title: String, symbol: String? = nil, target: AnyObject?, action: Selector?) -> NSButton {
    let button = NSButton(title: title, target: target, action: action)
    button.bezelStyle = .push
    button.controlSize = .large
    button.keyEquivalent = ""
    button.bezelColor = .controlAccentColor
    if let symbol {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        button.imagePosition = .imageLeading
    }
    if #available(macOS 26.0, *) { button.borderShape = .capsule }
    button.setContentCompressionResistancePriority(.required, for: .horizontal)
    return button
}

/// Nebenaktion als graue Kapsel.
func capsuleButton(_ title: String, target: AnyObject?, action: Selector?, size: NSControl.ControlSize = .regular) -> NSButton {
    let button = NSButton(title: title, target: target, action: action)
    button.bezelStyle = .push
    button.controlSize = size
    if #available(macOS 26.0, *) { button.borderShape = .capsule }
    button.setContentCompressionResistancePriority(.required, for: .horizontal)
    return button
}

/// Runder „…“-Knopf mit Aufklappmenü.
func ellipsisMenuButton(size: NSControl.ControlSize = .large) -> NSPopUpButton {
    let more = NSPopUpButton(frame: .zero, pullsDown: true)
    more.bezelStyle = .push
    more.controlSize = size
    (more.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
    more.addItem(withTitle: "")
    more.item(at: 0)?.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "Weitere Aktionen")?
        .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
    more.toolTip = "Weitere Aktionen"
    more.setAccessibilityLabel("Weitere Aktionen")
    if #available(macOS 26.0, *) { more.borderShape = .circle }
    more.menu?.autoenablesItems = false
    return more
}

// MARK: - Kacheln und Zeilen

/// Anklickbare Fläche mit dezentem Hover- und Druckzustand wie Zeilen im Finder.
class TileButton: CardView {
    var onClick: (() -> Void)?
    var isEnabled = true {
        didSet { alphaValue = isEnabled ? 1 : 0.45; setAccessibilityEnabled(isEnabled); updateState() }
    }
    private var hovering = false
    private var pressed = false
    private var tracking: NSTrackingArea?

    override init(radius: CGFloat = 10) {
        super.init(radius: radius)
        fill = .clear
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
        fill = !isEnabled ? .clear : (pressed ? .rowPressed : (hovering ? .rowHover : .clear))
    }
}

/// Zeile in der Werkzeugliste: Symbol in Akzentfarbe, Titel, grauer Hinweis rechts.
final class ToolRowButton: TileButton {
    init(title: String, subtitle: String, symbol: String, action: @escaping () -> Void) {
        super.init(radius: 8)
        onClick = action
        setAccessibilityLabel(title)
        setAccessibilityHelp(subtitle)
        toolTip = subtitle

        let icon = symbolView(symbol, pointSize: 14, color: .controlAccentColor)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
        icon.imageAlignment = .alignCenter
        let name = textLabel(title)
        name.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let hint = textLabel(subtitle, font: Typo.caption, color: .secondaryLabelColor)
        hint.alignment = .right
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hint.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [icon, name, hint])
        row.orientation = .horizontal
        row.distribution = .fill
        row.spacing = 10
        row.alignment = .centerY
        addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 34)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// App-Zeile wie im App Store: echtes Windows-Symbol, Name, Zustand, Kapsel „Starten“/„Beenden“.
final class AppTile: TileButton {
    private let toggle: () -> Void

    init(program: Program, running: Bool, preparing: Bool = false, showsSeparator: Bool = true,
         onOpen: @escaping () -> Void, onToggle: @escaping () -> Void, menu: NSMenu) {
        toggle = onToggle
        super.init(radius: 10)
        onClick = onOpen
        self.menu = menu
        setAccessibilityLabel(program.name)
        toolTip = program.path

        let icon = NSImageView()
        icon.image = program.icon
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false

        let name = textLabel(program.name, font: Typo.bodyEmphasized)
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // Unterzeile nur, wenn es einen Zustand gibt – sonst steht der Name allein, wie in Apples Mediatheken.
        var state: (String, NSColor)?
        if preparing { state = ("Wird vorbereitet…", .systemOrange) }
        else if running { state = ("Läuft", .systemGreen) }
        else if !program.exists { state = ("Datei nicht gefunden", .systemOrange) }
        else if program.stayActive == true { state = ("Läuft im Hintergrund weiter", .secondaryLabelColor) }
        var lines: [NSView] = [name]
        if let state {
            let status = textLabel(state.0, font: Typo.caption, color: state.1)
            status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            lines.append(status)
        }
        setAccessibilityHelp(running ? "Läuft. Details öffnen" : "Details öffnen")

        let text = NSStackView(views: lines)
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let button = capsuleButton(running ? "Beenden" : "Starten", target: self, action: #selector(togglePressed), size: .small)
        button.setTitle(running ? "Beenden" : "Starten", color: running ? .labelColor : .controlAccentColor,
                        font: .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold))
        button.isEnabled = (running || program.exists) && !preparing
        button.setAccessibilityLabel("\(program.name) \(running ? "beenden" : "starten")")

        let row = NSStackView(views: [icon, text, button])
        row.distribution = .fill
        row.spacing = 12
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 44),
            icon.heightAnchor.constraint(equalToConstant: 44),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 66)
        ])
        if showsSeparator {
            let line = HairlineView()
            addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: text.leadingAnchor),
                line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
                line.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func togglePressed() { toggle() }
}

/// Hinweiszeile für Zustände wie „Engine fehlt“ oder „Wird eingerichtet“: Symbol, Text, Aktion rechts.
func noticeView(symbol: String, tint: NSColor, title: String, text: String, trailing: NSView?) -> NSView {
    let card = CardView(radius: 12)
    let icon = symbolView(symbol, pointSize: 20, color: tint)
    icon.translatesAutoresizingMaskIntoConstraints = false
    icon.widthAnchor.constraint(equalToConstant: 28).isActive = true
    let heading = textLabel(title, font: Typo.bodyEmphasized)
    let detail = textLabel(text, font: Typo.caption, color: .secondaryLabelColor, wraps: true)
    detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let texts = NSStackView(views: [heading, detail])
    texts.orientation = .vertical
    texts.alignment = .leading
    texts.spacing = 2
    texts.setContentHuggingPriority(.defaultLow, for: .horizontal)
    var views: [NSView] = [icon, texts]
    if let trailing {
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        views.append(trailing)
    }
    let row = NSStackView(views: views)
    row.distribution = .fill
    row.spacing = 12
    row.alignment = .centerY
    card.addSubview(row)
    pin(row, to: card, insets: NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))
    return card
}

/// Leerer Zustand wie ContentUnavailableView: großes graues Symbol, Titel, Erklärung, Aktionen.
func emptyStateView(symbol: String, title: String, text: String?, actions: [NSView]) -> NSView {
    let icon = symbolView(symbol, pointSize: 38, weight: .light, color: .tertiaryLabelColor)
    let heading = textLabel(title, font: .systemFont(ofSize: 17, weight: .semibold))
    var views: [NSView] = [icon, heading]
    if let text {
        let detail = textLabel(text, font: Typo.body, color: .secondaryLabelColor, wraps: true)
        detail.alignment = .center
        detail.widthAnchor.constraint(lessThanOrEqualToConstant: 380).isActive = true
        views.append(detail)
    }
    if !actions.isEmpty {
        let buttons = NSStackView(views: actions)
        buttons.spacing = 10
        views.append(buttons)
    }
    let stack = NSStackView(views: views)
    stack.orientation = .vertical
    stack.alignment = .centerX
    stack.spacing = 6
    stack.setCustomSpacing(12, after: icon)
    if let last = views.dropLast().last, !actions.isEmpty { stack.setCustomSpacing(16, after: last) }
    let container = NSView()
    container.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(stack)
    stack.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
        stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
        stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 36),
        stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -36),
        stack.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -40)
    ])
    return container
}

// MARK: - Schwebende Leiste

/// Schwebende Liquid-Glass-Leiste am unteren Fensterrand, solange Apps im Raum laufen.
final class RunningDockBar: NSView {
    private let onStopAll: () -> Void
    private let onSelect: (Program) -> Void
    private var programs: [Program] = []

    init(runningPrograms: [Program], onSelect: @escaping (Program) -> Void, onStopAll: @escaping () -> Void) {
        self.onSelect = onSelect
        self.onStopAll = onStopAll
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        programs = runningPrograms

        let glass = GlassChromeView(cornerRadius: 23)
        addSubview(glass)
        pin(glass, to: self)

        var items: [NSView] = []
        for (index, program) in runningPrograms.prefix(5).enumerated() {
            let iconButton = NSButton(image: program.icon, target: self, action: #selector(selectApp(_:)))
            iconButton.isBordered = false
            iconButton.imageScaling = .scaleProportionallyUpOrDown
            iconButton.toolTip = "\(program.name) anzeigen"
            iconButton.setAccessibilityLabel("\(program.name) anzeigen")
            iconButton.tag = index
            iconButton.widthAnchor.constraint(equalToConstant: 24).isActive = true
            iconButton.heightAnchor.constraint(equalToConstant: 24).isActive = true
            items.append(iconButton)
        }

        let title = textLabel(runningPrograms.count == 1 ? "\(runningPrograms[0].name) läuft" : "\(runningPrograms.count) Apps laufen",
                              font: .monospacedDigitSystemFont(ofSize: 13, weight: .medium))
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        items.append(title)

        let stop = NSButton(title: "Alle beenden", target: self, action: #selector(stopAllPressed))
        stop.image = NSImage(systemSymbolName: "stop.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .bold))
        stop.imagePosition = .imageLeading
        stop.bezelStyle = .push
        stop.controlSize = .regular
        if #available(macOS 26.0, *) { stop.borderShape = .capsule }
        stop.contentTintColor = .systemRed
        stop.setContentCompressionResistancePriority(.required, for: .horizontal)
        items.append(stop)

        let row = NSStackView(views: items)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.setCustomSpacing(10, after: title)
        if let lastIcon = items.dropLast(2).last { row.setCustomSpacing(10, after: lastIcon) }
        glass.contentContainer.addSubview(row)
        pin(row, to: glass.contentContainer, insets: NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 8))
        heightAnchor.constraint(equalToConstant: 46).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func stopAllPressed() { onStopAll() }
    @objc private func selectApp(_ sender: NSButton) {
        guard programs.indices.contains(sender.tag) else { return }
        onSelect(programs[sender.tag])
    }
}

// MARK: - Menüs und Drag & Drop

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
        // Wie der Finder beim Ablegen: Akzentrahmen, leicht hinterlegt.
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 12, yRadius: 12)
        path.lineWidth = 3
        NSColor.controlAccentColor.withAlphaComponent(0.06).setFill()
        path.fill()
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }
}

extension NSButton {
    /// Farbiger, zentrierter Knopftext wie „Öffnen“ im App Store (contentTintColor wirkt auf Kapseln nicht).
    func setTitle(_ text: String, color: NSColor, font: NSFont) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        attributedTitle = NSAttributedString(string: text, attributes: [.foregroundColor: color, .font: font, .paragraphStyle: paragraph])
    }
}

extension NSLayoutConstraint {
    func withPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
