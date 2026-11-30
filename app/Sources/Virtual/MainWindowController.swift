import AppKit
import UniformTypeIdentifiers

/// Native Source List, Liquid-Glass-Statusleiste und klar strukturierte Detailansichten.
final class MainWindowController: NSWindowController, NSOutlineViewDataSource, NSOutlineViewDelegate,
                                  NSToolbarDelegate, NSMenuDelegate, NSWindowDelegate, NSSearchFieldDelegate {
    private let split = NSSplitViewController()
    private let outline = NSOutlineView()
    private let detail = NSStackView()
    private let contentScroll = NSScrollView()
    private let contentRoot = CanvasView()
    private let banner = NSTextField(wrappingLabelWithString: "")
    private var bannerCard: CardView?
    private var runningDock: RunningDockBar?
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
    private var columns: Int {
        let w = contentScroll.documentView?.frame.width ?? 0
        if w >= 960 { return 4 }
        if w >= 620 { return 3 }
        return 2
    }
    private var room: Room { (selected as? Program)?.room ?? (selected as? Room) ?? RoomStore.shared.defaultRoom }
    private var program: Program? { selected as? Program }
    private static let addItem = NSToolbarItem.Identifier("add")
    private static let searchItem = NSToolbarItem.Identifier("search")
    private static let settingsItem = NSToolbarItem.Identifier("settings")

    convenience init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 740),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Virtual"
        window.minSize = NSSize(width: 820, height: 540)
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        self.init(window: window)
        window.delegate = self
        build()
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
        sidebarScroll.drawsBackground = false
        sidebar.view = sidebarScroll
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.rowSizeStyle = .medium
        outline.rowHeight = 34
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
        detail.spacing = 20
        detail.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(detail)

        // Dezentes Hinweis-Banner für neu gefundene Apps
        let bannerBox = CardView(radius: 12)
        bannerBox.fill = NSColor.controlAccentColor.withAlphaComponent(0.08)
        bannerBox.border = NSColor.controlAccentColor.withAlphaComponent(0.24)
        banner.font = .systemFont(ofSize: 12, weight: .medium)
        banner.textColor = .labelColor
        banner.setAccessibilityIdentifier("discoveryBanner")
        let sparkle = NSImageView()
        sparkle.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        sparkle.contentTintColor = .controlAccentColor
        sparkle.setContentHuggingPriority(.required, for: .horizontal)
        let bannerRow = NSStackView(views: [sparkle, banner])
        bannerRow.spacing = 8
        bannerRow.alignment = .centerY
        bannerRow.translatesAutoresizingMaskIntoConstraints = false
        bannerBox.addSubview(bannerRow)
        NSLayoutConstraint.activate([
            bannerRow.leadingAnchor.constraint(equalTo: bannerBox.leadingAnchor, constant: 12),
            bannerRow.trailingAnchor.constraint(equalTo: bannerBox.trailingAnchor, constant: -12),
            bannerRow.topAnchor.constraint(equalTo: bannerBox.topAnchor, constant: 8),
            bannerRow.bottomAnchor.constraint(equalTo: bannerBox.bottomAnchor, constant: -8)
        ])
        bannerBox.isHidden = true
        bannerCard = bannerBox

        let layout = NSStackView(views: [bannerBox, scroll])
        layout.orientation = .vertical
        layout.alignment = .leading
        layout.spacing = 10
        layout.translatesAutoresizingMaskIntoConstraints = false
        contentRoot.addSubview(layout)
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalTo: layout.widthAnchor),
            bannerBox.widthAnchor.constraint(equalTo: layout.widthAnchor),
            layout.leadingAnchor.constraint(equalTo: contentRoot.leadingAnchor, constant: 26),
            layout.trailingAnchor.constraint(equalTo: contentRoot.trailingAnchor, constant: -26),
            layout.topAnchor.constraint(equalTo: contentRoot.safeAreaLayoutGuide.topAnchor, constant: 14),
            layout.bottomAnchor.constraint(equalTo: contentRoot.bottomAnchor, constant: -12),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            detail.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -6),
            detail.topAnchor.constraint(equalTo: document.topAnchor, constant: 4),
            detail.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -72)
        ])
        split.addSplitViewItem(NSSplitViewItem(viewController: content))
        window.contentViewController = split
        let toolbar = NSToolbar(identifier: "Virtual.main")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        outline.reloadData()
        outline.expandItem(nil, expandChildren: true)
    }

    // MARK: Sidebar (NSOutlineView)

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if let room = item as? Room { return Library.shared.programs(in: room).count }
        return item == nil ? RoomStore.shared.rooms.count : 0
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let room = item as? Room { return Library.shared.programs(in: room)[index] }
        return RoomStore.shared.rooms[index]
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { item is Room }
    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        item is Room ? 36 : 32
    }
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let cell = NSTableCellView()
        let image = NSImageView()
        image.translatesAutoresizingMaskIntoConstraints = false
        image.imageScaling = .scaleProportionallyUpOrDown
        let title = NSTextField(labelWithString: (item as? Room)?.name ?? (item as? Program)?.name ?? "")
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.translatesAutoresizingMaskIntoConstraints = false

        var trailingViews: [NSView] = []
        if let room = item as? Room {
            image.image = NSImage(systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: "Raum")?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
            image.contentTintColor = .controlAccentColor
            title.font = .systemFont(ofSize: 13, weight: .semibold)
            title.toolTip = room.prefixPath
            if Launcher.shared.hasRunning(in: room) {
                let dot = NSTextField(labelWithString: "●")
                dot.textColor = .systemGreen
                dot.font = .systemFont(ofSize: 9)
                dot.setAccessibilityLabel("Läuft")
                trailingViews.append(dot)
            }
            let count = Library.shared.programs(in: room).count
            if count > 0 { trailingViews.append(countBadge(count)) }
        } else if let program = item as? Program {
            image.image = program.icon
            title.font = .systemFont(ofSize: 13, weight: .regular)
            title.toolTip = program.path
            if Launcher.shared.isRunning(program) {
                let dot = NSTextField(labelWithString: "●")
                dot.textColor = .systemGreen
                dot.font = .systemFont(ofSize: 9)
                dot.setAccessibilityLabel("Läuft")
                trailingViews.append(dot)
            }
        }
        cell.addSubview(image)
        cell.addSubview(title)
        cell.imageView = image
        cell.textField = title

        let trailing = NSStackView(views: trailingViews)
        trailing.orientation = .horizontal
        trailing.spacing = 5
        trailing.alignment = .centerY
        trailing.translatesAutoresizingMaskIntoConstraints = false
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        cell.addSubview(trailing)

        let iconSize: CGFloat = item is Room ? 19 : 20
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: iconSize),
            image.heightAnchor.constraint(equalToConstant: iconSize),
            title.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 8),
            title.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -6),
            trailing.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            trailing.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }
    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard outline.selectedRow >= 0 else { return }
        selected = outline.item(atRow: outline.selectedRow) as AnyObject?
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

    private func label(_ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular) -> NSTextField {
        let view = NSTextField(wrappingLabelWithString: text)
        view.font = .systemFont(ofSize: size, weight: weight)
        return view
    }
    private func add(_ view: NSView) {
        detail.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: detail.widthAnchor).isActive = true
    }
    private func button(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        b.setContentCompressionResistancePriority(.required, for: .horizontal)
        return b
    }
    private func render() {
        if let id = announcedRoomID, room.id != id { bannerCard?.isHidden = true }
        visibleLog = nil
        setupProgressViews.removeAll()
        detail.arrangedSubviews.forEach { detail.removeArrangedSubview($0); $0.removeFromSuperview() }
        if let program { renderProgram(program) } else { renderRoom(room) }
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
            dock.centerXAnchor.constraint(equalTo: contentRoot.centerXAnchor),
            dock.bottomAnchor.constraint(equalTo: contentRoot.bottomAnchor, constant: -16),
            dock.widthAnchor.constraint(lessThanOrEqualTo: contentRoot.widthAnchor, constant: -48)
        ])
        runningDock = dock
    }

    private static func progressSummary(percent: Int, step: String?) -> String {
        if let step, !step.isEmpty { return "\(percent) % · \(step)" }
        return "\(percent) %"
    }

    private func section(_ title: String, count: Int? = nil, subtitle: String? = nil) {
        if let last = detail.arrangedSubviews.last { detail.setCustomSpacing(24, after: last) }
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        var views: [NSView] = [heading]
        if let count { views.append(countBadge(count)) }
        if let subtitle {
            let sub = NSTextField(labelWithString: subtitle)
            sub.font = .systemFont(ofSize: 12)
            sub.textColor = .secondaryLabelColor
            views.append(sub)
        }
        let header = NSStackView(views: views)
        header.spacing = 8
        header.alignment = .centerY
        add(header)
        detail.setCustomSpacing(10, after: header)
    }

    private func grid(_ items: [NSView], columns: Int? = nil) {
        let count = max(1, columns ?? self.columns)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 12
        stack.alignment = .leading
        for start in stride(from: 0, to: items.count, by: count) {
            let line = NSStackView()
            line.orientation = .horizontal
            line.distribution = .fillEqually
            line.spacing = 12
            let slice = Array(items[start..<min(start + count, items.count)])
            slice.forEach { line.addArrangedSubview($0) }
            for _ in slice.count..<count { line.addArrangedSubview(NSView()) }
            stack.addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        add(stack)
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

        // Hero-Karte für den Raum
        let hero = CardView(radius: 18)
        hero.showsElevationShadow = true
        hero.fill = .controlBackgroundColor
        hero.border = NSColor.separatorColor.withAlphaComponent(0.6)

        let title = NSTextField(labelWithString: room.name)
        title.font = .systemFont(ofSize: 27, weight: .bold)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let pill: NSView
        if !runtime {
            pill = EngineSetup.shared.isInstalling
                ? statusPill("Engine wird geladen…", color: .systemOrange)
                : statusPill("Engine fehlt", color: .systemRed)
        } else if settingUp {
            pill = statusPill("Wird eingerichtet…", color: .systemOrange)
        } else if updateState != .ready {
            pill = statusPill("Wird automatisch aktualisiert", color: .systemOrange)
        } else if busy {
            pill = statusPill(runningApps > 1 ? "\(runningApps) Apps laufen" : "Läuft", color: .systemGreen)
        } else {
            pill = statusPill("Bereit", color: .systemGreen)
        }

        let appWord = allPrograms.count == 1 ? "App" : "Apps"
        let facts = NSTextField(labelWithString: "Gemeinsame Windows-Basis · \(allPrograms.count) \(appWord)")
        facts.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        facts.textColor = .secondaryLabelColor
        let meta = NSStackView(views: [pill, facts])
        meta.spacing = 9
        meta.alignment = .centerY

        let titles = NSStackView(views: [title, meta])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 6
        titles.setContentHuggingPriority(.defaultLow, for: .horizontal)

        var headerViews: [NSView] = [
            symbolBadge("square.stack.3d.up.fill", tint: .controlAccentColor, size: 56, pointSize: 24),
            titles
        ]
        let install = button("Programm installieren…", #selector(installProgram))
        install.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil)
        install.imagePosition = .imageLeading
        install.bezelColor = .controlAccentColor
        install.controlSize = .large
        install.isEnabled = runtime && !settingUp
        headerViews.append(install)
        headerViews.append(moreMenu(for: room))

        let topRow = NSStackView(views: headerViews)
        topRow.distribution = .fill
        topRow.spacing = 10
        topRow.alignment = .centerY
        topRow.setCustomSpacing(16, after: headerViews[0])

        var heroRows: [NSView] = [topRow]

        // Integrierte Live-Fortschrittsleiste direkt in der Raum-Hero-Karte
        if runtime, updateState != .ready {
            let divider = HairlineView()
            heroRows.append(divider)

            let bar = NSProgressIndicator()
            bar.style = .bar
            bar.controlSize = .small
            bar.minValue = 0
            bar.maxValue = 100
            bar.setAccessibilityLabel("Fortschritt der Aktualisierung")
            bar.setContentHuggingPriority(.defaultLow, for: .horizontal)

            let statusText = NSTextField(labelWithString: "")
            statusText.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            statusText.textColor = .secondaryLabelColor
            statusText.lineBreakMode = .byTruncatingTail
            statusText.setContentHuggingPriority(.required, for: .horizontal)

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
                statusText.stringValue = "Wartet auf das Beenden laufender Apps…"
            case .pending:
                bar.isIndeterminate = true
                bar.startAnimation(nil)
                statusText.stringValue = "Aktualisierung wird gestartet…"
            case .ready:
                break
            }

            let progressRow = NSStackView(views: [bar, statusText])
            progressRow.orientation = .horizontal
            progressRow.alignment = .centerY
            progressRow.spacing = 12
            heroRows.append(progressRow)
        }

        let heroStack = NSStackView(views: heroRows)
        heroStack.orientation = .vertical
        heroStack.alignment = .leading
        heroStack.spacing = 14
        heroStack.translatesAutoresizingMaskIntoConstraints = false
        hero.addSubview(heroStack)
        NSLayoutConstraint.activate([
            heroStack.leadingAnchor.constraint(equalTo: hero.leadingAnchor, constant: 18),
            heroStack.trailingAnchor.constraint(equalTo: hero.trailingAnchor, constant: -18),
            heroStack.topAnchor.constraint(equalTo: hero.topAnchor, constant: 16),
            heroStack.bottomAnchor.constraint(equalTo: hero.bottomAnchor, constant: -16)
        ])
        for row in heroRows {
            row.widthAnchor.constraint(equalTo: heroStack.widthAnchor).isActive = true
        }
        add(hero)

        if !runtime { renderEngine() }
        else if !settingUp && setupLogs[room.id] != nil { renderSetup(room, running: false) }

        // Apps des Raums
        section("Apps", count: allPrograms.isEmpty ? nil : allPrograms.count,
                subtitle: searchQuery.isEmpty ? nil : "Filter: „\(searchQuery)“")
        if allPrograms.isEmpty {
            renderEmptyApps(usable: usable)
        } else if programs.isEmpty {
            renderNoSearchMatches()
        } else {
            grid(programs.map { appTile($0) })
        }

        // Windows-Werkzeuge im macOS-Systemeinstellungen-Stil (gruppierte Karten)
        section("Windows-Werkzeuge")
        typealias Tool = (String, String, String, NSColor, () -> Void)
        let files: [Tool] = [
            ("Explorer", "Dateien im Raum durchsuchen", "folder.fill", .systemBlue, { [weak self] in self?.runTool(["explorer"], room: room, title: "Explorer") }),
            ("C: im Finder", "Windows-Dateien auf dem Mac öffnen", "externaldrive.fill", .systemGray, { [weak self] in
                PrefixSetup.prepare(room) { error in
                    if let error { self?.showError(error.localizedDescription) }
                    else { NSWorkspace.shared.open(room.driveC) }
                }
            }),
            ("Apps suchen", "Startmenü neu einlesen", "magnifyingglass", .systemPurple, { AppScanner.refresh(room) }),
            ("Zertifikat importieren…", "Stammzertifikat hinzufügen", "checkmark.seal.fill", .systemGreen, { [weak self] in self?.importCertificate(into: room) })
        ]
        let system: [Tool] = [
            ("Eingabeaufforderung", "Windows-Befehlszeile (cmd)", "terminal.fill", .darkGray, { [weak self] in self?.runTool(["start", "cmd"], room: room, title: "Eingabeaufforderung") }),
            ("Task-Manager", "Laufende Prozesse verwalten", "waveform.path.ecg", .systemRed, { [weak self] in self?.runTool(["taskmgr"], room: room, title: "Task-Manager") }),
        ]

        let toolCards = [("Dateien", files), ("System", system)].map { groupTitle, tools -> NSView in
            let wrapper = NSStackView()
            wrapper.orientation = .vertical
            wrapper.alignment = .leading
            wrapper.spacing = 6

            let groupHeading = NSTextField(labelWithString: groupTitle)
            groupHeading.font = .systemFont(ofSize: 12, weight: .semibold)
            groupHeading.textColor = .secondaryLabelColor
            wrapper.addArrangedSubview(groupHeading)

            let card = CardView(radius: 14)
            card.fill = .controlBackgroundColor
            card.border = NSColor.separatorColor.withAlphaComponent(0.6)
            let list = NSStackView()
            list.orientation = .vertical
            list.alignment = .leading
            list.spacing = 0
            list.translatesAutoresizingMaskIntoConstraints = false
            for (idx, tool) in tools.enumerated() {
                let row = ToolRowButton(title: tool.0, subtitle: tool.1, symbol: tool.2, tint: tool.3, action: tool.4)
                row.isEnabled = usable
                list.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
                if idx < tools.count - 1 {
                    let sepWrap = NSView()
                    sepWrap.translatesAutoresizingMaskIntoConstraints = false
                    let sep = HairlineView()
                    sepWrap.addSubview(sep)
                    NSLayoutConstraint.activate([
                        sep.leadingAnchor.constraint(equalTo: sepWrap.leadingAnchor, constant: 48),
                        sep.trailingAnchor.constraint(equalTo: sepWrap.trailingAnchor, constant: -10),
                        sep.topAnchor.constraint(equalTo: sepWrap.topAnchor),
                        sep.bottomAnchor.constraint(equalTo: sepWrap.bottomAnchor)
                    ])
                    list.addArrangedSubview(sepWrap)
                    sepWrap.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
                }
            }
            card.addSubview(list)
            NSLayoutConstraint.activate([
                list.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 4),
                list.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -4),
                list.topAnchor.constraint(equalTo: card.topAnchor, constant: 4),
                list.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -4)
            ])
            wrapper.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: wrapper.widthAnchor).isActive = true
            return wrapper
        }
        grid(toolCards, columns: (contentScroll.documentView?.frame.width ?? 0) >= 640 ? 2 : 1)
    }

    private func moreMenu(for room: Room) -> NSView {
        let more = NSPopUpButton(frame: .zero, pullsDown: true)
        more.bezelStyle = .rounded
        more.controlSize = .large
        (more.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        more.addItem(withTitle: "")
        more.item(at: 0)?.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "Weitere Aktionen")
        more.toolTip = "Weitere Aktionen"
        more.setAccessibilityLabel("Weitere Aktionen")
        guard let menu = more.menu else { return more }
        menu.autoenablesItems = false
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
        let card = CardView(radius: 15)
        card.fill = NSColor.systemOrange.withAlphaComponent(0.08)
        card.border = NSColor.systemOrange.withAlphaComponent(0.32)
        let loading = EngineSetup.shared.isInstalling
        let canDownload = EngineSetup.shared.canDownload
        let heading = NSTextField(labelWithString: loading ? "Windows-Engine wird geladen…" : "Die Windows-Engine fehlt noch")
        heading.font = .systemFont(ofSize: 13.5, weight: .semibold)
        let text = NSTextField(wrappingLabelWithString: canDownload
            ? "Virtual lädt die gemeinsame Windows-Unterstützung. Neue und bestehende Räume erhalten danach automatisch dieselbe Basis."
            : "Keine Runtime gefunden. Bitte den Runtime-Pfad in den Einstellungen prüfen.")
        text.font = .systemFont(ofSize: 12)
        text.textColor = .secondaryLabelColor
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let texts = NSStackView(views: [heading, text])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 3
        var views: [NSView] = [symbolBadge("arrow.down.circle.fill", tint: .systemOrange, size: 36, pointSize: 17), texts]
        if loading {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            views.append(spinner)
        } else if canDownload {
            let load = button("Engine laden", #selector(loadEngine))
            load.bezelColor = .controlAccentColor
            views.append(load)
        }
        let row = NSStackView(views: views)
        row.spacing = 12
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14)
        ])
        add(card)
    }

    @objc private func loadEngine() { EngineSetup.shared.offer() }

    private func renderSetup(_ room: Room, running: Bool) {
        let card = CardView(radius: 15)
        let dotnet = PrefixSetup.current(in: room)?.task == .dotnet48
        let failed = !running && (setupResults[room.id] ?? 0) != 0
        let done = room.isReady && !running && !failed
        card.fill = done ? .controlBackgroundColor : NSColor.systemOrange.withAlphaComponent(0.08)
        card.border = done ? NSColor.separatorColor.withAlphaComponent(0.6) : NSColor.systemOrange.withAlphaComponent(0.32)
        let title: String
        if dotnet { title = running ? "Microsoft .NET 4.8 wird installiert…" : (failed ? ".NET-Installation fehlgeschlagen" : ".NET Framework 4.8 installiert") }
        else { title = running ? "Gemeinsame Windows-Unterstützung wird übernommen…" : (failed ? "Aktualisierung fehlgeschlagen" : "Windows-Unterstützung ist bereit") }
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 13.5, weight: .semibold)
        let explanation = dotnet
            ? "Virtual lädt .NET 4.0 und 4.8 bei Microsoft (etwa 120 MB), ersetzt Wine Mono in diesem Raum und ergänzt die Windows-10-Teile."
            : "Virtual übernimmt automatisch dieselben Laufzeiten, Systemfunktionen und Grafik-Einstellungen wie in allen anderen Räumen. Deine Programme und Dateien bleiben erhalten."
        let text = NSTextField(wrappingLabelWithString: Settings.shared.runtimeIsInstalled
            ? (failed ? "Details stehen im Protokoll unten." : explanation)
            : "Keine Runtime gefunden. Bitte den Runtime-Pfad in den Einstellungen prüfen.")
        text.font = .systemFont(ofSize: 12)
        text.textColor = .secondaryLabelColor
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let texts = NSStackView(views: [heading, text])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 3
        let symbol = done ? "checkmark" : (failed ? "exclamationmark.triangle.fill" : (dotnet ? "shippingbox.fill" : "wrench.and.screwdriver.fill"))
        var views: [NSView] = [symbolBadge(symbol, tint: done ? .systemGreen : .systemOrange, size: 36, pointSize: 16), texts]
        if running {
            let percent = PrefixSetup.current(in: room)?.progress.percent ?? 0
            let value = NSTextField(labelWithString: "\(percent) %")
            value.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
            value.alignment = .right
            let bar = NSProgressIndicator()
            bar.style = .bar
            bar.isIndeterminate = false
            bar.minValue = 0
            bar.maxValue = 100
            bar.doubleValue = Double(percent)
            setupProgressViews.append((room.id, value, bar, false))
            bar.controlSize = .small
            bar.setAccessibilityLabel("Fortschritt der Windows-Vorbereitung")
            let status = NSStackView(views: [value, bar])
            status.orientation = .vertical
            status.alignment = .trailing
            status.spacing = 5
            status.toolTip = "Abgeschlossene Einrichtungsschritte. Einzelne Installationen können unterschiedlich lange dauern."
            bar.widthAnchor.constraint(equalToConstant: 140).isActive = true
            status.setContentHuggingPriority(.required, for: .horizontal)
            views.append(status)
        } else if done || (failed && room.isReady) {
            views.append(button("Ausblenden", #selector(hideSetupLog)))
        } else {
            let setup = button("Erneut versuchen", #selector(setupRoom))
            setup.bezelColor = .controlAccentColor
            setup.isEnabled = Settings.shared.runtimeIsInstalled
            views.append(setup)
        }
        let row = NSStackView(views: views)
        row.spacing = 12
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14)
        ])
        add(card)
        if let log = setupLogs[room.id] {
            detail.setCustomSpacing(10, after: card)
            addLogCard(title: "Einrichtungsprotokoll", text: log, openAction: nil)
        }
    }

    private func renderEmptyApps(usable: Bool) {
        let card = CardView(radius: 16)
        card.fill = NSColor.controlBackgroundColor.withAlphaComponent(0.6)
        card.border = NSColor.separatorColor.withAlphaComponent(0.55)
        let heading = NSTextField(labelWithString: "Noch keine Apps in diesem Raum")
        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        let text = NSTextField(wrappingLabelWithString: "Installiere ein Programm oder zieh eine .exe oder .msi direkt auf diese Seite. Programme aus dem Startmenü erscheinen hier automatisch.")
        text.font = .systemFont(ofSize: 12)
        text.textColor = .secondaryLabelColor
        text.alignment = .center
        let install = button("Programm installieren…", #selector(installProgram))
        install.bezelColor = .controlAccentColor
        install.isEnabled = usable
        let existing = button("Vorhandene .exe hinzufügen…", #selector(addProgram))
        existing.isEnabled = true
        let buttons = NSStackView(views: [install, existing])
        buttons.spacing = 10
        let stack = NSStackView(views: [symbolBadge("square.and.arrow.down.on.square.fill", tint: .controlAccentColor, size: 44, pointSize: 20), heading, text, buttons])
        stack.orientation = .vertical
        stack.spacing = 9
        stack.setCustomSpacing(14, after: text)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 28),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -28),
            stack.widthAnchor.constraint(lessThanOrEqualTo: card.widthAnchor, constant: -40),
            text.widthAnchor.constraint(lessThanOrEqualToConstant: 440)
        ])
        add(card)
    }

    private func renderNoSearchMatches() {
        let card = CardView(radius: 14)
        card.fill = NSColor.controlBackgroundColor.withAlphaComponent(0.5)
        card.border = NSColor.separatorColor.withAlphaComponent(0.45)
        let text = NSTextField(labelWithString: "Keine Apps für „\(searchQuery)“ in diesem Raum.")
        text.font = .systemFont(ofSize: 13)
        text.textColor = .secondaryLabelColor
        text.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(text)
        NSLayoutConstraint.activate([
            text.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            text.topAnchor.constraint(equalTo: card.topAnchor, constant: 22),
            text.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -22)
        ])
        add(card)
    }

    private func appTile(_ program: Program) -> NSView {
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
        return AppTile(program: program, running: running, preparing: preparing,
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

        // Zurück zum Raum
        let back = NSButton(title: program.room.name, target: self, action: #selector(backToRoom))
        back.image = NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: "Zurück")
        back.imagePosition = .imageLeading
        back.bezelStyle = .recessed
        back.controlSize = .small
        back.isBordered = false
        back.contentTintColor = .secondaryLabelColor
        detail.addArrangedSubview(back)
        detail.setCustomSpacing(10, after: back)

        // Hero-Karte
        let hero = CardView(radius: 18)
        hero.showsElevationShadow = true
        hero.fill = .controlBackgroundColor
        hero.border = NSColor.separatorColor.withAlphaComponent(0.6)

        let icon = NSImageView()
        icon.image = program.icon
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.wantsLayer = true
        icon.layer?.shadowColor = NSColor.black.cgColor
        icon.layer?.shadowOpacity = 0.18
        icon.layer?.shadowRadius = 6
        icon.layer?.shadowOffset = CGSize(width: 0, height: -2)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 64).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 64).isActive = true

        let title = NSTextField(labelWithString: program.name)
        title.font = .systemFont(ofSize: 25, weight: .bold)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let pill: NSView
        if preparing { pill = statusPill("Wird vorbereitet…", color: .systemOrange) }
        else if running { pill = statusPill("Läuft", color: .systemGreen) }
        else if program.exists { pill = statusPill("Bereit", color: .controlAccentColor) }
        else { pill = statusPill("Datei nicht gefunden", color: .systemOrange) }

        let roomLabel = NSTextField(labelWithString: "Raum: \(program.room.name)")
        roomLabel.font = .systemFont(ofSize: 12)
        roomLabel.textColor = .secondaryLabelColor

        let meta = NSStackView(views: [pill, roomLabel])
        meta.spacing = 9
        meta.alignment = .centerY

        let heading = NSStackView(views: [title, meta])
        heading.orientation = .vertical
        heading.alignment = .leading
        heading.spacing = 6
        heading.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let primary = button(running ? "Beenden" : "Starten", running ? #selector(stopSelected) : #selector(launchSelected))
        primary.image = NSImage(systemSymbolName: running ? "stop.fill" : "play.fill", accessibilityDescription: nil)
        primary.imagePosition = .imageLeading
        primary.bezelColor = running ? .systemRed : .controlAccentColor
        primary.controlSize = .large
        primary.isEnabled = running || program.exists

        let more = NSPopUpButton(frame: .zero, pullsDown: true)
        more.bezelStyle = .rounded
        more.controlSize = .large
        (more.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        more.addItem(withTitle: "")
        more.item(at: 0)?.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "Weitere Aktionen")
        more.toolTip = "Weitere Aktionen"
        if let menu = more.menu {
            menu.autoenablesItems = false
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

        let headerRow = NSStackView(views: [icon, heading, primary, more])
        headerRow.distribution = .fill
        headerRow.alignment = .centerY
        headerRow.spacing = 10
        headerRow.setCustomSpacing(16, after: icon)
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        hero.addSubview(headerRow)
        NSLayoutConstraint.activate([
            headerRow.leadingAnchor.constraint(equalTo: hero.leadingAnchor, constant: 18),
            headerRow.trailingAnchor.constraint(equalTo: hero.trailingAnchor, constant: -18),
            headerRow.topAnchor.constraint(equalTo: hero.topAnchor, constant: 16),
            headerRow.bottomAnchor.constraint(equalTo: hero.bottomAnchor, constant: -16)
        ])
        add(hero)

        // Gruppierte Einstellungs- & Info-Karte (macOS Systemeinstellungen-Stil)
        let settingsCard = CardView(radius: 14)
        settingsCard.fill = .controlBackgroundColor
        settingsCard.border = NSColor.separatorColor.withAlphaComponent(0.6)

        // Zeile 1: Speicherort
        let pathTitle = NSTextField(labelWithString: "Speicherort")
        pathTitle.font = .systemFont(ofSize: 13, weight: .medium)
        let pathValue = NSTextField(labelWithString: program.path)
        pathValue.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        pathValue.lineBreakMode = .byTruncatingMiddle
        pathValue.isSelectable = true
        pathValue.toolTip = program.path
        pathValue.textColor = .secondaryLabelColor
        pathValue.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let pathTexts = NSStackView(views: [pathTitle, pathValue])
        pathTexts.orientation = .vertical
        pathTexts.alignment = .leading
        pathTexts.spacing = 2
        pathTexts.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let finderBtn = button("Im Finder", #selector(revealProgram))
        finderBtn.controlSize = .small
        let pathRow = NSStackView(views: [symbolBadge("folder.fill", tint: .systemBlue, size: 28, pointSize: 13), pathTexts, finderBtn])
        pathRow.alignment = .centerY
        pathRow.spacing = 12

        // Zeile 2: Im Hintergrund weiterlaufen (nativer NSSwitch)
        let stayTitle = NSTextField(labelWithString: "Im Hintergrund weiterlaufen")
        stayTitle.font = .systemFont(ofSize: 13, weight: .medium)
        let stayDesc = NSTextField(wrappingLabelWithString: "Das Programm merkt nicht, wenn du zu einer anderen Mac-App wechselst oder sein Fenster minimierst, und pausiert sich darum nicht. Wirkt sofort.")
        stayDesc.font = .systemFont(ofSize: 11.5)
        stayDesc.textColor = .secondaryLabelColor
        stayDesc.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let stayTexts = NSStackView(views: [stayTitle, stayDesc])
        stayTexts.orientation = .vertical
        stayTexts.alignment = .leading
        stayTexts.spacing = 2
        stayTexts.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let staySwitch = NSSwitch()
        staySwitch.target = self
        staySwitch.action = #selector(toggleStayActive(_:))
        staySwitch.state = program.stayActive == true ? .on : .off
        staySwitch.isEnabled = ["exe", "lnk"].contains(program.url.pathExtension.lowercased())
        staySwitch.setAccessibilityLabel("Im Hintergrund weiterlaufen")
        let stayRow = NSStackView(views: [symbolBadge("bolt.fill", tint: .systemIndigo, size: 28, pointSize: 13), stayTexts, staySwitch])
        stayRow.alignment = .centerY
        stayRow.spacing = 12

        let cardDivider = HairlineView()
        let settingsStack = NSStackView(views: [pathRow, cardDivider, stayRow])
        settingsStack.orientation = .vertical
        settingsStack.alignment = .leading
        settingsStack.spacing = 12
        settingsStack.translatesAutoresizingMaskIntoConstraints = false
        settingsCard.addSubview(settingsStack)
        NSLayoutConstraint.activate([
            settingsStack.leadingAnchor.constraint(equalTo: settingsCard.leadingAnchor, constant: 16),
            settingsStack.trailingAnchor.constraint(equalTo: settingsCard.trailingAnchor, constant: -16),
            settingsStack.topAnchor.constraint(equalTo: settingsCard.topAnchor, constant: 14),
            settingsStack.bottomAnchor.constraint(equalTo: settingsCard.bottomAnchor, constant: -14),
            pathRow.widthAnchor.constraint(equalTo: settingsStack.widthAnchor),
            cardDivider.widthAnchor.constraint(equalTo: settingsStack.widthAnchor),
            stayRow.widthAnchor.constraint(equalTo: settingsStack.widthAnchor)
        ])
        add(settingsCard)

        // Protokoll-Karte
        let logText = programLogs[program.id]
            ?? Launcher.shared.logURL(for: program).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            ?? "Beim Start erscheint hier die Programmausgabe."
        addLogCard(title: "Protokoll", text: logText,
                   openAction: Launcher.shared.logURL(for: program) != nil ? #selector(revealLog) : nil)
    }

    private func addLogCard(title: String, text: String, openAction: Selector?) {
        let card = CardView(radius: 14)
        card.fill = .controlBackgroundColor
        card.border = NSColor.separatorColor.withAlphaComponent(0.6)

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        icon.contentTintColor = .secondaryLabelColor
        icon.setContentHuggingPriority(.required, for: .horizontal)

        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.setContentHuggingPriority(.defaultLow, for: .horizontal)

        var headerViews: [NSView] = [icon, heading]
        if let openAction {
            let openBtn = button("Im Editor öffnen", openAction)
            openBtn.controlSize = .small
            headerViews.append(openBtn)
        }
        let header = NSStackView(views: headerViews)
        header.alignment = .centerY
        header.spacing = 8
        header.translatesAutoresizingMaskIntoConstraints = false

        let sep = HairlineView()

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let log = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        log.drawsBackground = false
        log.isEditable = false
        log.isSelectable = true
        log.isVerticallyResizable = true
        log.isHorizontallyResizable = false
        log.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        log.textContainer?.containerSize = NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude)
        log.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        log.textColor = .labelColor
        log.autoresizingMask = [.width]
        log.textContainer?.widthTracksTextView = true
        log.textContainerInset = NSSize(width: 12, height: 10)
        log.string = text
        scroll.documentView = log
        scroll.heightAnchor.constraint(equalToConstant: 200).isActive = true

        let stack = NSStackView(views: [header, sep, scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            header.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 14),
            header.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -14),
            header.heightAnchor.constraint(equalToConstant: 38),
            sep.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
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
        if outline.clickedRow >= 0 { outline.selectRowIndexes(IndexSet(integer: outline.clickedRow), byExtendingSelection: false) }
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
        [.toggleSidebar, .sidebarTrackingSeparator, Self.addItem, .flexibleSpace, Self.searchItem, Self.settingsItem]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if identifier == .sidebarTrackingSeparator { return NSTrackingSeparatorToolbarItem(identifier: identifier, splitView: split.splitView, dividerIndex: 0) }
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
