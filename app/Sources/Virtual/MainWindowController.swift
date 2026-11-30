import AppKit
import UniformTypeIdentifiers

/// Abschnittskopf der Seitenleiste („Räume“), wie „Favoriten“ im Finder.
private final class SidebarHeader: NSObject {
    let title: String
    init(_ title: String) { self.title = title }
}

/// Seitenleiste mit Räumen und Apps, Inhaltsseiten im Stil von Spiele/App Store,
/// Liquid Glass nur auf der schwebenden Steuerleiste.
final class MainWindowController: NSWindowController, NSOutlineViewDataSource, NSOutlineViewDelegate,
                                  NSToolbarDelegate, NSMenuDelegate, NSWindowDelegate, NSSearchFieldDelegate {
    private let split = NSSplitViewController()
    private let outline = NSOutlineView()
    private let roomsHeader = SidebarHeader("Räume")
    private let detail = NSStackView()
    private let contentScroll = NSScrollView()
    private let contentRoot = CanvasView(color: .controlBackgroundColor)
    private let banner = NSTextField(wrappingLabelWithString: "")
    private var bannerCard: CardView?
    private var runningDock: RunningDockBar?
    private weak var backToolbarItem: NSToolbarItem?
    private var importController: ProgramImportWindowController?
    private var selected: AnyObject?
    private var searchQuery = ""
    private var announcedRoomID: UUID?
    private var observers: [NSObjectProtocol] = []
    private var setupLogs: [UUID: String] = [:]
    private var setupProgressViews: [(roomID: UUID, label: NSTextField, bar: NSProgressIndicator, includeStep: Bool)] = []
    /// Exitstatus der letzten Einrichtung bzw. .NET-Installation je Raum.
    private var setupResults: [UUID: Int32] = [:]
    private var programLogs: [UUID: String] = [:]
    private var visibleLog: NSTextView?
    /// Spalten der Kachelraster beim letzten Aufbau; ändert sich die Fensterbreite, wird neu aufgebaut.
    private var renderedColumns = 0
    private var contentWidth: CGFloat { contentScroll.documentView?.frame.width ?? 0 }
    private var columns: Int {
        let w = contentWidth
        if w >= 980 { return 4 }
        if w >= 640 { return 3 }
        if w >= 400 { return 2 }
        return 1
    }
    private var room: Room { (selected as? Program)?.room ?? (selected as? Room) ?? RoomStore.shared.defaultRoom }
    private var program: Program? { selected as? Program }
    private static let addItem = NSToolbarItem.Identifier("add")
    private static let backItem = NSToolbarItem.Identifier("back")
    private static let searchItem = NSToolbarItem.Identifier("search")
    private static let settingsItem = NSToolbarItem.Identifier("settings")
    private static let margin: CGFloat = 28

    convenience init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 740),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Virtual"
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: 820, height: 540)
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        self.init(window: window)
        window.delegate = self
        build()
        // Für Prüf-Screenshots: VIRTUAL_SIDEBAR=hidden startet mit eingeklappter Seitenleiste.
        if ProcessInfo.processInfo.environment["VIRTUAL_SIDEBAR"] == "hidden" { split.splitViewItems.first?.isCollapsed = true }
        observe()
        selectRoom(RoomStore.shared.defaultRoom)
        if !window.setFrameUsingName("Virtual.main") {
            window.setContentSize(NSSize(width: 1080, height: 740))
            window.center()
        }
        window.setFrameAutosaveName("Virtual.main")
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func canTerminate() -> Bool {
        guard importController?.isImporting == true else { return true }
        importController?.window?.makeKeyAndOrderFront(nil)
        NSSound.beep()
        return false
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard canTerminate() else { return false }
        DispatchQueue.main.async { NSApp.terminate(nil) }
        return false
    }

    private func build() {
        guard let window else { return }
        let sidebar = NSViewController()
        let sidebarScroll = NSScrollView()
        sidebarScroll.hasVerticalScroller = true
        sidebarScroll.autohidesScrollers = true
        sidebarScroll.drawsBackground = false
        sidebar.view = sidebarScroll
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.rowSizeStyle = .default
        outline.floatsGroupRows = false
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(launchSelected)
        outline.autoresizingMask = [.width, .height]
        outline.setAccessibilityLabel("Räume und Programme")
        outline.registerForDraggedTypes([.fileURL])
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu
        sidebarScroll.documentView = outline
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 220
        sidebarItem.maximumThickness = 340
        split.addSplitViewItem(sidebarItem)

        let content = NSViewController()
        content.view = contentRoot
        let scroll = contentScroll
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let document = DropDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.onDrop = { [weak self] urls in
            guard let self, self.program == nil else { return false }
            let added = urls.compactMap { Library.shared.add(url: $0, to: self.room) }
            if let first = added.first { self.selectProgram(first) }
            return !added.isEmpty
        }
        document.onWidthChange = { [weak self] in
            guard let self, self.program == nil, self.renderedColumns != 0, self.columns != self.renderedColumns else { return }
            DispatchQueue.main.async { if self.program == nil, self.columns != self.renderedColumns { self.render() } }
        }
        scroll.documentView = document
        detail.orientation = .vertical
        detail.alignment = .leading
        detail.spacing = 12
        detail.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(detail)

        // Hinweis auf neu gefundene Apps: ruhige Zeile über dem Inhalt, schließbar.
        let bannerBox = CardView(radius: 10)
        banner.font = Typo.body
        banner.textColor = .labelColor
        banner.setAccessibilityIdentifier("discoveryBanner")
        banner.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let bannerIcon = symbolView("app.badge", pointSize: 15, color: .controlAccentColor)
        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Hinweis schließen")!,
                             target: self, action: #selector(hideBanner))
        close.isBordered = false
        close.contentTintColor = .secondaryLabelColor
        close.setContentHuggingPriority(.required, for: .horizontal)
        let bannerRow = NSStackView(views: [bannerIcon, banner, close])
        bannerRow.spacing = 10
        bannerRow.alignment = .centerY
        bannerBox.addSubview(bannerRow)
        pin(bannerRow, to: bannerBox, insets: NSEdgeInsets(top: 9, left: 12, bottom: 9, right: 10))
        bannerBox.isHidden = true
        bannerCard = bannerBox

        let layout = NSStackView(views: [bannerBox, scroll])
        layout.orientation = .vertical
        layout.alignment = .leading
        layout.spacing = 8
        layout.translatesAutoresizingMaskIntoConstraints = false
        contentRoot.addSubview(layout)
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalTo: layout.widthAnchor),
            bannerBox.leadingAnchor.constraint(equalTo: layout.leadingAnchor, constant: Self.margin),
            bannerBox.trailingAnchor.constraint(equalTo: layout.trailingAnchor, constant: -Self.margin),
            layout.leadingAnchor.constraint(equalTo: contentRoot.safeAreaLayoutGuide.leadingAnchor),
            layout.trailingAnchor.constraint(equalTo: contentRoot.safeAreaLayoutGuide.trailingAnchor),
            layout.topAnchor.constraint(equalTo: contentRoot.safeAreaLayoutGuide.topAnchor, constant: 6),
            layout.bottomAnchor.constraint(equalTo: contentRoot.bottomAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            detail.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: Self.margin),
            detail.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -Self.margin),
            detail.topAnchor.constraint(equalTo: document.topAnchor, constant: 10),
            detail.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -84)
        ])
        let contentItem = NSSplitViewItem(viewController: content)
        // Tahoe: Seitenleiste schwebt als Glas über dem Inhalt, der Inhalt läuft darunter weiter.
        if #available(macOS 26.0, *) { contentItem.automaticallyAdjustsSafeAreaInsets = true }
        split.addSplitViewItem(contentItem)
        window.contentViewController = split
        let toolbar = NSToolbar(identifier: "Virtual.main")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        outline.reloadData()
        outline.expandItem(nil, expandChildren: true)
    }

    @objc private func hideBanner() { bannerCard?.isHidden = true }

    // MARK: Sidebar (NSOutlineView)

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return 1 }
        if item is SidebarHeader { return RoomStore.shared.rooms.count }
        if let room = item as? Room { return Library.shared.programs(in: room).count }
        return 0
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if item == nil { return roomsHeader }
        if let room = item as? Room { return Library.shared.programs(in: room)[index] }
        return RoomStore.shared.rooms[index]
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { item is Room || item is SidebarHeader }
    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is SidebarHeader }
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { !(item is SidebarHeader) }
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let cell = NSTableCellView()
        if let header = item as? SidebarHeader {
            let title = NSTextField(labelWithString: header.title)
            title.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(title)
            cell.textField = title
            NSLayoutConstraint.activate([
                title.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                title.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
            return cell
        }
        let image = NSImageView()
        image.translatesAutoresizingMaskIntoConstraints = false
        image.imageScaling = .scaleProportionallyUpOrDown
        let title = NSTextField(labelWithString: (item as? Room)?.name ?? (item as? Program)?.name ?? "")
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.translatesAutoresizingMaskIntoConstraints = false

        var trailingViews: [NSView] = []
        var running = false
        if let room = item as? Room {
            // Vorlagensymbol: die Seitenleiste färbt es selbst in der Akzentfarbe.
            image.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: "Raum")
            title.toolTip = room.prefixPath
            running = Launcher.shared.hasRunning(in: room)
            let count = Library.shared.programs(in: room).count
            if count > 0 {
                let label = textLabel("\(count)", font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular), color: .secondaryLabelColor)
                label.setAccessibilityLabel("\(count) Apps")
                trailingViews.append(label)
            }
        } else if let program = item as? Program {
            image.image = program.icon
            title.toolTip = program.path
            running = Launcher.shared.isRunning(program)
        }
        if running {
            let dot = symbolView("circle.fill", pointSize: 6, color: .systemGreen)
            dot.setAccessibilityElement(true)
            dot.setAccessibilityLabel("Läuft")
            trailingViews.insert(dot, at: 0)
        }
        cell.addSubview(image)
        cell.addSubview(title)
        cell.imageView = image
        cell.textField = title

        let trailing = NSStackView(views: trailingViews)
        trailing.orientation = .horizontal
        trailing.spacing = 6
        trailing.alignment = .centerY
        trailing.translatesAutoresizingMaskIntoConstraints = false
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        cell.addSubview(trailing)

        let iconSize: CGFloat = item is Room ? 16 : 18
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: iconSize),
            image.heightAnchor.constraint(equalToConstant: iconSize),
            title.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 7),
            title.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -6),
            trailing.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            trailing.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }
    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard outline.selectedRow >= 0, let item = outline.item(atRow: outline.selectedRow), !(item is SidebarHeader) else { return }
        selected = item as AnyObject
        render()
    }
    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard let room = item as? Room, !dropURLs(info).isEmpty else { return [] }
        outline.setDropItem(room, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return .copy
    }
    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let room = item as? Room else { return false }
        let added = dropURLs(info).compactMap { Library.shared.add(url: $0, to: room) }
        if let first = added.first { selectProgram(first) }
        return !added.isEmpty
    }
    private func dropURLs(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
            .filter { Library.supportedExtensions.contains($0.pathExtension.lowercased()) }
    }

    func selectRoom(_ room: Room) { select(room) }
    func selectProgram(_ program: Program) { outline.expandItem(program.room); select(program) }
    private func select(_ item: AnyObject) {
        selected = item
        let row = outline.row(forItem: item)
        if row >= 0 { outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false); outline.scrollRowToVisible(row) }
        render()
    }
    private func reload() {
        let old = selected
        outline.reloadData()
        outline.expandItem(nil, expandChildren: true)
        if let p = old as? Program, Library.shared.programs.contains(where: { $0.id == p.id }) { selectProgram(p) }
        else if let r = old as? Room, RoomStore.shared.rooms.contains(where: { $0.id == r.id }) { selectRoom(r) }
        else { selectRoom(RoomStore.shared.defaultRoom) }
    }

    // MARK: Suche in der Toolbar

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField else { return }
        searchQuery = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if program == nil { render() }
    }

    // MARK: Layout-Helfer

    private func add(_ view: NSView) {
        detail.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: detail.widthAnchor).isActive = true
    }
    private func spacer(_ height: CGFloat) {
        guard let last = detail.arrangedSubviews.last else { return }
        detail.setCustomSpacing(height, after: last)
    }
    private func render() {
        if let id = announcedRoomID, room.id != id { bannerCard?.isHidden = true }
        visibleLog = nil
        setupProgressViews.removeAll()
        detail.arrangedSubviews.forEach { detail.removeArrangedSubview($0); $0.removeFromSuperview() }
        if let program { renderProgram(program) } else { renderRoom(room) }
        backToolbarItem?.isEnabled = program != nil
        updateRunningDock()
    }

    private func updateRunningDock() {
        runningDock?.removeFromSuperview()
        runningDock = nil
        guard program == nil else { return }
        let runningPrograms = Library.shared.programs(in: room).filter { Launcher.shared.isRunning($0) }
        guard !runningPrograms.isEmpty else { return }
        let dock = RunningDockBar(
            runningPrograms: runningPrograms,
            onSelect: { [weak self] program in self?.selectProgram(program) },
            onStopAll: { [weak self] in self?.stopRoom() }
        )
        contentRoot.addSubview(dock)
        NSLayoutConstraint.activate([
            dock.centerXAnchor.constraint(equalTo: contentRoot.safeAreaLayoutGuide.centerXAnchor),
            dock.bottomAnchor.constraint(equalTo: contentRoot.bottomAnchor, constant: -20),
            dock.widthAnchor.constraint(lessThanOrEqualTo: contentRoot.safeAreaLayoutGuide.widthAnchor, constant: -48)
        ])
        runningDock = dock
    }

    private static func progressSummary(percent: Int, step: String?) -> String {
        if let step, !step.isEmpty { return "\(percent) % · \(step)" }
        return "\(percent) %"
    }

    /// Abschnittstitel mit optionalem Zusatz rechts (z. B. Filter oder „Im Editor öffnen“).
    private func section(_ title: String, trailing: NSView? = nil) {
        spacer(30)
        let heading = textLabel(title, font: Typo.sectionTitle)
        heading.setAccessibilityRole(.staticText)
        var views: [NSView] = [heading]
        if let trailing {
            let gap = NSView()
            gap.setContentHuggingPriority(.init(1), for: .horizontal)
            views += [gap, trailing]
        }
        let header = NSStackView(views: views)
        header.distribution = .fill
        header.spacing = 8
        header.alignment = .firstBaseline
        add(header)
        spacer(10)
    }

    private func grid(_ items: [NSView], columns: Int? = nil, rowSpacing: CGFloat = 0, columnSpacing: CGFloat = 16) {
        let count = max(1, columns ?? self.columns)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = rowSpacing
        stack.alignment = .leading
        for start in stride(from: 0, to: items.count, by: count) {
            let line = NSStackView()
            line.orientation = .horizontal
            line.distribution = .fillEqually
            line.alignment = .top
            line.spacing = columnSpacing
            let slice = Array(items[start..<min(start + count, items.count)])
            slice.forEach { line.addArrangedSubview($0) }
            for _ in slice.count..<count { line.addArrangedSubview(NSView()) }
            stack.addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        add(stack)
    }

    /// Seitenkopf: großer Titel, Statuszeile, Aktionen rechts – ohne Karte, wie in Apples Mediatheken.
    private func pageHeader(leading: NSView?, title: String, status: NSView, actions: [NSView], below: NSView? = nil) {
        let titleLabel = textLabel(title, font: Typo.largeTitle)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setAccessibilityRole(.staticText)
        let titles = NSStackView(views: [titleLabel, status])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 4
        titles.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titles.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var views: [NSView] = []
        if let leading { views.append(leading) }
        views.append(titles)
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        views.append(gap)
        views += actions
        let row = NSStackView(views: views)
        row.distribution = .fill
        row.spacing = 10
        row.alignment = .centerY
        if let leading { row.setCustomSpacing(16, after: leading) }
        row.setCustomSpacing(16, after: titles)
        add(row)
        if let below {
            spacer(14)
            add(below)
        }
    }

    // MARK: Raum-Ansicht

    private func renderRoom(_ room: Room) {
        renderedColumns = columns
        let allPrograms = Library.shared.programs(in: room)
        let programs: [Program]
        if searchQuery.isEmpty {
            programs = allPrograms
        } else {
            programs = allPrograms.filter { $0.name.localizedCaseInsensitiveContains(searchQuery) }
        }
        let settingUp = PrefixSetup.current(in: room) != nil
        let busy = Launcher.shared.hasRunning(in: room)
        let runningApps = allPrograms.filter { Launcher.shared.isRunning($0) }.count
        let runtime = Settings.shared.runtimeIsInstalled
        let updateState = runtime ? PrefixSetup.updateState(for: room) : .ready
        let usable = !settingUp && runtime

        let state: (String, NSColor)
        if !runtime {
            state = EngineSetup.shared.isInstalling ? ("Engine wird geladen…", .systemOrange) : ("Engine fehlt", .systemRed)
        } else if settingUp {
            state = ("Wird eingerichtet…", .systemOrange)
        } else if updateState != .ready {
            state = ("Wird aktualisiert", .systemOrange)
        } else if busy {
            state = (runningApps > 1 ? "\(runningApps) Apps laufen" : "Läuft", .systemGreen)
        } else {
            state = ("Bereit", .systemGreen)
        }
        let appWord = allPrograms.count == 1 ? "App" : "Apps"
        let status = statusLine(state.0, color: state.1, extras: ["\(allPrograms.count) \(appWord)"])

        let install = prominentButton("Installieren…", target: self, action: #selector(installProgram))
        install.toolTip = "Installationsprogramm (.exe oder .msi) in diesem Raum ausführen"
        install.isEnabled = runtime && !settingUp

        // Live-Fortschritt der Raum-Aktualisierung direkt unter dem Titel, wie bei Softwareupdate.
        var progressRow: NSView?
        if runtime, updateState != .ready {
            let bar = NSProgressIndicator()
            bar.style = .bar
            bar.controlSize = .small
            bar.minValue = 0
            bar.maxValue = 100
            bar.setAccessibilityLabel("Fortschritt der Aktualisierung")
            let statusText = textLabel("", font: Typo.digits, color: .secondaryLabelColor)
            switch updateState {
            case .running(let percent, let step):
                bar.isIndeterminate = false
                bar.doubleValue = Double(percent)
                statusText.stringValue = Self.progressSummary(percent: percent, step: step)
                setupProgressViews.append((room.id, statusText, bar, true))
            case .preparingGamesEngine:
                bar.isIndeterminate = true
                bar.startAnimation(nil)
                statusText.stringValue = "Spiele-Engine wird vorbereitet…"
            case .waitingForApps:
                bar.isIndeterminate = true
                bar.startAnimation(nil)
                statusText.stringValue = "Wartet, bis laufende Apps beendet sind…"
            case .pending:
                bar.isIndeterminate = true
                bar.startAnimation(nil)
                statusText.stringValue = "Aktualisierung wird gestartet…"
            case .ready:
                break
            }
            let stack = NSStackView(views: [bar, statusText])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 6
            bar.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 460).isActive = true
            let wrap = NSView()
            wrap.addSubview(stack)
            stack.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
                stack.topAnchor.constraint(equalTo: wrap.topAnchor),
                stack.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
                stack.trailingAnchor.constraint(lessThanOrEqualTo: wrap.trailingAnchor),
                stack.widthAnchor.constraint(equalTo: wrap.widthAnchor).withPriority(.defaultHigh)
            ])
            progressRow = wrap
        }
        pageHeader(leading: nil, title: room.name, status: status, actions: [install, moreMenu(for: room)], below: progressRow)

        if !runtime { spacer(20); renderEngine() }
        else if !settingUp && setupLogs[room.id] != nil { spacer(20); renderSetup(room, running: false) }

        // Apps des Raums – im Mittelpunkt
        var filter: NSView?
        if !searchQuery.isEmpty {
            filter = textLabel("Gefiltert nach „\(searchQuery)“", font: Typo.caption, color: .secondaryLabelColor)
        }
        section("Apps", trailing: filter)
        if allPrograms.isEmpty {
            renderEmptyApps(usable: usable)
        } else if programs.isEmpty {
            renderNoSearchMatches()
        } else {
            let perRow = columns
            let lastRowStart = ((programs.count - 1) / perRow) * perRow
            grid(programs.enumerated().map { appTile($1, showsSeparator: $0 < lastRowStart) }, columns: perRow)
        }

        // Windows-Werkzeuge: kompakt, zwei gruppierte Listen
        section("Windows-Werkzeuge")
        typealias Tool = (String, String, String, () -> Void)
        let files: [Tool] = [
            ("Explorer", "Dateien im Raum", "folder", { [weak self] in self?.runTool(["explorer"], room: room, title: "Explorer") }),
            ("C: im Finder", "Laufwerk auf dem Mac öffnen", "externaldrive", { [weak self] in
                PrefixSetup.prepare(room) { error in
                    if let error { self?.showError(error.localizedDescription) }
                    else { NSWorkspace.shared.open(room.driveC) }
                }
            }),
            ("Apps suchen", "Startmenü neu einlesen", "arrow.clockwise", { AppScanner.refresh(room) }),
            ("Zertifikat importieren…", "Stammzertifikat", "checkmark.seal", { [weak self] in self?.importCertificate(into: room) })
        ]
        let system: [Tool] = [
            ("Eingabeaufforderung", "cmd", "terminal", { [weak self] in self?.runTool(["start", "cmd"], room: room, title: "Eingabeaufforderung") }),
            ("Task-Manager", "Prozesse verwalten", "list.bullet.rectangle", { [weak self] in self?.runTool(["taskmgr"], room: room, title: "Task-Manager") }),
        ]
        let groups = [("Dateien", files), ("System", system)].map { groupTitle, tools -> NSView in
            let rows = tools.map { tool -> NSView in
                let row = ToolRowButton(title: tool.0, subtitle: tool.1, symbol: tool.2, action: tool.3)
                row.isEnabled = usable
                let wrap = NSView()
                wrap.addSubview(row)
                pin(row, to: wrap, insets: NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4))
                return wrap
            }
            let list = GroupedList(rows: rows, separatorInset: 44)
            let heading = textLabel(groupTitle, font: Typo.style(.subheadline, .semibold), color: .secondaryLabelColor)
            let wrapper = NSStackView(views: [heading, list])
            wrapper.orientation = .vertical
            wrapper.alignment = .leading
            wrapper.spacing = 6
            list.widthAnchor.constraint(equalTo: wrapper.widthAnchor).isActive = true
            return wrapper
        }
        grid(groups, columns: contentWidth >= 600 ? 2 : 1, rowSpacing: 16, columnSpacing: 20)
    }

    private func moreMenu(for room: Room) -> NSView {
        let more = ellipsisMenuButton()
        guard let menu = more.menu else { return more }
        let existing = ActionMenuItem("Vorhandene .exe hinzufügen…", symbol: "plus.app") { [weak self] in self?.addProgram() }
        existing.isEnabled = true
        menu.addItem(existing)
        menu.addItem(ActionMenuItem("Windows-Programme importieren…", symbol: "square.and.arrow.down.on.square") { [weak self] in self?.importPrograms() })
        menu.addItem(ActionMenuItem("Neuer Raum…", symbol: "square.stack.3d.up.badge.a") { [weak self] in self?.newRoom() })
        if Launcher.shared.hasRunning(in: room) {
            menu.addItem(.separator())
            menu.addItem(ActionMenuItem("Alles in diesem Raum beenden", symbol: "stop.fill") { [weak self] in self?.stopRoom() })
        }
        if room.id != RoomStore.shared.defaultRoom.id {
            menu.addItem(.separator())
            menu.addItem(ActionMenuItem("Umbenennen…", symbol: "pencil") { [weak self] in self?.renameSelected() })
            menu.addItem(ActionMenuItem("Raum löschen…", symbol: "trash") { [weak self] in self?.deleteRoom() })
        }
        return more
    }

    /// Ohne Engine geht nichts: Release-Apps laden sie einmalig, Entwickler-Builds brauchen eine Runtime.
    private func renderEngine() {
        let loading = EngineSetup.shared.isInstalling
        let canDownload = EngineSetup.shared.canDownload
        var trailing: NSView?
        if loading {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            trailing = spinner
        } else if canDownload {
            trailing = prominentButton("Engine laden", target: self, action: #selector(loadEngine))
        }
        add(noticeView(symbol: loading ? "arrow.down.circle" : "exclamationmark.triangle.fill",
                       tint: loading ? .controlAccentColor : .systemOrange,
                       title: loading ? "Windows-Engine wird geladen…" : "Die Windows-Engine fehlt noch",
                       text: canDownload
                           ? "Virtual lädt die gemeinsame Windows-Unterstützung. Neue und bestehende Räume erhalten danach automatisch dieselbe Basis."
                           : "Keine Runtime gefunden. Bitte den Runtime-Pfad in den Einstellungen prüfen.",
                       trailing: trailing))
    }

    @objc private func loadEngine() { EngineSetup.shared.offer() }

    private func renderSetup(_ room: Room, running: Bool) {
        let dotnet = PrefixSetup.current(in: room)?.task == .dotnet48
        let failed = !running && (setupResults[room.id] ?? 0) != 0
        let done = room.isReady && !running && !failed
        let title: String
        if dotnet { title = running ? "Microsoft .NET 4.8 wird installiert…" : (failed ? ".NET-Installation fehlgeschlagen" : ".NET Framework 4.8 installiert") }
        else { title = running ? "Gemeinsame Windows-Unterstützung wird übernommen…" : (failed ? "Aktualisierung fehlgeschlagen" : "Windows-Unterstützung ist bereit") }
        let explanation = dotnet
            ? "Virtual lädt .NET 4.0 und 4.8 bei Microsoft (etwa 120 MB), ersetzt Wine Mono in diesem Raum und ergänzt die Windows-10-Teile."
            : "Virtual übernimmt automatisch dieselben Laufzeiten, Systemfunktionen und Grafik-Einstellungen wie in allen anderen Räumen. Deine Programme und Dateien bleiben erhalten."
        let text = Settings.shared.runtimeIsInstalled
            ? (failed ? "Details stehen im Protokoll unten." : explanation)
            : "Keine Runtime gefunden. Bitte den Runtime-Pfad in den Einstellungen prüfen."
        let symbol = done ? "checkmark.circle.fill" : (failed ? "exclamationmark.triangle.fill" : (dotnet ? "shippingbox" : "wrench.and.screwdriver"))
        let tint: NSColor = done ? .systemGreen : (failed ? .systemOrange : .controlAccentColor)
        var trailing: NSView
        if running {
            let percent = PrefixSetup.current(in: room)?.progress.percent ?? 0
            let value = textLabel("\(percent) %", font: .monospacedDigitSystemFont(ofSize: 12, weight: .semibold))
            value.alignment = .right
            let bar = NSProgressIndicator()
            bar.style = .bar
            bar.isIndeterminate = false
            bar.minValue = 0
            bar.maxValue = 100
            bar.doubleValue = Double(percent)
            bar.controlSize = .small
            bar.setAccessibilityLabel("Fortschritt der Windows-Vorbereitung")
            setupProgressViews.append((room.id, value, bar, false))
            let status = NSStackView(views: [value, bar])
            status.orientation = .vertical
            status.alignment = .trailing
            status.spacing = 5
            status.toolTip = "Abgeschlossene Einrichtungsschritte. Einzelne Installationen können unterschiedlich lange dauern."
            bar.widthAnchor.constraint(equalToConstant: 140).isActive = true
            trailing = status
        } else if done || (failed && room.isReady) {
            trailing = capsuleButton("Ausblenden", target: self, action: #selector(hideSetupLog))
        } else {
            let setup = prominentButton("Erneut versuchen", target: self, action: #selector(setupRoom))
            setup.controlSize = .regular
            setup.isEnabled = Settings.shared.runtimeIsInstalled
            trailing = setup
        }
        add(noticeView(symbol: symbol, tint: tint, title: title, text: text, trailing: trailing))
        if let log = setupLogs[room.id] {
            addLogCard(title: "Einrichtungsprotokoll", text: log, openAction: nil)
        }
    }

    private func renderEmptyApps(usable: Bool) {
        let install = prominentButton("Programm installieren…", target: self, action: #selector(installProgram))
        install.controlSize = .regular
        install.isEnabled = usable
        let existing = capsuleButton("Vorhandene .exe hinzufügen…", target: self, action: #selector(addProgram))
        existing.isEnabled = true
        add(emptyStateView(symbol: "square.and.arrow.down.on.square",
                           title: "Noch keine Apps in diesem Raum",
                           text: "Installiere ein Programm oder zieh eine .exe oder .msi auf dieses Fenster. Programme aus dem Startmenü erscheinen hier automatisch.",
                           actions: [install, existing]))
    }

    private func renderNoSearchMatches() {
        add(emptyStateView(symbol: "magnifyingglass", title: "Keine Treffer für „\(searchQuery)“",
                           text: "In diesem Raum heißt keine App so.", actions: []))
    }

    private func appTile(_ program: Program, showsSeparator: Bool) -> NSView {
        let running = Launcher.shared.isRunning(program)
        let preparing = Launcher.shared.isPreparing(program)
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ActionMenuItem(running ? "Beenden" : "Starten", symbol: running ? "stop.fill" : "play.fill") { [weak self] in
            if running { Launcher.shared.stop(program) } else { self?.launch(program) }
        })
        menu.addItem(ActionMenuItem("Details öffnen", symbol: "info.circle") { [weak self] in self?.selectProgram(program) })
        let stay = ActionMenuItem("Im Hintergrund weiterlaufen", symbol: "bolt.circle") { Library.shared.setStayActive(program, program.stayActive != true) }
        stay.state = program.stayActive == true ? .on : .off
        stay.isEnabled = ["exe", "lnk"].contains(program.url.pathExtension.lowercased())
        menu.addItem(stay)
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Im Finder zeigen", symbol: "folder") { NSWorkspace.shared.activateFileViewerSelecting([program.url]) })
        return AppTile(program: program, running: running, preparing: preparing, showsSeparator: showsSeparator,
                       onOpen: { [weak self] in self?.selectProgram(program) },
                       onToggle: { [weak self] in
                           if Launcher.shared.isRunning(program) { Launcher.shared.stop(program) } else { self?.launch(program) }
                       },
                       menu: menu)
    }

    // MARK: Programm-Detailansicht

    private func renderProgram(_ program: Program) {
        let running = Launcher.shared.isRunning(program)
        let preparing = Launcher.shared.isPreparing(program)

        let icon = NSImageView()
        icon.image = program.icon
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 64).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 64).isActive = true

        let state: (String, NSColor)
        if preparing { state = ("Wird vorbereitet…", .systemOrange) }
        else if running { state = ("Läuft", .systemGreen) }
        else if program.exists { state = ("Bereit", .systemGreen) }
        else { state = ("Datei nicht gefunden", .systemOrange) }
        let status = statusLine(state.0, color: state.1, extras: ["Raum \(program.room.name)"])

        let primary: NSButton
        if running {
            primary = capsuleButton("Beenden", target: self, action: #selector(stopSelected), size: .large)
        } else {
            primary = prominentButton("Starten", target: self, action: #selector(launchSelected))
            primary.isEnabled = program.exists
        }

        let more = ellipsisMenuButton()
        if let menu = more.menu {
            menu.addItem(ActionMenuItem("Im Finder zeigen", symbol: "folder") { [weak self] in self?.revealProgram() })
            let openLog = ActionMenuItem("Log-Datei öffnen", symbol: "doc.text") { [weak self] in self?.revealLog() }
            openLog.isEnabled = Launcher.shared.logURL(for: program) != nil
            menu.addItem(openLog)
            menu.addItem(ActionMenuItem("Umbenennen…", symbol: "pencil") { [weak self] in self?.renameSelected() })
            menu.addItem(.separator())
            let remove = ActionMenuItem("Aus Virtual entfernen", symbol: "trash") { [weak self] in self?.removeSelected() }
            remove.isEnabled = !running
            menu.addItem(remove)
        }
        pageHeader(leading: icon, title: program.name, status: status, actions: [primary, more])

        // Einstellungen als gruppierte Liste wie in den Systemeinstellungen
        section("Einstellungen")
        let path = textLabel(program.path, font: .monospacedSystemFont(ofSize: 11.5, weight: .regular), color: .secondaryLabelColor)
        path.lineBreakMode = .byTruncatingMiddle
        path.isSelectable = true
        path.toolTip = program.path
        path.alignment = .right
        let finder = capsuleButton("Im Finder zeigen", target: self, action: #selector(revealProgram), size: .small)

        let staySwitch = NSSwitch()
        staySwitch.target = self
        staySwitch.action = #selector(toggleStayActive(_:))
        staySwitch.state = program.stayActive == true ? .on : .off
        staySwitch.isEnabled = ["exe", "lnk"].contains(program.url.pathExtension.lowercased())
        staySwitch.setAccessibilityLabel("Im Hintergrund weiterlaufen")
        add(GroupedList(rows: [
            formRow(title: "Speicherort", value: path, control: finder),
            formRow(title: "Im Hintergrund weiterlaufen",
                    subtitle: "Das Programm merkt nicht, wenn du zu einer anderen Mac-App wechselst oder sein Fenster minimierst, und pausiert sich darum nicht. Wirkt sofort.",
                    control: staySwitch)
        ]))

        let logText = programLogs[program.id]
            ?? Launcher.shared.logURL(for: program).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            ?? "Beim Start erscheint hier die Programmausgabe."
        addLogCard(title: "Protokoll", text: logText,
                   openAction: Launcher.shared.logURL(for: program) != nil ? #selector(revealLog) : nil)
    }

    private func addLogCard(title: String, text: String, openAction: Selector?) {
        var trailing: NSView?
        if let openAction {
            trailing = capsuleButton("Im Editor öffnen", target: self, action: openAction, size: .small)
        }
        section(title, trailing: trailing)

        let card = CardView(radius: 12)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let log = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        log.drawsBackground = false
        log.isEditable = false
        log.isSelectable = true
        log.isVerticallyResizable = true
        log.isHorizontallyResizable = false
        log.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        log.textContainer?.containerSize = NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude)
        log.font = Typo.mono
        log.textColor = .labelColor
        log.autoresizingMask = [.width]
        log.textContainer?.widthTracksTextView = true
        log.textContainerInset = NSSize(width: 10, height: 10)
        log.string = text
        log.setAccessibilityLabel(title)
        scroll.documentView = log
        card.addSubview(scroll)
        pin(scroll, to: card, insets: NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 2))
        card.heightAnchor.constraint(equalToConstant: 240).isActive = true
        add(card)
        visibleLog = log
    }

    // MARK: Aktionen

    @objc private func backToRoom() { selectRoom(room) }

    @objc private func toggleStayActive(_ sender: NSControl) {
        guard let program else { return }
        let on: Bool
        if let sw = sender as? NSSwitch { on = sw.state == .on }
        else if let btn = sender as? NSButton { on = btn.state == .on }
        else { return }
        Library.shared.setStayActive(program, on)
    }

    @objc func importPrograms() {
        if let controller = importController { controller.window?.makeKeyAndOrderFront(nil); return }
        let controller = ProgramImportWindowController(room: room)
        controller.onImport = { [weak self] programs in if let first = programs.first { self?.selectProgram(first) } }
        controller.onClose = { [weak self] in self?.importController = nil }
        importController = controller
        controller.window?.center()
        controller.showWindow(nil)
    }

    @objc func addProgram() {
        let targetRoom = room
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Library.supportedExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
        panel.title = "Programm hinzufügen"
        panel.prompt = "Hinzufügen"
        panel.allowsMultipleSelection = true
        panel.message = "Programm zum Raum „\(targetRoom.name)“ hinzufügen"
        guard panel.runModal() == .OK else { return }
        let added = panel.urls.compactMap { Library.shared.add(url: $0, to: targetRoom) }
        if let first = added.first { selectProgram(first) }
    }
    @objc fileprivate func newRoom() {
        guard let name = askName("Neuer Raum", value: "", buttonTitle: "Erstellen") else { return }
        let created = RoomStore.shared.create(name: name)
        selectRoom(created)
        PrefixSetup.prepare(created) { [weak self] error in
            if let error { self?.showError(error.localizedDescription) }
        }
    }
    @objc fileprivate func renameSelected() {
        if let program {
            if let name = askName("Programm umbenennen", value: program.name) { Library.shared.rename(program, to: name) }
        } else if room.id != RoomStore.shared.defaultRoom.id,
                  let name = askName("Raum umbenennen", value: room.name) { RoomStore.shared.rename(room, to: name) }
    }
    private func askName(_ title: String, value: String, buttonTitle: String = "Umbenennen") -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(string: value)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: buttonTitle)
        alert.addButton(withTitle: "Abbrechen")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
    @objc fileprivate func deleteRoom() {
        let targetRoom = room
        guard targetRoom.id != RoomStore.shared.defaultRoom.id else { return }
        guard !Launcher.shared.hasRunning(in: targetRoom), PrefixSetup.current(in: targetRoom) == nil else {
            showError("Bitte zuerst die Programme und Werkzeuge in diesem Raum beenden und die Einrichtung abwarten."); return
        }
        let alert = NSAlert()
        alert.messageText = "Raum „\(targetRoom.name)“ löschen?"
        alert.informativeText = "Sein Windows-Laufwerk und seine Programme werden in den Papierkorb verschoben."
        alert.addButton(withTitle: "In den Papierkorb")
        alert.addButton(withTitle: "Abbrechen")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        RoomStore.shared.delete(targetRoom) { [weak self] error in
            if let error { self?.showError(error.localizedDescription) }
        }
    }
    @objc private func setupRoom() { runSetup(.setup, in: room) }
    private func runSetup(_ task: PrefixSetup.Task, in targetRoom: Room) {
        guard PrefixSetup.current(in: targetRoom) == nil else { return }
        let setup = PrefixSetup()
        setupLogs[targetRoom.id] = ""
        setupResults[targetRoom.id] = nil
        setup.run(targetRoom, task: task)
        render()
    }
    @objc private func installProgram() {
        let targetRoom = room
        let panel = NSOpenPanel()
        panel.title = "Programm installieren"
        panel.prompt = "Installieren"
        panel.message = "Installer (.exe oder .msi) im Raum „\(targetRoom.name)“ ausführen"
        panel.allowedContentTypes = ["exe", "msi"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let program = Library.shared.add(url: url, to: targetRoom) else { showError("Die ausgewählte Datei kann nicht gelesen werden."); return }
        selectProgram(program)
        launch(program)
    }
    private func importCertificate(into targetRoom: Room) {
        let panel = NSOpenPanel()
        panel.title = "Zertifikat importieren"
        panel.prompt = "Importieren"
        panel.allowedContentTypes = Handoff.certificateExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Handoff.shared.importCertificate(url, into: targetRoom)
    }
    @objc private func stopRoom() {
        let targetRoom = room
        let alert = NSAlert()
        alert.messageText = "Alles in „\(targetRoom.name)“ beenden?"
        alert.informativeText = "Alle Windows-Programme und Hintergrunddienste dieses Raums werden sofort geschlossen. Nicht gespeicherte Daten gehen verloren."
        alert.addButton(withTitle: "Beenden")
        alert.addButton(withTitle: "Abbrechen")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Launcher.shared.stopAll(in: [targetRoom]) { [weak self] unconfirmed in
            guard !unconfirmed.isEmpty else { return }
            self?.showError(Launcher.stopFailureMessage(unconfirmed))
        }
    }
    @objc private func hideSetupLog() {
        setupLogs[room.id] = nil
        render()
    }
    private func runTool(_ args: [String], room: Room, title: String) {
        do { try Launcher.shared.runTool(args, in: room, title: title) } catch { showError(error.localizedDescription) }
    }
    @objc private func launchSelected() {
        if let program { launch(program) }
    }
    private func launch(_ program: Program) {
        programLogs[program.id] = ""
        do { try Launcher.shared.launch(program) } catch {
            if case Launcher.LaunchError.runtimeMissing = error, EngineSetup.shared.canDownload { EngineSetup.shared.offer() }
            else { showError(error.localizedDescription) }
        }
    }
    @objc private func stopSelected() { if let program { Launcher.shared.stop(program) } }
    @objc private func revealProgram() { if let program { NSWorkspace.shared.activateFileViewerSelecting([program.url]) } }
    @objc private func revealLog() { if let program, let url = Launcher.shared.logURL(for: program) { NSWorkspace.shared.open(url) } }
    @objc private func removeSelected() {
        guard let program else { return }
        guard !Launcher.shared.isRunning(program) else { showError("Bitte das Programm zuerst beenden."); return }
        Library.shared.remove(program)
    }
    @objc private func openSettings() { SettingsWindowController.shared.showWindow(nil); SettingsWindowController.shared.window?.makeKeyAndOrderFront(nil) }
    private func showError(_ text: String) { let alert = NSAlert(); alert.messageText = "Aktion nicht möglich"; alert.informativeText = text; alert.runModal() }

    // MARK: Kontextmenü & Toolbar

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if outline.clickedRow >= 0, !(outline.item(atRow: outline.clickedRow) is SidebarHeader) {
            outline.selectRowIndexes(IndexSet(integer: outline.clickedRow), byExtendingSelection: false)
        }
        func item(_ title: String, _ action: Selector) { let i = menu.addItem(withTitle: title, action: action, keyEquivalent: ""); i.target = self }
        if let program {
            item(Launcher.shared.isRunning(program) ? "Beenden" : "Starten", Launcher.shared.isRunning(program) ? #selector(stopSelected) : #selector(launchSelected))
            item("Im Finder zeigen", #selector(revealProgram))
            item("Umbenennen…", #selector(renameSelected))
            item("Entfernen", #selector(removeSelected))
        } else {
            item("Programm hinzufügen…", #selector(addProgram))
            item("Windows-Programme importieren…", #selector(importPrograms))
            if room.id != RoomStore.shared.defaultRoom.id { item("Umbenennen…", #selector(renameSelected)); item("Raum löschen…", #selector(deleteRoom)) }
            menu.addItem(.separator())
            item("Neuer Raum…", #selector(newRoom))
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, Self.backItem, .flexibleSpace, Self.addItem, Self.searchItem, Self.settingsItem]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if identifier == .sidebarTrackingSeparator { return NSTrackingSeparatorToolbarItem(identifier: identifier, splitView: split.splitView, dividerIndex: 0) }
        if identifier == Self.backItem {
            // Zurück zur Raum-Seite, wie in den Systemeinstellungen.
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "Zurück"
            item.toolTip = "Zurück zum Raum"
            item.image = NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: "Zurück")
            item.isNavigational = true
            item.autovalidates = false
            item.isBordered = true
            item.target = self
            item.action = #selector(backToRoom)
            item.isEnabled = program != nil
            backToolbarItem = item
            return item
        }
        if identifier == Self.addItem {
            let item = NSMenuToolbarItem(itemIdentifier: identifier)
            item.label = "Hinzufügen"
            item.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Hinzufügen")
            let menu = NSMenu()
            for (title, action) in [("Neuer Raum…", #selector(newRoom)), ("Programm hinzufügen…", #selector(addProgram)), ("Windows-Programme importieren…", #selector(importPrograms))] {
                let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: ""); entry.target = self
            }
            item.menu = menu
            return item
        }
        if identifier == Self.searchItem {
            let item = NSSearchToolbarItem(itemIdentifier: identifier)
            item.searchField.placeholderString = "Apps filtern"
            item.searchField.delegate = self
            return item
        }
        if identifier == Self.settingsItem {
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "Einstellungen"
            item.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Einstellungen")
            item.target = self
            item.action = #selector(openSettings)
            return item
        }
        return nil
    }

    // MARK: Beobachter

    private func observe() {
        func on(_ name: Notification.Name, _ block: @escaping (Notification) -> Void) { observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main, using: block)) }
        on(RoomStore.didChange) { [weak self] _ in self?.reload() }
        on(Library.didChange) { [weak self] _ in self?.reload() }
        on(Launcher.didChange) { [weak self] _ in self?.reload() }
        on(PrefixSetup.didChange) { [weak self] _ in self?.reload() }
        on(EngineStore.didChange) { [weak self] _ in self?.reload() }
        on(Launcher.didFail) { [weak self] note in
            guard let title = note.userInfo?["title"] as? String, let text = note.userInfo?["message"] as? String else { return }
            self?.showError("„\(title)“ konnte nicht erfolgreich gestartet werden.\n\n\(text)")
        }
        on(Launcher.didLog) { [weak self] note in
            guard let self, let id = note.userInfo?["programID"] as? UUID, let line = note.userInfo?["line"] as? String else { return }
            self.programLogs[id, default: ""] += line
            if self.program?.id == id {
                self.visibleLog?.textStorage?.append(NSAttributedString(string: line, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.textColor]))
                self.visibleLog?.scrollToEndOfDocument(nil)
            }
        }
        on(PrefixSetup.didLog) { [weak self] note in
            guard let self, let id = note.userInfo?["room"] as? UUID, let line = note.userInfo?["line"] as? String else { return }
            if self.program == nil, self.room.id == id, let job = PrefixSetup.current(in: self.room) {
                let percent = job.progress.percent
                let step = job.progress.currentStep
                for views in self.setupProgressViews where views.roomID == id {
                    views.label.stringValue = views.includeStep
                        ? Self.progressSummary(percent: percent, step: step)
                        : "\(percent) %"
                    views.bar.isIndeterminate = false
                    views.bar.doubleValue = Double(percent)
                }
            }
            self.setupLogs[id, default: ""] += line
            for pending in Library.shared.programs where pending.room.id == id && Launcher.shared.isPreparing(pending) {
                self.programLogs[pending.id, default: ""] += line
                if self.program?.id == pending.id {
                    self.visibleLog?.textStorage?.append(NSAttributedString(string: line, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.textColor]))
                    self.visibleLog?.scrollToEndOfDocument(nil)
                }
            }
            if self.program == nil && self.room.id == id {
                self.visibleLog?.textStorage?.append(NSAttributedString(string: line, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.textColor]))
                self.visibleLog?.scrollToEndOfDocument(nil)
            }
        }
        on(PrefixSetup.didFinish) { [weak self] note in
            guard let self, let id = note.userInfo?["room"] as? UUID else { return }
            let status = note.userInfo?["status"] as? Int32 ?? -1
            let what = (note.object as? PrefixSetup)?.task == .dotnet48 ? ".NET-Installation" : "Einrichtung"
            if status == 0 {
                self.setupResults[id] = nil
                self.setupLogs[id] = nil
            } else {
                self.setupResults[id] = status
                self.setupLogs[id, default: ""] += "\n\(what) fehlgeschlagen (Status \(status)).\n"
            }
            self.reload()
        }
        on(RoomWatcher.didFindApps) { [weak self] note in
            guard let self, let id = note.userInfo?["room"] as? UUID, let names = note.userInfo?["names"] as? [String],
                  let room = RoomStore.shared.rooms.first(where: { $0.id == id }) else { return }
            self.announcedRoomID = id
            self.banner.stringValue = "Neu in Raum \(room.name): \(names.joined(separator: ", "))"
            self.bannerCard?.isHidden = false
            if let first = Library.shared.programs(in: room).first(where: { names.contains($0.name) }) { self.selectProgram(first) }
        }
    }
}
