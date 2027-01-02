import Cocoa
import ServiceManagement
import ApplicationServices

// Settings window with a sidebar: Setup, General, Context, Personalization, Emoji, Shortcuts,
// Battery, App Settings, Labs, Statistics, About.

final class Flipped: NSView { override var isFlipped: Bool { true } }

/// Retains closures used as control actions.
final class Action: NSObject {
    let f: (NSControl) -> Void
    init(_ f: @escaping (NSControl) -> Void) { self.f = f }
    @objc func fire(_ s: Any?) { if let c = s as? NSControl { f(c) } }
}

func prefsChanged() { NotificationCenter.default.post(name: .ghostyPrefs, object: nil) }

// MARK: - Shortcut recorder

final class ShortcutRecorder: NSStackView {
    let id: String
    let button = NSButton()
    let clear = NSButton()
    var monitor: Any?
    var recordHold: Action?
    var clearHold: Action?

    init(id: String) {
        self.id = id
        super.init(frame: .zero)
        button.bezelStyle = .rounded
        button.widthAnchor.constraint(equalToConstant: 150).isActive = true
        let rh = Action { [weak self] _ in self?.startRecording() }
        recordHold = rh
        button.target = rh
        button.action = #selector(Action.fire(_:))
        clear.title = "✕"
        clear.bezelStyle = .rounded
        let ch = Action { [weak self] _ in
            guard let self else { return }
            Shortcuts.set(self.id, nil)
            self.refresh()
            prefsChanged()
        }
        clearHold = ch
        clear.target = ch
        clear.action = #selector(Action.fire(_:))
        addArrangedSubview(button)
        addArrangedSubview(clear)
        spacing = 4
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        let sc = Shortcuts.get(id)
        button.title = sc?.display ?? "Record Shortcut"
        clear.isHidden = sc == nil
    }

    func startRecording() {
        button.title = "Press keys… (esc cancels)"
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            if let m = self.monitor { NSEvent.removeMonitor(m); self.monitor = nil }
            if e.keyCode != 53 {
                Shortcuts.set(self.id, Shortcut.from(event: e))
                prefsChanged()
            }
            self.refresh()
            return nil
        }
    }
}

// MARK: - Bar chart

final class BarChartView: NSView {
    var data: [(label: String, value: Double)] = [] { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let left: CGFloat = 8, right: CGFloat = 44, top: CGFloat = 10, bottom: CGFloat = 24
        let plot = NSRect(x: left, y: bottom, width: bounds.width - left - right, height: bounds.height - top - bottom)
        let maxV = max(1, data.map { $0.value }.max() ?? 1)
        let step = Self.niceStep(maxV / 3)
        let top3 = step * 3
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.secondaryLabelColor]
        NSColor.separatorColor.setStroke()
        for i in 0...3 {
            let y = plot.minY + plot.height * CGFloat(i) / 3
            let p = NSBezierPath(); p.move(to: NSPoint(x: plot.minX, y: y)); p.line(to: NSPoint(x: plot.maxX, y: y)); p.lineWidth = 0.5; p.stroke()
            NSString(string: Self.fmt(step * Double(i))).draw(at: NSPoint(x: plot.maxX + 6, y: y - 6), withAttributes: attrs)
        }
        guard !data.isEmpty else { return }
        let slot = plot.width / CGFloat(data.count)
        let barW = max(2, min(26, slot * 0.7))
        NSColor.systemBlue.setFill()
        for (i, d) in data.enumerated() {
            let h = plot.height * CGFloat(d.value / max(top3, 1))
            let r = NSRect(x: plot.minX + slot * CGFloat(i) + (slot - barW) / 2, y: plot.minY, width: barW, height: h)
            if d.value > 0 { NSBezierPath(roundedRect: r, xRadius: 1.5, yRadius: 1.5).fill() }
        }
        let every = max(1, Int(ceil(Double(data.count) / Double(max(1, Int(plot.width / 54))))))
        for (i, d) in data.enumerated() where i % every == 0 {
            let s = NSString(string: d.label)
            let w = s.size(withAttributes: attrs).width
            s.draw(at: NSPoint(x: plot.minX + slot * (CGFloat(i) + 0.5) - w / 2, y: 6), withAttributes: attrs)
        }
    }

    static func niceStep(_ raw: Double) -> Double {
        guard raw > 0 else { return 1 }
        let p = pow(10, floor(log10(raw)))
        let f = raw / p
        let n: Double = f <= 1 ? 1 : f <= 2 ? 2 : f <= 5 ? 5 : 10
        return max(1, n * p)
    }
    static func fmt(_ v: Double) -> String { v >= 1000 ? String(format: "%.1fk", v / 1000).replacingOccurrences(of: ".0k", with: "k") : String(Int(v)) }
}

// MARK: - Typing history window

final class HistoryController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let voice: VoiceStore
    let window: NSWindow
    let table = NSTableView()
    let filter = NSPopUpButton()
    var rows: [VoiceEntry] = []
    var holds: [Action] = []
    let count = NSTextField(labelWithString: "")

    init(voice: VoiceStore) {
        self.voice = voice
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 460), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Typing History"
        window.isReleasedWhenClosed = false
        for (id, title, w) in [("date", "Date", 120.0), ("app", "App", 110.0), ("text", "Text", 420.0)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = title; c.width = w
            table.addTableColumn(c)
        }
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let fHold = Action { [weak self] _ in self?.reload() }
        holds.append(fHold)
        filter.target = fHold; filter.action = #selector(Action.fire(_:))

        func button(_ title: String, _ f: @escaping () -> Void) -> NSButton {
            let h = Action { _ in f() }
            holds.append(h)
            return NSButton(title: title, target: h, action: #selector(Action.fire(_:)))
        }
        let delSel = button("Delete Selected") { [weak self] in self?.deleteSelected() }
        let delApp = button("Delete This App's Texts…") { [weak self] in self?.deleteApp() }
        let delAll = button("Delete All…") { [weak self] in self?.deleteAll() }
        let bar = NSStackView(views: [filter, count, NSView(), delSel, delApp, delAll])
        bar.spacing = 8
        bar.translatesAutoresizingMaskIntoConstraints = false
        let cv = window.contentView!
        cv.addSubview(bar); cv.addSubview(scroll)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: cv.leadingAnchor, constant: 12),
            bar.trailingAnchor.constraint(equalTo: cv.trailingAnchor, constant: -12),
            bar.topAnchor.constraint(equalTo: cv.topAnchor, constant: 12),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: cv.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: cv.trailingAnchor, constant: -12),
            scroll.bottomAnchor.constraint(equalTo: cv.bottomAnchor, constant: -12),
        ])
    }

    func show() {
        let apps = Array(Set(voice.entries.map { $0.app })).sorted()
        filter.removeAllItems()
        filter.addItem(withTitle: "All apps")
        filter.addItems(withTitles: apps)
        reload()
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    var selectedApp: String? { filter.indexOfSelectedItem > 0 ? filter.titleOfSelectedItem : nil }

    func reload() {
        rows = voice.entries.reversed().filter { selectedApp == nil || $0.app == selectedApp }
        count.stringValue = "\(rows.count) recorded texts"
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let e = rows[row]
        let t = NSTextField(labelWithString: "")
        t.lineBreakMode = .byTruncatingTail
        switch tableColumn?.identifier.rawValue {
        case "date": t.stringValue = DateFormatter.localizedString(from: e.date, dateStyle: .short, timeStyle: .short)
        case "app": t.stringValue = e.app
        default: t.stringValue = e.text
        }
        return t
    }

    func deleteSelected() {
        let ids = Set(table.selectedRowIndexes.map { rows[$0].id })
        guard !ids.isEmpty else { return }
        voice.delete(ids: ids)
        reload()
    }

    func confirm(_ message: String, _ info: String) -> Bool {
        let a = NSAlert()
        a.messageText = message
        a.informativeText = info
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    func deleteApp() {
        guard let app = selectedApp, confirm("Delete everything recorded in \(app)?", "This can't be undone.") else { return }
        voice.delete(app: app)
        show()
    }

    func deleteAll() {
        guard confirm("Delete all recorded texts?", "\(voice.entries.count) saved sentences will be removed from this Mac. Synced copies on other Macs return on the next sync unless deleted there too.") else { return }
        voice.deleteAll()
        show()
    }
}

// MARK: - Settings

final class SettingsController: NSObject, NSWindowDelegate, NSComboBoxDelegate, NSTextFieldDelegate, NSTextViewDelegate,
                                NSTableViewDataSource, NSTableViewDelegate {
    let voice: VoiceStore
    let facts: FactStore
    let stats: Stats
    let window: NSWindow
    lazy var history = HistoryController(voice: voice)
    var holds: [Action] = []
    var toggleDefaults: [String: Bool] = [:]

    static let pages: [(title: String, symbol: String)] = [
        ("Setup", "checkmark.shield"), ("Test", "checkmark.circle"), ("General", "gearshape"), ("Context", "text.viewfinder"), ("Personalization", "wand.and.stars"),
        ("Emoji", "face.smiling"), ("Shortcuts", "command"), ("Battery", "battery.75"), ("App Settings", "slider.horizontal.3"),
        ("Labs", "flask"), ("Statistics", "chart.bar"), ("About", "info.circle"),
    ]
    let sidebar = NSTableView()
    let content = NSView()
    var pageViews: [String: NSView] = [:]
    var currentPage = "Setup"

    // controls that need updating after creation
    let model = NSComboBox()
    let catalog = NSPopUpButton()
    let installField = NSTextField()
    let url = NSTextField()
    let status = NSTextField(labelWithString: "")
    let delayVal = NSTextField(labelWithString: "")
    let tempVal = NSTextField(labelWithString: "")
    let memoryVal = NSTextField(labelWithString: "")
    let personalizationVal = NSTextField(labelWithString: "")
    let synDelayVal = NSTextField(labelWithString: "")
    let goalDelayVal = NSTextField(labelWithString: "")
    let instructions = NSTextView()
    let appInstructions = NSTextView()
    let resume = NSTextView()
    let statsLabel = NSTextField(labelWithString: "")
    let folderLabel = NSTextField(labelWithString: "No folder chosen")
    let passphrase = NSSecureTextField()
    let syncStatus = NSTextField(labelWithString: "")
    let batteryModel = NSPopUpButton()
    let goalModelPop = NSPopUpButton()
    var installed: [String] = []
    var fillingCatalog = false

    // setup page
    let setupAX = NSTextField(labelWithString: "")
    let setupIM = NSTextField(labelWithString: "")
    let setupModel = NSTextField(labelWithString: "")
    let setupPower = NSTextField(labelWithString: "")
    let setupPredict = NSTextField(labelWithString: "")

    // test page
    let testPerm = NSTextField(wrappingLabelWithString: "")
    let testTap = NSTextField(wrappingLabelWithString: "")
    let testField = NSTextField(wrappingLabelWithString: "")
    let testSuggest = NSTextField(wrappingLabelWithString: "")
    let testModel = NSTextField(wrappingLabelWithString: "")
    var testView: NSTextView?
    var testTimer: Timer?

    // statistics
    let chart = BarChartView()
    let statTotal = NSTextField(labelWithString: "")
    let statAvg = NSTextField(labelWithString: "")
    let statSaved = NSTextField(labelWithString: "")
    let statToday = NSTextField(labelWithString: "")
    let rangePop = NSPopUpButton()
    let groupPop = NSPopUpButton()
    let metricPop = NSPopUpButton()

    // app settings
    let appTable = NSTableView()
    let appSearch = NSSearchField()
    let appDetail = NSStackView()
    var appIDs: [String] = []
    var selectedAppID: String?

    static let defaultInstructions = "Write in a friendly, professional and empathetic voice. Keep your sentences short, concise and readable."

    init(voice: VoiceStore, stats: Stats, facts: FactStore) {
        self.voice = voice
        self.stats = stats
        self.facts = facts
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 660), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Ghost Writer"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 760, height: 520)
        buildChrome()
        NotificationCenter.default.addObserver(forName: .ghostyShowPage, object: nil, queue: .main) { [weak self] n in
            if let p = n.object as? String { self?.select(page: p) }
        }
    }

    // MARK: chrome

    func buildChrome() {
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("p"))
        col.width = 160
        sidebar.addTableColumn(col)
        sidebar.headerView = nil
        sidebar.rowHeight = 30
        sidebar.style = .sourceList
        sidebar.dataSource = self
        sidebar.delegate = self
        let sideScroll = NSScrollView()
        sideScroll.documentView = sidebar
        sideScroll.hasVerticalScroller = false
        sideScroll.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        let cv = window.contentView!
        cv.addSubview(sideScroll)
        cv.addSubview(content)
        NSLayoutConstraint.activate([
            sideScroll.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
            sideScroll.topAnchor.constraint(equalTo: cv.topAnchor),
            sideScroll.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
            sideScroll.widthAnchor.constraint(equalToConstant: 190),
            content.leadingAnchor.constraint(equalTo: sideScroll.trailingAnchor),
            content.trailingAnchor.constraint(equalTo: cv.trailingAnchor),
            content.topAnchor.constraint(equalTo: cv.topAnchor),
            content.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
        ])
        sidebar.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === sidebar ? Self.pages.count : appIDs.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === sidebar {
            let p = Self.pages[row]
            let cell = NSTableCellView()
            let img = NSImageView(image: NSImage(systemSymbolName: p.symbol, accessibilityDescription: p.title) ?? NSImage())
            img.contentTintColor = .controlAccentColor
            let l = NSTextField(labelWithString: p.title)
            let s = NSStackView(views: [img, l]); s.spacing = 8
            s.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(s)
            s.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true
            s.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6).isActive = true
            return cell
        }
        let id = appIDs[row]
        let cell = NSTableCellView()
        let name = NSTextField(labelWithString: AppNames.name(id))
        name.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let sub = NSTextField(labelWithString: AppPrefs.subtitle(id, enabledByDefault: flag("enabledByDefault", true), legacyDisabled: false))
        sub.font = NSFont.systemFont(ofSize: 11)
        sub.textColor = .secondaryLabelColor
        let s = NSStackView(views: [name, sub]); s.orientation = .vertical; s.alignment = .leading; s.spacing = 1
        s.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(s)
        s.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true
        s.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6).isActive = true
        return cell
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { tableView === sidebar ? 30 : 40 }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let t = notification.object as? NSTableView else { return }
        if t === sidebar {
            let r = sidebar.selectedRow
            if r >= 0 { showPage(Self.pages[r].title) }
        } else if t === appTable {
            saveAppInstruction()
            let r = appTable.selectedRow
            selectedAppID = r >= 0 && r < appIDs.count ? appIDs[r] : nil
            rebuildAppDetail()
        }
    }

    func select(page: String) {
        if let i = Self.pages.firstIndex(where: { $0.title == page }) { sidebar.selectRowIndexes([i], byExtendingSelection: false) }
    }

    func showPage(_ title: String) {
        currentPage = title
        content.subviews.forEach { $0.removeFromSuperview() }
        let v = pageViews[title] ?? buildPage(title)
        pageViews[title] = v
        v.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: content.leadingAnchor), v.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            v.topAnchor.constraint(equalTo: content.topAnchor), v.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        syncToggles(v)
        refresh(page: title)
    }

    /// Pages are built once, and some settings appear on two of them, so re-read each switch when its page is shown.
    func syncToggles(_ view: NSView) {
        if let sw = view as? NSSwitch, let key = sw.identifier?.rawValue, let def = toggleDefaults[key] { sw.state = flag(key, def) ? .on : .off }
        view.subviews.forEach(syncToggles)
    }

    func refresh(page: String) {
        switch page {
        case "Setup": refreshSetup()
        case "Test": startTestTimer(); refreshTest()
        case "General": loadModels()
        case "Labs": loadModels()
        case "Battery":
            loadModels()
            setupPower.stringValue = Power.onBattery ? "You're currently running on battery. These settings are active now." : "You're plugged in. These settings apply when you run on battery."
        case "App Settings": rebuildAppList()
        case "Statistics": refreshStats()
        case "Personalization": updateLabels()
        default: break
        }
    }

    func buildPage(_ title: String) -> NSView {
        switch title {
        case "Setup": return setupPage()
        case "Test": return testPage()
        case "General": return generalPage()
        case "Context": return contextPage()
        case "Personalization": return personalizationPage()
        case "Emoji": return emojiPage()
        case "Shortcuts": return shortcutsPage()
        case "Battery": return batteryPage()
        case "App Settings": return appSettingsPage()
        case "Labs": return labsPage()
        case "Statistics": return statisticsPage()
        default: return aboutPage()
        }
    }

    // MARK: building blocks

    func action(_ f: @escaping (NSControl) -> Void) -> Action { let a = Action(f); holds.append(a); return a }

    func bind(_ c: NSControl, _ f: @escaping (NSControl) -> Void) {
        let a = action(f)
        c.target = a
        c.action = #selector(Action.fire(_:))
    }

    func label(_ s: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = .labelColor, width: CGFloat = 520) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = NSFont.systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.preferredMaxLayoutWidth = width
        l.isSelectable = false
        return l
    }

    func section(_ s: String) -> NSView { label(s, size: 12, weight: .semibold, color: .secondaryLabelColor) }

    /// A settings row: title and description on the left, control on the right.
    func row(_ title: String, _ desc: String? = nil, _ control: NSView? = nil) -> NSView {
        var left: [NSView] = [label(title, width: 380)]
        if let d = desc { left.append(label(d, size: 11, color: .secondaryLabelColor, width: 380)) }
        let l = NSStackView(views: left)
        l.orientation = .vertical; l.alignment = .leading; l.spacing = 3
        l.widthAnchor.constraint(equalToConstant: 380).isActive = true
        var views: [NSView] = [l]
        if let c = control { views.append(c) }
        let h = NSStackView(views: views)
        h.alignment = .top; h.spacing = 16
        return h
    }

    func toggleRow(_ title: String, _ desc: String?, key: String, def: Bool) -> NSView {
        let sw = NSSwitch()
        sw.state = flag(key, def) ? .on : .off
        bind(sw) { c in defaults.set((c as! NSSwitch).state == .on, forKey: key); prefsChanged() }
        sw.identifier = NSUserInterfaceItemIdentifier(key)
        toggleDefaults[key] = def
        return row(title, desc, sw)
    }

    func popupRow(_ title: String, _ desc: String?, items: [String], selected: Int, onChange: @escaping (Int) -> Void) -> NSView {
        let p = NSPopUpButton()
        p.addItems(withTitles: items)
        p.selectItem(at: max(0, min(items.count - 1, selected)))
        bind(p) { c in onChange((c as! NSPopUpButton).indexOfSelectedItem); prefsChanged() }
        return row(title, desc, p)
    }

    func sliderRow(_ title: String, _ desc: String?, key: String, def: Double, min: Double, max: Double, valueLabel: NSTextField, ticks: Int = 0,
                   format: @escaping (Double) -> String) -> NSView {
        let s = NSSlider(value: dbl(key, def), minValue: min, maxValue: max, target: nil, action: nil)
        if ticks > 0 { s.numberOfTickMarks = ticks; s.allowsTickMarkValuesOnly = true }
        s.widthAnchor.constraint(equalToConstant: 140).isActive = true
        valueLabel.stringValue = format(s.doubleValue)
        valueLabel.widthAnchor.constraint(equalToConstant: 64).isActive = true
        bind(s) { c in
            let v = (c as! NSSlider).doubleValue
            defaults.set(ticks > 0 ? v.rounded() : v, forKey: key)
            valueLabel.stringValue = format(v)
            prefsChanged()
        }
        let st = NSStackView(views: [s, valueLabel]); st.spacing = 8
        return row(title, desc, st)
    }

    func button(_ title: String, _ f: @escaping () -> Void) -> NSButton {
        let b = NSButton(title: title, target: nil, action: nil)
        bind(b) { _ in f() }
        return b
    }

    func page(_ views: [NSView]) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        for v in views { stack.addArrangedSubview(v) }
        let doc = Flipped()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 24),
            stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -22),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: doc.trailingAnchor, constant: -24),
        ])
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = doc
        doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        return scroll
    }

    func textBox(_ tv: NSTextView, height: CGFloat, width: CGFloat = 520) -> NSScrollView {
        tv.isRichText = false
        tv.font = NSFont.systemFont(ofSize: 12)
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.delegate = self
        tv.isVerticallyResizable = true
        tv.textContainerInset = NSSize(width: 4, height: 4)
        let sv = NSScrollView()
        sv.documentView = tv
        sv.hasVerticalScroller = true
        sv.borderType = .bezelBorder
        sv.translatesAutoresizingMaskIntoConstraints = false
        sv.widthAnchor.constraint(equalToConstant: width).isActive = true
        sv.heightAnchor.constraint(equalToConstant: height).isActive = true
        return sv
    }

    /// Default / On / Off popup for one per-app field.
    func tri(_ title: String, _ desc: String, id: String, field: String) -> NSView {
        let p = NSPopUpButton()
        p.addItems(withTitles: ["Default", "On", "Off"])
        p.selectItem(at: [Tri.dflt, .on, .off].firstIndex(of: AppPrefs.get(id, field)) ?? 0)
        bind(p) { [weak self] c in
            let i = (c as! NSPopUpButton).indexOfSelectedItem
            AppPrefs.set(id, field, [Tri.dflt, .on, .off][i])
            self?.appTable.reloadData()
            if let s = self?.selectedAppID, let r = self?.appIDs.firstIndex(of: s) { self?.appTable.selectRowIndexes([r], byExtendingSelection: false) }
            prefsChanged()
        }
        return row(title, desc, p)
    }

    // MARK: pages

    func setupPage() -> NSView {
        for l in [setupAX, setupIM, setupModel] { l.font = NSFont.systemFont(ofSize: 13, weight: .medium) }
        let openAX = button("Open Privacy Settings") {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        }
        let openIM = button("Open Privacy Settings") {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
        }
        let kb = button("Open Keyboard Settings") {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
        }
        return page([
            section("Permissions"),
            row("Accessibility", "Lets Ghost Writer read the text around your caret and show suggestions. Add Ghost Writer under Privacy & Security → Accessibility (newer macOS may list it as “System & App Protection Override”).", setupAX),
            openAX,
            row("Input Monitoring", "Lets Ghost Writer see the Tab key (and your other shortcuts) so it can accept a suggestion.", setupIM),
            openIM,
            section("AI model"),
            row("Model", "Ghost Writer runs the model on this Mac. The first launch downloads the one that fits. Nothing you type is sent away.", setupModel),
            section("Optional"),
            row("macOS inline predictive text", "macOS can show its own gray suggestions in Notes, Mail and TextEdit, which clashes with Ghost Writer's blue ones. To turn it off:\n1. Click “Open Keyboard Settings”.\n2. Scroll to Text Input and click Edit… next to Input Sources.\n3. Switch off “Show inline predictive text”, then click Done.\nStatus is checked below; press “Check again” after changing it.", kb),
            setupPredict,
            toggleRow("Clipboard context", "Let suggestions use what you last copied. Processed locally, never stored.", key: "clipboard", def: false),
            button("Check again") { [weak self] in self?.refreshSetup() },
        ])
    }

    // MARK: test page

    func testPage() -> NSView {
        for l in [testPerm, testTap, testField, testSuggest, testModel] {
            l.font = NSFont.systemFont(ofSize: 13, weight: .medium)
            l.preferredMaxLayoutWidth = 330
            l.maximumNumberOfLines = 3
        }
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 520, height: 150))
        tv.isRichText = false
        tv.font = NSFont.systemFont(ofSize: 15)
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isAutomaticTextCompletionEnabled = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        if #available(macOS 14.0, *) { tv.inlinePredictionType = .no }
        tv.textContainerInset = NSSize(width: 6, height: 6)
        tv.string = ""
        testView = tv
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = tv
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.widthAnchor.constraint(equalToConstant: 520).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 150).isActive = true
        tv.autoresizingMask = [.width]
        let runModel = button("Run model test") { [weak self] in self?.runModelTest() }
        let clear = button("Clear box") { [weak self] in self?.testView?.string = ""; self?.testView?.window?.makeFirstResponder(self?.testView) }
        let btns = NSStackView(views: [runModel, clear]); btns.spacing = 8
        return page([
            section("Is Ghost Writer working?"),
            row("Permissions", "Accessibility and Input Monitoring.", testPerm),
            row("Key listener", "Ghost Writer must see your key presses to accept suggestions with Tab.", testTap),
            row("Reads the text box", "What Ghost Writer last read from the field you were typing in.", testField),
            row("Last suggestion", "The newest suggestion or spelling fix it produced.", testSuggest),
            row("Model", "Press “Run model test” to ask the model for a completion right now.", testModel),
            btns,
            section("Try it here"),
            label("Click in the box and type the lines below. This box turns off macOS's own suggestions so you only see Ghost Writer.\n• “Thank you for your email. I wanted to follow up on the” — pause. A blue suggestion should appear; Tab takes one word, ` takes the rest.\n• “I will recieve the package tommorow ” — the misspelled word gets a red highlight; Tab fixes it.", size: 12, color: .secondaryLabelColor),
            scroll,
        ])
    }

    func startTestTimer() {
        guard testTimer == nil else { return }
        testTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            guard let self, self.currentPage == "Test", self.window.isVisible else { return }
            self.refreshTest()
        }
    }

    func ago(_ d: Date) -> String {
        let s = Int(-d.timeIntervalSinceNow)
        return d == .distantPast ? "never" : s < 2 ? "just now" : s < 120 ? "\(s)s ago" : "\(s / 60) min ago"
    }

    func refreshTest() {
        let ax = AXIsProcessTrusted(), im = CGPreflightListenEventAccess()
        testPerm.stringValue = (ax ? "✅ Accessibility" : "⚠️ Accessibility missing") + "  ·  " + (im ? "✅ Input Monitoring" : "⚠️ Input Monitoring missing")
        testTap.stringValue = Live.tapOK ? "✅ Running. \(Live.keys) key presses seen, last \(ago(Live.lastKey))" : "⚠️ Not running. Grant both permissions on the Setup page, then reopen Ghost Writer"
        if Live.lastFieldAt == .distantPast {
            testField.stringValue = "⚠️ Nothing read yet. Click in a text box and type a few letters"
        } else {
            testField.stringValue = "✅ \(Live.lastApp): “…\(Live.lastField.replacingOccurrences(of: "\n", with: " "))” (\(ago(Live.lastFieldAt)))"
        }
        testSuggest.stringValue = Live.lastSuggestionAt == .distantPast ? "None yet" : "“\(Live.lastSuggestion)” (\(ago(Live.lastSuggestionAt)))"
    }

    func runModelTest() {
        testModel.stringValue = "Asking the model…"
        let model = modelName()
        var pc = PromptContext(prefix: "Thank you for your email. I wanted to follow up on the")
        pc.appName = "Ghost Writer test"
        let p = Prompt.build(pc, model: model)
        let t0 = Date()
        _ = LLM.generate(model: model, baseURL: modelURL(), prompt: p.prompt, stops: p.stops,
                         numPredict: 24, temperature: 0.2, timeout: 60) { [weak self] raw in
            DispatchQueue.main.async {
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                guard let raw, let text = Clean.completion(raw, prefix: pc.prefix) else {
                    self?.testModel.stringValue = raw == nil ? "⚠️ No answer. Is \(model) downloaded? (\(ms) ms)" : "⚠️ The model answered but nothing usable (\(ms) ms)"
                    return
                }
                self?.testModel.stringValue = "✅ \(model) answered in \(ms) ms: “…the\(text)”"
            }
        }
    }

    func refreshSetup() {
        let ax = AXIsProcessTrusted(), im = CGPreflightListenEventAccess()
        setupAX.stringValue = ax ? "✅ Granted" : "⚠️ Not granted"
        setupIM.stringValue = im ? "✅ Granted" : "⚠️ Not granted"
        let pred = CFPreferencesCopyAppValue("NSAutomaticInlinePredictionEnabled" as CFString, kCFPreferencesAnyApplication) as? Bool ?? true
        setupPredict.stringValue = pred ? "⚠️ macOS inline predictive text is ON. Turn it off with the steps above." : "✅ macOS inline predictive text is off"
        setupPredict.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        setupModel.stringValue = "Checking…"
        let base = modelURL()
        let want = modelName()
        guard let u = URL(string: base + "/api/tags") else { return }
        URLSession.shared.dataTask(with: u) { [weak self] data, _, _ in
            let names = ((try? JSONSerialization.jsonObject(with: data ?? Data()) as? [String: Any])?["models"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
            DispatchQueue.main.async {
                guard let names else { self?.setupModel.stringValue = "⚠️ The model server isn't answering"; return }
                self?.setupModel.stringValue = ModelCatalog.isInstalled(names, tag: want) ? "✅ \(want) ready" : "⚠️ \(want) not downloaded"
            }
        }.resume()
    }

    func generalPage() -> NSView {
        catalog.widthAnchor.constraint(equalToConstant: 280).isActive = true
        fillCatalog(installed: installed)
        bind(catalog) { [weak self] c in
            guard self?.fillingCatalog != true else { return }
            let p = c as! NSPopUpButton
            guard let tag = p.selectedItem?.representedObject as? String else { return }
            defaults.set(tag, forKey: "GHOSTY_MODEL")
            defaults.set(true, forKey: "catalogPicked")
            self?.model.stringValue = tag
        }
        url.delegate = self
        url.widthAnchor.constraint(equalToConstant: 200).isActive = true
        url.stringValue = modelURL()
        url.placeholderString = ModelHome.managed
        installField.placeholderString = "another tag"
        installField.widthAnchor.constraint(equalToConstant: 130).isActive = true
        status.textColor = .secondaryLabelColor
        let m = NSStackView(views: [catalog, button("Download") { [weak self] in self?.downloadSelected() }, button("Refresh") { [weak self] in self?.loadModels() }]); m.spacing = 8
        let i = NSStackView(views: [installField, button("Download") { [weak self] in self?.installModel() }]); i.spacing = 8
        let login = NSSwitch()
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        bind(login) { [weak self] c in
            do {
                if (c as! NSSwitch).state == .on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                self?.status.stringValue = "Launch at login failed: \(error.localizedDescription)"
                (c as! NSSwitch).state = SMAppService.mainApp.status == .enabled ? .on : .off
            }
        }
        let lengthRow = popupRow("Maximum completion length", "Controls how long generated completions can be. Medium is recommended: longer completions are slower and more likely to drift from your intent. “Current word only” finishes the word you're typing and never suggests the next one.",
                                 items: Length.allCases.map { $0.title }, selected: Length.allCases.firstIndex(of: Length.current) ?? 2) { i in
            defaults.set(Length.allCases[i].rawValue, forKey: "length")
        }
        let reveal = button("Reveal in Finder") {
            let dir = Paths.dir.appendingPathComponent("models")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            NSWorkspace.shared.activateFileViewerSelecting([dir])
        }
        return page([
            row("Launch Ghost Writer at login", nil, login),
            toggleRow("Show menu bar icon", "Display the Ghost Writer icon in the menu bar for quick access to settings and statistics. Opening Ghost Writer again always shows Settings.", key: "menuBarIcon", def: true),
            toggleRow("Show accessory button", "Display a small floating button in text fields that gives quick access to Ghost Writer's menu.", key: "accessory", def: true),
            section("AI Settings"),
            row("AI model", "The same list Cotypist offers. A check mark means it is on this Mac. A model that needs more memory than this Mac has says so. Qwen 3 4B is the one that keeps up here.", m),
            row("Other model", "A model tag from the Ollama library, if you want one that is not in the list.", i),
            row("Model server", "Ghost Writer runs its own. Change this only to use a server you already run.", url),
            status,
            row("Model files", "Open the folder containing downloaded models.", reveal),
            section("Completion Settings"),
            toggleRow("Enable completions by default", "When off, completions stay off in every app except those you turn on in App Settings.", key: "enabledByDefault", def: true),
            toggleRow("Complete inside existing text", "Normally Ghost Writer suggests only at the end of a line you haven't finished writing yet. Turn this on to also get suggestions when there is still text after the cursor on the same line.", key: "midline", def: true),
            lengthRow,
            sliderRow("Wait before suggesting", "How long you pause before Ghost Writer asks the model.", key: "delay", def: 0.2, min: 0.1, max: 1.0, valueLabel: delayVal) { String(format: "%.2fs", $0) },
            sliderRow("Creativity", "Higher values give more varied wording.", key: "temperature", def: 0.2, min: 0, max: 1, valueLabel: tempVal) { String(format: "%.2f", $0) },
            toggleRow("Fix spelling with the next-word key", "Highlight misspelled words in red as you write, and fix them with the same key that takes the next suggested word (Tab by default). Press it again to fix the next one. Covers the word you're typing and the finished words before it.", key: "autocorrect", def: true),
            toggleRow("Highlight misspellings earlier in the text", "Also mark finished words earlier in what you've written, not just the word you're on. Only works in apps that let Ghost Writer replace text through Accessibility. With this off, only the current word is marked.", key: "markTypos", def: true),
            toggleRow("Finish the word you're typing", "After three letters of a longer word, offer the rest of it straight away. Words you write often come first.", key: "wordComplete", def: true),
            toggleRow("Ease off when the Mac is busy", "When the Mac is overloaded and your model has become slow to answer, only finish the word you're typing or the sentence you're copying from the screen until things calm down. Click the menu bar icon to see whether this is happening.", key: "busyBackoff", def: true),
            toggleRow("Show the key hint", "Show a small “tab” chip next to suggestions.", key: "showHint", def: true),
            button("Reset to defaults") { [weak self] in self?.resetDefaults() },
        ])
    }

    func contextPage() -> NSView {
        resume.string = defaults.string(forKey: "resume") ?? ""
        return page([
            section("Résumé"),
            label("Paste a résumé here. In a short field labeled Institution, School, Employer, or a similar fact, Ghost Writer offers the matching line from it. The text stays on this Mac. The model sees the first 1,800 characters.", size: 11, color: .secondaryLabelColor),
            textBox(resume, height: 140),
            label("A short answer you finish in a field is remembered with the app, the window, and the text beside it, and offered again when a field asks for the same kind of fact.", size: 11, color: .secondaryLabelColor),
            section("Screen Context"),
            toggleRow("Use text in the window for context", "Ghost Writer reads other text visible in the window (through Accessibility, no screen recording needed) to understand what you're replying to. Processed locally and never stored or sent anywhere.", key: "screenAware", def: true),
            toggleRow("Use text from my other open windows", "Also read text from the other windows visible on your screen (a chat you're replying to, an email, a document) so suggestions fit what you're working on. Read through Accessibility, processed locally by your own model, never stored or sent anywhere. Password managers and apps where recording is off are skipped.", key: "otherWindows", def: true),
            toggleRow("Read the screen", "Ghost Writer reads the text around the field when it is about to suggest, and takes a wider picture when you start typing after a pause, scroll or switch apps. It reads that text on this Mac. When you retype a sentence that is on screen, it offers the rest of it. Pictures are never saved or sent anywhere. Password managers and apps where recording is off are left out. Needs Screen Recording permission (System Settings, Privacy & Security), then quit and reopen Ghost Writer.", key: "screenOCR", def: true),
            section("Clipboard Settings"),
            toggleRow("Use clipboard for context", "Ghost Writer reads your clipboard when it suggests completions, to understand what you're working with. Processed locally, never stored or sent anywhere.", key: "clipboard", def: false),
        ])
    }

    func personalizationPage() -> NSView {
        instructions.string = defaults.string(forKey: "instructions") ?? ""
        let reset = button("Reset to Default") { [weak self] in
            self?.instructions.string = Self.defaultInstructions
            self?.saveTexts()
        }
        let del = button("Delete learned data…") { [weak self] in self?.deleteLearned() }
        let hist = button("Show Typing History") { [weak self] in self?.history.show() }
        let rec = NSStackView(views: [hist, del]); rec.spacing = 8
        return page([
            section("Predictions"),
            popupRow("Style", "How suggestions sound. The first choice follows only your saved writing; the others lean towards that way of writing.",
                     items: WritingStyle.allCases.map { $0.title }, selected: WritingStyle.allCases.firstIndex(of: .current) ?? 0) {
                defaults.set(WritingStyle.allCases[$0].rawValue, forKey: "style")
            },
            popupRow("How readily to suggest", "Whether to wait until the model is fairly sure of the next word, or offer a guess as often as possible.",
                     items: Eagerness.allCases.map { $0.title }, selected: Eagerness.allCases.firstIndex(of: .current) ?? 1) {
                defaults.set(Eagerness.allCases[$0].rawValue, forKey: "eagerness")
            },
            section("Typing History"),
            toggleRow("Record your writing for personalization", "Ghost Writer remembers sentences you complete so suggestions match your own words and phrases. Everything is stored only on this Mac, never sent anywhere. You can switch recording off per app in App Settings. Not recommended if you handle particularly sensitive information.", key: "learn", def: true),
            sliderRow("Remember writing for", "Saved sentences older than this are no longer shown to the model.", key: "memoryDays", def: 7, min: 1, max: 60, valueLabel: memoryVal) { "\(Int($0.rounded())) days" },
            toggleRow("Record text even when you accept no suggestion", "Also keeps the sentences you type yourself in fields Ghost Writer monitors, for a fuller picture of your writing. When off, Ghost Writer records only text where you accepted a completion.", key: "recordAll", def: false),
            sliderRow("Personalize word choice", "Uses your typing history to favor the words and phrases you prefer. Subtle at lower values; too high may occasionally suggest a less fitting word.", key: "personalization", def: 3, min: 0, max: 5, valueLabel: personalizationVal, ticks: 6) {
                ["Off", "Minimal", "Gentle", "Balanced", "Strong", "Max"][Int($0.rounded())]
            },
            row("Recorded texts", "Browse or delete what Ghost Writer has learned.", rec),
            statsLabel,
            section("Custom AI Instructions"),
            label("Describe how Ghost Writer should write: your job, the kinds of text you write, your tone. A few hundred words is plenty.", size: 11, color: .secondaryLabelColor),
            textBox(instructions, height: 110),
            reset,
        ])
    }

    func emojiPage() -> NSView {
        let skins = ["Neutral 👋", "Light 👋🏻", "Medium-light 👋🏼", "Medium 👋🏽", "Medium-dark 👋🏾", "Dark 👋🏿"]
        return page([
            toggleRow("Enable emoji suggestions", "Show emoji suggestions when typing “:”. Type after it to filter (for example :sweat_smile).", key: "emoji", def: true),
            toggleRow("Suggest emoji from emoticons", "Also suggest an emoji when you type common text emoticons like :-) ;-) :( or <3.", key: "emoticons", def: true),
            section("Emoji Customization"),
            popupRow("Preferred skin tone", "Applied to emoji that support skin tone modifiers.", items: skins, selected: Int(dbl("skinTone", 0))) { defaults.set(Double($0), forKey: "skinTone") },
            toggleRow("Include neutral variant", "Also suggest the neutral (default) variant alongside your preferred skin tone.", key: "emojiNeutral", def: false),
            popupRow("Preferred gender", "Applies to people emoji that have separate male/female variants (for example shrugging or facepalming).", items: ["Gender-Neutral 🧑", "Man 👨", "Woman 👩"], selected: Int(dbl("emojiGender", 0))) { defaults.set(Double($0), forKey: "emojiGender") },
        ])
    }

    func shortcutsPage() -> NSView {
        let esc = popupRow("When you press Escape", "Only changes what Escape does while a suggestion is showing. Once it clears a suggestion, a second press goes to the app.",
                           items: ["Pause completions for a few seconds", "Just dismiss the suggestion"], selected: setting("escape", "pause") == "pause" ? 0 : 1) {
            defaults.set($0 == 0 ? "pause" : "dismiss", forKey: "escape")
        }
        let punct = popupRow("Include trailing punctuation", "Whether accepting also inserts a trailing comma or period. Left-out punctuation stays in the suggestion, so pressing either shortcut again inserts it.",
                             items: PunctMode.allCases.map { $0.title }, selected: PunctMode.allCases.firstIndex(of: PunctMode.current) ?? 1) {
            defaults.set(PunctMode.allCases[$0].rawValue, forKey: "punct")
        }
        let reset = button("Reset shortcuts to defaults") { [weak self] in
            for id in Shortcuts.defaultsByID.keys { Shortcuts.reset(id) }
            self?.pageViews["Shortcuts"] = nil
            self?.showPage("Shortcuts")
            prefsChanged()
        }
        func sc(_ title: String, _ desc: String, _ id: String) -> NSView { row(title, desc, ShortcutRecorder(id: id)) }
        return page([
            sc("Complete only the next word", "Often only a completion's first few words reflect what you want. Press this key repeatedly to insert just those words, then resume typing until you get the next matching completion. ⌥ with this key accepts everything.", "nextWord"),
            toggleRow("Include trailing space", "Accepting a single word also inserts the space after it, so you can type the next word right away.", key: "trailingSpace", def: false),
            sc("Trigger full completion", "Accepts the entire completion at once. We recommend the key above Tab (often ` or §, depending on your keyboard layout).", "full"),
            punct,
            esc,
            sc("Force-activate completions", "In some cases Ghost Writer can't detect that you've started typing. Invoke this shortcut to ask for a suggestion right now. It also works while on battery with “only on demand” enabled.", "force"),
            sc("Temporarily toggle completions in the current app", "Quickly turns completions off for five minutes in the current application, or back on if they're currently disabled.", "toggleApp"),
            sc("Toggle completions globally", "Disables completions everywhere until you press the shortcut again.", "toggleGlobal"),
            sc("Show alternative words", "Offers other words for the one you just typed (or synonyms for a selection). Press the matching number to insert one.", "alternatives"),
            reset,
        ])
    }

    func batteryPage() -> NSView {
        setupPower.textColor = .secondaryLabelColor
        batteryModel.widthAnchor.constraint(equalToConstant: 160).isActive = true
        bind(batteryModel) { c in
            let p = c as! NSPopUpButton
            defaults.set(p.indexOfSelectedItem <= 0 ? "" : (p.titleOfSelectedItem ?? ""), forKey: "batteryModel")
        }
        return page([
            setupPower,
            section("On Battery Power"),
            toggleRow("Only show completions on demand", "On battery, Ghost Writer doesn't start showing completions on its own. Bring them up exactly where they're most useful with the force-activate shortcut (Shortcuts).", key: "batteryOnDemand", def: false),
            row("Use a smaller model", "A lighter model draws less power and responds faster, at some cost to completion quality.", batteryModel),
            toggleRow("Generate slightly shorter completions", "Shorter completions are quicker to generate, which reduces power draw.", key: "batteryShorter", def: false),
        ])
    }

    func labsPage() -> NSView {
        let alt = popupRow("Show alternative suggestions", "Offer other words for the one you just typed below the cursor, after a short delay or when you press the shortcut (Shortcuts → Show alternative words). Press the matching number to insert one. Meant for the occasional writer's block, not for choosing a word on every keystroke.",
                           items: ["Don't show", "After a short delay", "Only with shortcut"], selected: ["off": 0, "auto": 1, "shortcut": 2][setting("altMode", "shortcut")] ?? 2) {
            defaults.set(["off", "auto", "shortcut"][$0], forKey: "altMode")
        }
        let syn = popupRow("Suggest synonyms for selected words", "Select a word or short phrase to see contextual synonyms below it, either automatically after a moment or when you press the shortcut; press the matching number to replace the selection.",
                           items: ["Don't show", "After selecting text", "Only with shortcut"], selected: ["off": 0, "auto": 1, "shortcut": 2][setting("synMode", "auto")] ?? 1) {
            defaults.set(["off", "auto", "shortcut"][$0], forKey: "synMode")
        }
        goalModelPop.widthAnchor.constraint(equalToConstant: 160).isActive = true
        bind(goalModelPop) { c in
            let p = c as! NSPopUpButton
            defaults.set(p.indexOfSelectedItem <= 0 ? "" : (p.titleOfSelectedItem ?? ""), forKey: "goalModel")
        }
        let goalModelRow = row("Model for goal ideas", "Goal ideas work best with a larger, more careful model than quick inline completions. Slower to answer, but only runs after a pause.", goalModelPop)
        let goal = toggleRow("Goal ideas in AI chat boxes", "While you draft a message to Claude, ChatGPT, Gemini or a coding agent in the terminal, pause for a moment and Ghost Writer works out your goal from your draft and the conversation on screen, then offers up to three sentence starters for details you haven't given yet (your situation, constraints, the output you want). Press 1, 2 or 3 to insert one, then keep typing or let Ghost Writer finish it. Turn it on for other apps under App Settings.", key: "goalAssist", def: true)
        let folder = NSStackView(views: [folderLabel, button("Choose folder…") { [weak self] in self?.chooseFolder() }]); folder.spacing = 8
        passphrase.widthAnchor.constraint(equalToConstant: 200).isActive = true
        passphrase.delegate = self
        passphrase.stringValue = Keychain.get(account: "sync") ?? ""
        folderLabel.stringValue = defaults.string(forKey: "syncFolder") ?? "No folder chosen"
        syncStatus.textColor = .secondaryLabelColor
        return page([
            label("Labs collects experimental features that work well enough to ship. They might not be as polished as the rest.", size: 12, color: .secondaryLabelColor),
            goal,
            goalModelRow,
            sliderRow("Pause before goal ideas", "How long you stop typing before the ideas appear.", key: "goalDelay", def: 1.7, min: 0.8, max: 4, valueLabel: goalDelayVal) { String(format: "%.1f s", $0) },
            alt,
            syn,
            sliderRow("Delay before showing synonyms", "How long a selection has to stay unchanged before Ghost Writer looks up synonyms.", key: "synDelay", def: 1.5, min: 0.5, max: 4, valueLabel: synDelayVal) { String(format: "%.1f s", $0) },
            row("Look up synonyms with shortcut", "Optionally press this while a word is selected to show synonyms immediately.", ShortcutRecorder(id: "synonyms")),
            section("Sync between Macs"),
            label("Pick a folder both Macs can see (for example inside iCloud Drive) and use the same passphrase on each. Learned sentences and short answers are encrypted before they are written there. Settings stay on this Mac.", size: 11, color: .secondaryLabelColor),
            row("Shared folder", nil, folder),
            row("Passphrase", nil, passphrase),
            button("Sync now") { [weak self] in self?.syncNow() },
            syncStatus,
        ])
    }

    func statisticsPage() -> NSView {
        rangePop.addItems(withTitles: ["Last 7 Days", "Last 30 Days", "Last 90 Days", "Last 12 Months", "All Time"])
        rangePop.selectItem(at: 1)
        groupPop.addItems(withTitles: StatsGroup.allCases.map { $0.rawValue })
        metricPop.addItems(withTitles: StatsMetric.allCases.map { $0.rawValue })
        for p in [rangePop, groupPop, metricPop] { bind(p) { [weak self] _ in self?.refreshStats() } }
        chart.translatesAutoresizingMaskIntoConstraints = false
        chart.widthAnchor.constraint(equalToConstant: 560).isActive = true
        chart.heightAnchor.constraint(equalToConstant: 240).isActive = true
        func box(_ t: String, _ v: NSTextField) -> NSView {
            v.font = NSFont.systemFont(ofSize: 22, weight: .semibold)
            let s = NSStackView(views: [label(t, size: 11, color: .secondaryLabelColor, width: 200), v]); s.orientation = .vertical; s.alignment = .leading; s.spacing = 2
            return s
        }
        func pop(_ t: String, _ p: NSPopUpButton) -> NSView {
            let s = NSStackView(views: [label(t, size: 11, color: .secondaryLabelColor, width: 200), p]); s.orientation = .vertical; s.alignment = .leading; s.spacing = 2
            return s
        }
        let controls = NSStackView(views: [pop("Time Range", rangePop), pop("Group By", groupPop), pop("Metric", metricPop)]); controls.spacing = 20
        let totals = NSStackView(views: [box("Total", statTotal), box("Daily Average (Active Days)", statAvg), box("Estimated Time Saved", statSaved)]); totals.spacing = 36
        return page([
            section("Today's Activity"), statToday,
            section("Completion Statistics"),
            controls, chart, totals,
            button("Reset statistics…") { [weak self] in
                let a = NSAlert(); a.messageText = "Reset all statistics?"; a.addButton(withTitle: "Reset"); a.addButton(withTitle: "Cancel")
                if a.runModal() == .alertFirstButtonReturn { self?.stats.reset(); self?.refreshStats(); prefsChanged() }   // updates the menu bar count
            },
        ])
    }

    func refreshStats() {
        let ranges: [Int?] = [7, 30, 90, 365, nil]
        let range = ranges[max(0, rangePop.indexOfSelectedItem)]
        let group = StatsGroup.allCases[max(0, groupPop.indexOfSelectedItem)]
        let metric = StatsMetric.allCases[max(0, metricPop.indexOfSelectedItem)]
        let source = metric == .completions ? stats.accepts : stats.days
        let b = Stats.buckets(days: source, range: range, group: group)
        let scale = metric == .minutes ? 1.0 / Stats.typingWPM : 1.0
        chart.data = b.map { ($0.label, Double($0.value) * scale) }
        let active = stats.days.values.filter { $0 > 0 }
        statTotal.stringValue = "\(metric == .completions ? stats.totalCompletions : stats.total)"
        statAvg.stringValue = active.isEmpty ? "0" : "\(stats.total / active.count)"
        let mins = Double(stats.total) / Stats.typingWPM
        statSaved.stringValue = mins < 1 ? "< 1 min" : mins < 60 ? "≈\(Int(mins)) min" : String(format: "≈%.1f hours", mins / 60)
        statToday.stringValue = stats.todayCompletions == 0 ? "No completions recorded today" : "\(stats.todayCompletions) completions · \(stats.today) words today"
    }

    func aboutPage() -> NSView {
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.widthAnchor.constraint(equalToConstant: 72).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 72).isActive = true
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        return page([
            icon,
            label("Ghost Writer \(v)", size: 20, weight: .semibold),
            label("Free, local, system-wide AI autocomplete for macOS. Ghost Writer is an independent app made for personal use. It isn't affiliated with any other autocomplete product.", size: 12, color: .secondaryLabelColor),
            section("Privacy"),
            label("Suggestions come from a model Ghost Writer runs on this Mac. Ghost Writer has no accounts, no telemetry and no servers. What you write, what you accept and your statistics stay in ~/Library/Application Support/Ghosty. Sync between Macs is optional, end-to-end encrypted with your passphrase, and goes only to a folder you choose.", size: 12),
            button("Reveal data folder") { NSWorkspace.shared.open(Paths.dir) },
        ])
    }

    // MARK: app settings page

    func appSettingsPage() -> NSView {
        appSearch.placeholderString = "Search"
        bind(appSearch) { [weak self] _ in self?.rebuildAppList() }
        appTable.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("a")))
        appTable.headerView = nil
        appTable.dataSource = self
        appTable.delegate = self
        let sc = NSScrollView()
        sc.documentView = appTable
        sc.hasVerticalScroller = true
        sc.borderType = .bezelBorder
        let btns = NSStackView(views: [button("Add App…") { [weak self] in self?.addApp() },
                                       button("Add Domain…") { [weak self] in self?.addDomain() },
                                       button("History…") { [weak self] in self?.history.show() }])
        btns.spacing = 6
        let left = NSStackView(views: [appSearch, sc, btns]); left.orientation = .vertical; left.alignment = .leading; left.spacing = 8
        sc.widthAnchor.constraint(equalToConstant: 230).isActive = true
        appSearch.widthAnchor.constraint(equalToConstant: 230).isActive = true
        appDetail.orientation = .vertical
        appDetail.alignment = .leading
        appDetail.spacing = 14
        let detailDoc = Flipped()
        detailDoc.translatesAutoresizingMaskIntoConstraints = false
        appDetail.translatesAutoresizingMaskIntoConstraints = false
        detailDoc.addSubview(appDetail)
        NSLayoutConstraint.activate([
            appDetail.leadingAnchor.constraint(equalTo: detailDoc.leadingAnchor, constant: 8),
            appDetail.topAnchor.constraint(equalTo: detailDoc.topAnchor, constant: 4),
            appDetail.bottomAnchor.constraint(equalTo: detailDoc.bottomAnchor, constant: -12),
            appDetail.trailingAnchor.constraint(lessThanOrEqualTo: detailDoc.trailingAnchor),
        ])
        let detailScroll = NSScrollView()
        detailScroll.documentView = detailDoc
        detailScroll.hasVerticalScroller = true
        detailScroll.drawsBackground = false
        detailDoc.widthAnchor.constraint(equalTo: detailScroll.contentView.widthAnchor).isActive = true
        let wrapper = NSView()
        left.translatesAutoresizingMaskIntoConstraints = false
        detailScroll.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(left)
        wrapper.addSubview(detailScroll)
        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 20),
            left.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 20),
            left.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -16),
            detailScroll.leadingAnchor.constraint(equalTo: left.trailingAnchor, constant: 14),
            detailScroll.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -16),
            detailScroll.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 20),
            detailScroll.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -16),
        ])
        return wrapper
    }

    func rebuildAppList() {
        var ids = Set<String>()
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular {
            if let id = a.bundleIdentifier, id != Bundle.main.bundleIdentifier { ids.insert(id); AppNames.set(id, a.localizedName ?? id) }
        }
        for k in AppPrefs.all.keys { ids.insert(k) }
        for k in AppPrefs.builtinOff.keys { ids.insert(k) }
        let q = appSearch.stringValue.lowercased()
        let sorted = ids.sorted { AppNames.name($0).lowercased() < AppNames.name($1).lowercased() }
        appIDs = sorted.filter { q.isEmpty || AppNames.name($0).lowercased().contains(q) }
        appTable.reloadData()
        if let s = selectedAppID, let i = appIDs.firstIndex(of: s) { appTable.selectRowIndexes([i], byExtendingSelection: false) }
        else { selectedAppID = nil; rebuildAppDetail() }
    }

    func rebuildAppDetail() {
        appDetail.arrangedSubviews.forEach { appDetail.removeArrangedSubview($0); $0.removeFromSuperview() }
        guard let id = selectedAppID else {
            appDetail.addArrangedSubview(label("Choose an app or site on the left to change how Ghost Writer behaves there.", color: .secondaryLabelColor, width: 400))
            return
        }
        let isSite = id.hasPrefix("domain:")
        let title = label(AppNames.name(id) + (isSite ? " (site)" : ""), size: 18, weight: .semibold, width: 300)
        let remove = button("Remove Custom Overrides…") { [weak self] in
            AppPrefs.all[id] = nil
            var m = defaults.dictionary(forKey: "appInstructions") as? [String: String] ?? [:]
            m[id] = nil
            defaults.set(m, forKey: "appInstructions")
            if isSite { self?.selectedAppID = nil }
            self?.rebuildAppList()
            self?.rebuildAppDetail()
            prefsChanged()
        }
        let head = NSStackView(views: [title, remove]); head.spacing = 12
        let map = defaults.dictionary(forKey: "appInstructions") as? [String: String] ?? [:]
        appInstructions.string = map[id] ?? ""
        let where_ = isSite ? "site" : "app"
        var views: [NSView] = [head,
            section("Completions"),
            tri("Enable completions", "When off, completions are turned off in this \(where_). Useful for apps with their own autocomplete (IDEs), password managers, or places where completions aren't needed.", id: id, field: "enabled"),
            tri("Complete inside existing text", "Show completions even when there is text after the cursor on the same line.", id: id, field: "midline"),
            tri("Enable autocorrect", "Offer a correction when the word you're typing might contain a typo. Covers only the current word.", id: id, field: "autocorrect"),
            tri("Disable Tab key", "Don't use Tab to accept completions here. Turn this on where Tab indents text or switches between form fields.", id: id, field: "disableTab"),
            tri("Goal ideas", "Offer numbered ideas to add after a pause. On by default in AI chat apps, chat sites and coding-agent terminals; turn it on here for anywhere else.", id: id, field: "goalAssist"),
            tri("Record my writing", "Whether Ghost Writer remembers what you write here for personalization.", id: id, field: "record"),
        ]
        if !isSite {
            views.append(section("Troubleshooting"))
            views.append(tri("Improve compatibility with this app", "If suggestions don't get inserted properly here, try this. Ghost Writer will paste (⌘V) instead of typing characters, and restore your clipboard afterwards.", id: id, field: "compat"))
        }
        views.append(section("Custom Instructions"))
        views.append(label("Additional instructions for the AI when completing text here, such as a preferred language, writing style, or domain terminology. These add to your Personalization instructions.", size: 11, color: .secondaryLabelColor, width: 400))
        views.append(textBox(appInstructions, height: 90, width: 400))
        for v in views { appDetail.addArrangedSubview(v) }
    }

    func saveAppInstruction() {
        guard let id = selectedAppID else { return }
        var map = defaults.dictionary(forKey: "appInstructions") as? [String: String] ?? [:]
        let t = appInstructions.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { map[id] = nil } else { map[id] = t }
        defaults.set(map, forKey: "appInstructions")
    }

    func addApp() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.application]
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.prompt = "Add"
        guard p.runModal() == .OK, let u = p.url, let b = Bundle(url: u), let id = b.bundleIdentifier else { return }
        AppNames.set(id, (b.infoDictionary?["CFBundleDisplayName"] as? String) ?? (b.infoDictionary?["CFBundleName"] as? String) ?? u.deletingPathExtension().lastPathComponent)
        if !AppPrefs.hasCustom(id) { AppPrefs.set(id, "enabled", .on) }
        selectedAppID = id
        appSearch.stringValue = ""
        rebuildAppList()
    }

    func addDomain() {
        let alert = NSAlert()
        alert.messageText = "Add a website"
        alert.informativeText = "Enter the site's host, like mail.google.com. These settings apply while that page is open in your browser."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let host = field.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        guard !host.isEmpty else { return }
        let id = "domain:" + host
        AppPrefs.set(id, "enabled", .on)
        selectedAppID = id
        appSearch.stringValue = ""
        rebuildAppList()
    }

    // MARK: lifecycle

    func show(page: String? = nil) {
        if sidebar.selectedRow < 0 { sidebar.selectRowIndexes([0], byExtendingSelection: false) }
        if let p = page { select(page: p) } else { refresh(page: currentPage) }
        if !window.isVisible { window.center() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { saveTexts() }

    func updateLabels() {
        statsLabel.stringValue = "Learned so far: \(voice.entries.count) sentences · \(facts.entries.count) short answers · \(stats.total) words completed"
    }

    func saveTexts() {
        defaults.set(instructions.string, forKey: "instructions")
        // The text view is empty until the Context page is built. Saving before that would wipe a résumé.
        if pageViews["Context"] != nil { defaults.set(resume.string, forKey: "resume") }
        saveAppInstruction()
    }

    // MARK: actions

    func fillCatalog(installed names: [String]) {
        let gb = ModelCatalog.memoryGB()
        let selected = (catalog.selectedItem?.representedObject as? String) ?? modelName()
        fillingCatalog = true
        defer { fillingCatalog = false }
        catalog.removeAllItems()
        for m in ModelCatalog.all {
            catalog.addItem(withTitle: ModelCatalog.title(m, memoryGB: gb, installed: ModelCatalog.isInstalled(names, tag: m.tag)))
            catalog.lastItem?.representedObject = m.tag
        }
        if ModelCatalog.model(tag: selected) == nil, !selected.isEmpty {
            catalog.addItem(withTitle: selected)
            catalog.lastItem?.representedObject = selected
        }
        if let i = catalog.itemArray.firstIndex(where: { ($0.representedObject as? String) == selected }) {
            catalog.selectItem(at: i)
        }
    }

    func loadModels() {
        status.stringValue = "Checking the model server…"
        let typed = url.stringValue.trimmingCharacters(in: .whitespaces)
        let base = typed.isEmpty ? modelURL() : typed
        guard let u = URL(string: base + "/api/tags") else { status.stringValue = "Invalid URL"; return }
        URLSession.shared.dataTask(with: u) { [weak self] data, _, _ in
            let names = ((try? JSONSerialization.jsonObject(with: data ?? Data()) as? [String: Any])?["models"] as? [[String: Any]])?
                .compactMap { $0["name"] as? String }
            DispatchQueue.main.async {
                guard let self else { return }
                if let names {
                    self.installed = names
                    self.fillCatalog(installed: names)
                    self.status.stringValue = "Connected. \(names.count) model(s) on this Mac."
                    let choices = ModelCatalog.all.map { $0.tag } + names
                    let cur = setting("batteryModel", "")
                    self.batteryModel.removeAllItems()
                    self.batteryModel.addItem(withTitle: "Same as usual")
                    self.batteryModel.addItems(withTitles: choices)
                    if !cur.isEmpty { self.batteryModel.selectItem(withTitle: cur) }
                    let gm = setting("goalModel", "")
                    self.goalModelPop.removeAllItems()
                    self.goalModelPop.addItem(withTitle: "Same as usual")
                    self.goalModelPop.addItems(withTitles: choices)
                    if !gm.isEmpty { self.goalModelPop.selectItem(withTitle: gm) }
                } else {
                    self.fillCatalog(installed: [])
                    self.status.stringValue = "Can't reach the model server."
                }
            }
        }.resume()
    }

    func downloadSelected() {
        let tag = catalog.selectedItem?.representedObject as? String ?? modelName()
        defaults.set(tag, forKey: "GHOSTY_MODEL")
        defaults.set(true, forKey: "catalogPicked")
        downloadTag(tag)
    }

    func installModel() {
        let name = installField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        defaults.set(name, forKey: "GHOSTY_MODEL")
        defaults.set(true, forKey: "catalogPicked")
        downloadTag(name)
    }

    func downloadTag(_ name: String) {
        status.stringValue = "Downloading \(name)… this can take a few minutes."
        LLM.pull(model: name, baseURL: modelURL()) { [weak self] ok in
            DispatchQueue.main.async {
                self?.status.stringValue = ok ? "Installed \(name)." : "Couldn't download \(name)."
                if ok { self?.loadModels() }
            }
        }
    }

    func resetDefaults() {
        let keys = ["GHOSTY_MODEL", "GHOSTY_URL", "delay", "temperature", "showHint", "length", "midline", "enabledByDefault", "menuBarIcon", "accessory",
                    "autocorrect", "markTypos", "wordComplete", "busyBackoff"]
        for k in keys { defaults.removeObject(forKey: k) }
        pageViews["General"] = nil
        showPage("General")
        prefsChanged()
    }

    func deleteLearned() {
        let alert = NSAlert()
        alert.messageText = "Delete everything Ghost Writer learned?"
        alert.informativeText = "This removes \(voice.entries.count) saved sentences and \(facts.entries.count) short answers from this Mac. Copies in a sync folder come back on the next sync unless you delete them there too."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { voice.deleteAll(); facts.deleteAll(); updateLabels() }
    }

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.canCreateDirectories = true
        p.prompt = "Use folder"
        if p.runModal() == .OK, let u = p.url {
            defaults.set(u.path, forKey: "syncFolder")
            folderLabel.stringValue = u.path
        }
    }

    func syncNow() {
        guard let path = defaults.string(forKey: "syncFolder") else { syncStatus.stringValue = "Choose a folder first."; return }
        let pass = passphrase.stringValue
        guard !pass.isEmpty else { syncStatus.stringValue = "Enter a passphrase first."; return }
        Keychain.set(pass, account: "sync")
        syncStatus.stringValue = "Syncing…"
        DispatchQueue.global().async { [weak self] in
            guard let self else { return }
            let msg: String
            do {
                let n = try Sync.syncNow(store: self.voice, folder: URL(fileURLWithPath: path), passphrase: pass, facts: self.facts)
                msg = "Synced. \(n) new sentence(s) from the other Mac."
            } catch SyncError.badPassphrase { msg = "Wrong passphrase for that folder's data." }
            catch { msg = "Sync failed: \(error)" }
            DispatchQueue.main.async { self.syncStatus.stringValue = msg; self.updateLabels() }
        }
    }

    // MARK: delegates

    func comboBoxSelectionDidChange(_ notification: Notification) {
        if let m = model.objectValueOfSelectedItem as? String { defaults.set(m, forKey: "GHOSTY_MODEL"); defaults.set(true, forKey: "catalogPicked") }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        let u = url.stringValue.trimmingCharacters(in: .whitespaces)
        if u.isEmpty || u == ModelHome.managed { defaults.removeObject(forKey: "GHOSTY_URL") }
        else { defaults.set(u, forKey: "GHOSTY_URL") }
        if !passphrase.stringValue.isEmpty { Keychain.set(passphrase.stringValue, account: "sync") }
    }

    func textDidChange(_ notification: Notification) { saveTexts() }
}
