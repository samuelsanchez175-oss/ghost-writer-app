import Cocoa
import ApplicationServices

// Ghost Writer: free, local, system-wide AI autocomplete for macOS.
// Reads the text around your caret via Accessibility, asks a local Ollama model for a
// continuation and shows it as ghost text. Engine.swift holds the testable logic.

let ownMarker: Int64 = 0x47484F53  // tags keystrokes we synthesise ourselves
let tabKey: Int64 = 48, escKey: Int64 = 53, backspaceKey: Int64 = 51, spaceKey: Int64 = 49
let digitKeys: [Int64: Int] = [18: 0, 19: 1, 20: 2, 21: 3, 23: 4]

// MARK: - Overlay

enum OverlayStyle { case inline, pill, list }

final class Overlay {
    let panel: NSPanel
    let label = NSTextField(labelWithString: "")
    let chip = NSTextField(labelWithString: "tab")
    let container = NSView()
    var marks: [NSPanel] = []
    static let suggestionBlue = NSColor(calibratedRed: 0.20, green: 0.48, blue: 1.0, alpha: 1.0)

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        label.lineBreakMode = .byClipping
        label.maximumNumberOfLines = 0
        label.isBordered = false
        label.drawsBackground = false
        chip.font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        chip.textColor = Overlay.suggestionBlue.withAlphaComponent(0.85)
        chip.alignment = .center
        chip.wantsLayer = true
        chip.layer?.cornerRadius = 4
        chip.layer?.borderWidth = 0.5
        chip.layer?.borderColor = Overlay.suggestionBlue.withAlphaComponent(0.55).cgColor
        container.wantsLayer = true
        container.addSubview(label)
        container.addSubview(chip)
        panel.contentView = container
    }

    func show(_ text: String, at caret: CGRect, style: OverlayStyle = .inline, hint: String? = "tab") {
        let boxed = style != .inline
        label.textColor = style == .list ? NSColor.labelColor : Overlay.suggestionBlue
        let size = boxed ? 13 : max(11, min(28, caret.height * 0.78))
        label.font = NSFont.systemFont(ofSize: size)
        label.stringValue = text
        label.sizeToFit()

        let showChip = style != .list && hint != nil && flag("showHint", true)
        chip.isHidden = !showChip
        if showChip { chip.stringValue = hint!; chip.sizeToFit() }
        let chipW = showChip ? chip.frame.width + 10 : 0, chipH: CGFloat = 14
        let pad: CGFloat = boxed ? 7 : 0
        let h = max(label.frame.height, showChip ? chipH : 0) + pad * 2
        let w = label.frame.width + (showChip ? 8 + chipW : 2) + pad * 2

        container.layer?.backgroundColor = boxed ? NSColor.windowBackgroundColor.cgColor : NSColor.clear.cgColor
        container.layer?.cornerRadius = boxed ? 8 : 0
        container.layer?.borderWidth = boxed ? 0.5 : 0
        container.layer?.borderColor = NSColor.separatorColor.cgColor

        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let lineY = primaryH - (caret.origin.y + caret.height)  // bottom of the caret line in Cocoa coordinates
        var frame: NSRect
        switch style {
        case .inline: frame = NSRect(x: caret.maxX + 1, y: lineY + (caret.height - h) / 2, width: w, height: h)
        case .pill:   frame = NSRect(x: caret.maxX, y: lineY - h - 3, width: w, height: h)
        case .list:   frame = NSRect(x: caret.minX, y: lineY - h - 3, width: w, height: h)
        }
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: frame.minX, y: frame.midY)) }) {
            frame.size.width = min(frame.width, screen.frame.maxX - frame.minX - 4)
        }
        panel.setFrame(frame, display: true)
        container.frame = NSRect(origin: .zero, size: frame.size)
        label.frame.origin = NSPoint(x: pad, y: (h - label.frame.height) / 2)
        chip.frame = NSRect(x: pad + label.frame.width + 6, y: (h - chipH) / 2, width: chipW, height: chipH)
        panel.orderFrontRegardless()
    }

    private func makeMark() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .screenSaver
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.22).cgColor
        v.layer?.cornerRadius = 3
        v.layer?.borderWidth = 1
        v.layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.75).cgColor
        p.contentView = v
        return p
    }

    /// Highlights misspelled words in red. Rects are in AX (top-left origin) coordinates.
    func showMarks(_ rects: [CGRect]) {
        while marks.count < rects.count { marks.append(makeMark()) }
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        for (i, p) in marks.enumerated() {
            guard i < rects.count else { p.orderOut(nil); continue }
            let rect = rects[i]
            let r = NSRect(x: rect.minX - 2, y: primaryH - rect.maxY - 1, width: rect.width + 4, height: rect.height + 2)
            p.setFrame(r, display: true)
            p.contentView?.frame = NSRect(origin: .zero, size: r.size)
            p.orderFrontRegardless()
        }
    }

    func hide() { panel.orderOut(nil); for p in marks { p.orderOut(nil) } }
    var isVisible: Bool { panel.isVisible }
}

// MARK: - Suggestions

struct Suggestion {
    enum Kind { case completion, emoji, typo }
    var kind: Kind
    var display: String
    var insert: String
    var erase: Int = 0
    var markRect: CGRect? = nil   // misspelled word to highlight in red (AX coordinates)
}

struct Picker {
    var items: [String]
    var erase: Int
    var trailing: String
    var isIdea = false
}

/// Chrome, Electron apps and other Chromium shells only expose their web text fields to Accessibility once an assistive
/// app asks for it. Without this Ghost Writer can't read what you type in browsers, Slack, Claude, VS Code and the like.
func enableWebAccessibility(_ a: NSRunningApplication) {
    guard a.processIdentifier != getpid(), a.bundleIdentifier != nil else { return }
    let el = AXUIElementCreateApplication(a.processIdentifier)
    AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, kCFBooleanTrue)
}

// MARK: - Floating accessory button

final class AccessoryButton {
    let panel: NSPanel
    let button = NSButton()
    var onClick: (() -> Void)?

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 24, height: 24), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let icon = NSImage(systemSymbolName: "text.cursor", accessibilityDescription: "Ghost Writer")
        button.image = icon
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.cornerRadius = 12
        button.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.92).cgColor
        button.layer?.borderWidth = 0.5
        button.layer?.borderColor = NSColor.separatorColor.cgColor
        button.contentTintColor = .secondaryLabelColor
        button.frame = NSRect(x: 0, y: 0, width: 24, height: 24)
        button.target = self
        button.action = #selector(clicked)
        panel.contentView = button
    }

    @objc func clicked() { onClick?() }

    /// True when nothing clickable (button, link, field, image…) sits under `r` (AX coordinates, top-left origin).
    static func isFree(_ r: CGRect) -> Bool {
        let blocking: Set<String> = ["AXButton", "AXMenuButton", "AXPopUpButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXTextField",
                                     "AXTextArea", "AXComboBox", "AXSlider", "AXImage", "AXToolbar", "AXTabGroup", "AXMenuItem", "AXDisclosureTriangle"]
        let sys = AXUIElementCreateSystemWide()
        for p in [CGPoint(x: r.midX, y: r.midY), CGPoint(x: r.minX + 2, y: r.minY + 2), CGPoint(x: r.maxX - 2, y: r.minY + 2),
                  CGPoint(x: r.minX + 2, y: r.maxY - 2), CGPoint(x: r.maxX - 2, y: r.maxY - 2)] {
            var el: AXUIElement?
            guard AXUIElementCopyElementAtPosition(sys, Float(p.x), Float(p.y), &el) == .success, let e = el else { continue }
            var pid: pid_t = 0
            AXUIElementGetPid(e, &pid)
            if pid == getpid() { continue }
            if let role = axAttr(e, kAXRoleAttribute as String) as? String, blocking.contains(role) { return false }
        }
        return true
    }

    /// Placed just outside the field's top-right corner, slid left (or moved below) until nothing clickable is underneath.
    private var placedFor: (frame: CGRect, at: Date)?

    func show(fieldFrame f: CGRect) {
        if let p = placedFor, p.frame == f, Date().timeIntervalSince(p.at) < 5 { return }
        placedFor = (f, Date())
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let size: CGFloat = 24, gap: CGFloat = 4
        var candidates: [CGRect] = []
        for row in [f.minY - size - gap, f.maxY + gap] {
            for i in 0..<10 { candidates.append(CGRect(x: f.maxX - size - CGFloat(i) * 30, y: row, width: size, height: size)) }
        }
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: f.maxX - 12, y: primaryH - f.minY)) }) ?? NSScreen.main
        for c in candidates {
            if let sc = screen {
                let cocoaY = primaryH - c.maxY
                guard c.minX >= sc.frame.minX + 2, c.maxX <= sc.frame.maxX - 2, cocoaY >= sc.frame.minY, cocoaY + size <= sc.frame.maxY else { continue }
            }
            if !AccessoryButton.isFree(c) { continue }
            panel.setFrameOrigin(NSPoint(x: c.minX, y: primaryH - c.maxY))
            panel.orderFrontRegardless()
            return
        }
        hide()   // nowhere clear to sit: stay out of the way
    }

    func hide() { placedFor = nil; panel.orderOut(nil) }
}

extension Notification.Name {
    static let ghostyPrefs = Notification.Name("GhostyPrefsChanged")
    static let ghostyShowPage = Notification.Name("GhostyShowPage")
}

// MARK: - Controller

final class Controller: NSObject, NSMenuDelegate {
    let overlay = Overlay()
    let accessory = AccessoryButton()
    let voice = VoiceStore(dir: Paths.dir)
    // Reading the facts key can sit on a keychain password dialog. The menu item has to exist before that.
    lazy var facts = FactStore(dir: Paths.dir)
    let stats = Stats(dir: Paths.dir)
    var task: URLSessionDataTask?
    var generation = 0
    var suggestion: Suggestion?
    var live: LiveSuggestion?     // the model's suggestion, possibly still being written
    var liveID = 0
    var completionCache = CompletionCache()
    var cacheAsk: CompletionCache.Ask?
    let otherWindows = OtherWindows()
    let screenReader = ScreenReader()
    var askedForScreen = false
    var startedOllama = false
    var fetchingModel = false
    var fetchAttempts = 0
    var warmed = false
    var modelChecks = 0
    var askedModelAt: Date?       // set until the model's first words arrive
    let screenQueue = DispatchQueue(label: "ghosty.screen-text", qos: .userInitiated)
    var awaitingShow = false      // the rest of a suggestion is about to be redrawn, so keys already act on it
    var picker: Picker?
    var debounce: DispatchWorkItem?
    var askAgain: (([String]) -> Void)?
    var quickWork: DispatchWorkItem?
    var loggedTapFailure = false
    var loadGate = LoadGate()
    var modelReachable = true
    var missingModel: String?
    var statusLine: NSMenuItem!
    var healthTimer: Timer?
    var healthTicks = 0
    let gate = KeyGate()
    var seenKeys = 0
    var altWork: DispatchWorkItem?
    var goalWork: DispatchWorkItem?
    var tap: CFMachPort?
    var enabled = true
    var pausedUntil: Date?
    var tempOverride: [String: (on: Bool, until: Date)] = [:]
    var statusItem: NSStatusItem!
    var toggleItem: NSMenuItem!
    var appItem: NSMenuItem!
    var disabledMenuItem: NSMenuItem!
    var statsItem: NSMenuItem!
    lazy var settingsWindow = SettingsController(voice: voice, stats: stats, facts: facts)
    var lastOtherApp: NSRunningApplication?
    var syncTimer: Timer?

    // learning buffer: accepted text gets recorded once the user is done with a suggestion
    var acceptedBuffer = ""
    var acceptedPrefix = ""
    var suggestionPrefix = ""
    var suggestionLabel = ""
    var suggestionWindow = ""
    var suggestionNearby = ""
    var suggestionApp = ""
    var suggestionAppID = ""
    var suggestionDomain: String?
    var factWork: DispatchWorkItem?
    var lastUnreadable = ""
    struct EarlierTypo { let location: Int; let length: Int; let replacement: String; let rect: CGRect }
    var earlier: [EarlierTypo] = []
    var earlierRects: [CGRect] { earlier.map { $0.rect } }
    var earlierElement: AXUIElement?
    var earlierCaret = 0
    var marksVisible = false
    var lastGoalLen = 0   // draft length when ideas were last shown, so they don't nag after every pause

    func start() {
        AppNames.migrateLegacy()
        adoptCatalog()
        // Never wait long on an app that is slow to answer Accessibility questions.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)
        ModelRunner.start()
        setupMenu()
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(opts)
        if !trusted { NSLog("Ghost Writer: waiting for Accessibility permission") }
        Diag.write("start trusted=\(trusted) inputMonitoring=\(CGPreflightListenEventAccess()) post=\(CGPreflightPostEventAccess())")
        installTap()
        // The screen may be read only after the user has paused; offer what it showed then.
        screenReader.onNewText = { [weak self] in
            guard let self, self.enabled, self.suggestion == nil, self.picker == nil, self.live?.typed.isEmpty != false,
                  self.pausedUntil.map({ $0 < Date() }) != false, Date().timeIntervalSince(Live.lastKey) < 5 else { return }
            self.finishWord(self.generation)
        }
        accessory.onClick = { [weak self] in self?.popMenuFromAccessory() }
        NotificationCenter.default.addObserver(forName: .ghostyPrefs, object: nil, queue: .main) { [weak self] _ in self?.prefsChanged() }
        prefsChanged()
        syncTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in self?.syncIfConfigured() }
        syncIfConfigured()
        healthTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.healthTicks += 1
            if self.healthTicks % 6 == 0 { self.checkModel() }
            self.refreshStatus()
        }
        refreshStatus()
        checkModel()
        scheduleBlink()
    }

    func prefsChanged() {
        statusItem.isVisible = flag("menuBarIcon", true)
        refreshStatus()
        if !flag("accessory", true) { accessory.hide() }
        // Ask macOS for Screen Recording when the option is switched on; the user answers the prompt.
        if flag("screenOCR", true), !ScreenReader.allowed, !askedForScreen { askedForScreen = true; _ = CGRequestScreenCaptureAccess() }
        if !flag("screenOCR", true) { askedForScreen = false }
    }

    func syncIfConfigured() {
        guard let path = defaults.string(forKey: "syncFolder"), let pass = Keychain.get(account: "sync"), !pass.isEmpty else { return }
        DispatchQueue.global().async { [weak self] in
            guard let self else { return }
            do {
                let n = try Sync.syncNow(store: self.voice, folder: URL(fileURLWithPath: path), passphrase: pass, facts: self.facts)
                NSLog("Ghost Writer: sync ok (%d new)", n)
            } catch { NSLog("Ghost Writer: sync failed: %@", "\(error)") }
        }
    }

    // MARK: menu

    var isBusy: Bool {
        flag("busyBackoff", true) && loadGate.update(load: LoadGate.currentLoad, cores: ProcessInfo.processInfo.activeProcessorCount)
    }

    /// scaleNone left this item at zero width once the count lived inside the image.
    func showMenuImage(_ image: NSImage) {
        statusItem.length = image.size.width
        statusItem.button?.image = image
    }

    /// The fluffy speech bubble, sized for the menu bar, with its eyes open and shut.
    lazy var menuMascot: NSImage? = mascotFrame("menubar")
    lazy var menuMascotBlink: NSImage? = mascotFrame("menubar-blink")
    var showingMascot = false
    var menuBlinking = false

    func mascotFrame(_ name: String) -> NSImage? {
        guard let art = Bundle.main.url(forResource: name, withExtension: "png").flatMap({ NSImage(contentsOf: $0) }) else { return nil }
        let size = NSSize(width: art.size.width / art.size.height * 16, height: 16)
        let img = NSImage(size: size, flipped: false) { rect in
            art.draw(in: rect)
            return true
        }
        img.accessibilityDescription = "Ghost Writer"
        return img
    }

    /// Blinks now and then, at uneven intervals, unless the Mac is set to reduce motion.
    func scheduleBlink() {
        DispatchQueue.main.asyncAfter(deadline: .now() + .random(in: 3...8)) { [weak self] in
            guard let self else { return }
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, self.showingMascot, let shut = self.menuMascotBlink {
                self.menuBlinking = true
                self.showMenuImage(MenuPlatter.image(icon: shut, count: WordCount.short(self.stats.total)))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
                    guard let self, self.menuBlinking else { return }
                    self.menuBlinking = false
                    self.refreshStatus()
                }
            }
            self.scheduleBlink()
        }
    }

    func refreshStatus() {
        let front = frontApp()
        let health = Health.of(enabled: enabled, permitted: Live.tapOK && AXIsProcessTrusted(), busy: isBusy,
                               modelReachable: modelReachable, missingModel: missingModel,
                               unreadableApp: !front.id.isEmpty && lastUnreadable == front.id ? front.name : nil)
        // The mascot while all is well; a plain symbol when something needs saying. Both sit on the dark capsule.
        let count = WordCount.short(stats.total)
        showingMascot = false
        if health.showsMascot, let mascot = menuMascot {
            showingMascot = true
            showMenuImage(MenuPlatter.image(icon: mascot, count: count))
        } else if let symbol = MenuPlatter.symbol(health.symbol) {
            showMenuImage(MenuPlatter.image(icon: symbol, count: count))
        }
        statusItem.button?.title = ""
        statusItem.button?.toolTip = "Ghost Writer: \(health.message)"
        if fetchingModel {
            let name = ModelCatalog.model(tag: modelName())?.name ?? modelName()
            statusLine?.title = "Downloading \(name)…"
        } else {
            statusLine?.title = health.message
        }
    }

    /// The old default was whatever Ollama happened to have. The catalog pick replaces that once.
    func adoptCatalog() {
        if defaults.bool(forKey: "catalogPicked") { return }
        let saved = defaults.string(forKey: "GHOSTY_MODEL")
        if saved == nil || saved == "qwen2.5:3b" {
            defaults.set(ModelCatalog.recommended(memoryGB: ModelCatalog.memoryGB()), forKey: "GHOSTY_MODEL")
        }
        if let u = defaults.string(forKey: "GHOSTY_URL"),
           ModelHome.baseURL(env: [:], saved: u) == ModelHome.managed {
            defaults.removeObject(forKey: "GHOSTY_URL")
        }
        defaults.set(true, forKey: "catalogPicked")
    }

    /// Asks the packaged server which models it has. A missing model that fits this Mac is downloaded.
    func checkModel() {
        guard let url = URL(string: modelURL() + "/api/tags") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        let wanted = modelName()
        URLSession.shared.dataTask(with: req) { [weak self] data, _, err in
            let list = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["models"] as? [[String: Any]]
            let names = list?.compactMap { $0["name"] as? String }
            DispatchQueue.main.async {
                guard let self else { return }
                self.modelReachable = err == nil && names != nil
                if !self.modelReachable {
                    ModelRunner.start()
                    self.modelChecks += 1
                    if self.modelChecks < 8 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.checkModel() }
                    }
                    self.missingModel = wanted
                    self.refreshStatus()
                    return
                }
                let have = names.map { ModelCatalog.isInstalled($0, tag: wanted) } ?? false
                self.missingModel = have ? nil : wanted
                self.refreshStatus()
                if have, !self.warmed {
                    self.warmed = true
                    LLM.generate(model: wanted, baseURL: modelURL(), prompt: "Hi", stops: [], numPredict: 1, temperature: 0, timeout: 120) { _ in }
                }
                let gb = ModelCatalog.memoryGB()
                if !have, !self.fetchingModel, self.fetchAttempts < 2, ModelCatalog.shouldFetch(wanted, memoryGB: gb) {
                    self.fetchingModel = true
                    self.fetchAttempts += 1
                    self.statusLine?.title = "Downloading \(ModelCatalog.model(tag: wanted)?.name ?? wanted)…"
                    LLM.pull(model: wanted, baseURL: modelURL()) { [weak self] ok in
                        DispatchQueue.main.async {
                            guard let self else { return }
                            self.fetchingModel = false
                            if ok { self.warmed = false }
                            self.checkModel()
                        }
                    }
                }
            }
        }.resume()
    }

    func setupMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageOnly
        statusItem.button?.imageScaling = .scaleProportionallyDown
        let menu = NSMenu()
        statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        menu.addItem(statusLine)
        menu.addItem(.separator())
        toggleItem = NSMenuItem(title: "Enabled", action: #selector(toggle), keyEquivalent: "")
        toggleItem.target = self
        toggleItem.state = .on
        menu.addItem(toggleItem)
        appItem = NSMenuItem(title: "Disable in this app", action: #selector(toggleCurrentApp), keyEquivalent: "")
        appItem.target = self
        menu.addItem(appItem)
        disabledMenuItem = NSMenuItem(title: "Apps with completions off", action: nil, keyEquivalent: "")
        disabledMenuItem.submenu = NSMenu()
        menu.addItem(disabledMenuItem)
        menu.addItem(.separator())
        statsItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        menu.addItem(statsItem)
        let sx = NSMenuItem(title: "Statistics…", action: #selector(openStatistics), keyEquivalent: "")
        sx.target = self
        menu.addItem(sx)
        let st = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        st.target = self
        menu.addItem(st)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Ghost Writer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.delegate = self
        statusItem.menu = menu
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            if let a = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               a.bundleIdentifier != Bundle.main.bundleIdentifier {
                if let old = self?.lastOtherApp?.bundleIdentifier { RecentApps.touch(old) }
                if let new = a.bundleIdentifier { RecentApps.touch(new) }
                self?.lastOtherApp = a
                self?.dismiss()
                self?.screenReader.screenMoved()
                enableWebAccessibility(a)
                if flag("otherWindows", true), self?.isBusy == false { self?.otherWindows.refresh(frontPID: a.processIdentifier) }
                if let id = a.bundleIdentifier { AppNames.set(id, a.localizedName ?? id) }
                self?.accessory.hide()
            }
        }
        lastOtherApp = NSWorkspace.shared.frontmostApplication
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular { enableWebAccessibility(a) }
    }

    func popMenuFromAccessory() {
        guard let m = statusItem.menu else { return }
        menuWillOpen(m)
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: accessory.button.bounds.height + 2), in: accessory.button)
    }

    func menuWillOpen(_ menu: NSMenu) {
        refreshStatus()
        checkModel()
        if let a = lastOtherApp, let id = a.bundleIdentifier {
            let name = a.localizedName ?? id
            appItem.title = appAllowed(id, domain: nil) ? "Disable in \(name)" : "Enable in \(name)"
            appItem.isEnabled = true
        } else {
            appItem.title = "Disable in this app"
            appItem.isEnabled = false
        }
        statsItem.title = "Words completed: \(stats.today) today · \(stats.total) total"
        let sub = disabledMenuItem.submenu!
        sub.removeAllItems()
        let off = AppPrefs.all.keys.filter { !$0.hasPrefix("domain:") && AppPrefs.get($0, "enabled") == .off }.sorted { AppNames.name($0) < AppNames.name($1) }
        if off.isEmpty { sub.addItem(NSMenuItem(title: "None", action: nil, keyEquivalent: "")) }
        for id in off {
            let it = NSMenuItem(title: "\(AppNames.name(id)) (click to turn on)", action: #selector(reenable(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = id
            sub.addItem(it)
        }
    }

    @objc func toggle() {
        enabled.toggle()
        toggleItem.state = enabled ? .on : .off
        if !enabled { dismiss(); accessory.hide() }
        refreshStatus()
    }

    @objc func openSettings() { settingsWindow.show() }
    @objc func openStatistics() { settingsWindow.show(page: "Statistics") }

    @objc func toggleCurrentApp() {
        guard let a = lastOtherApp, let id = a.bundleIdentifier else { return }
        AppNames.set(id, a.localizedName ?? id)
        tempOverride[id] = nil
        AppPrefs.set(id, "enabled", appAllowed(id, domain: nil) ? .off : .on)
        dismiss()
    }

    /// Shortcut: flips completions in the front app for a few minutes.
    func toggleCurrentAppTemporarily() {
        guard let a = NSWorkspace.shared.frontmostApplication, let id = a.bundleIdentifier else { return }
        AppNames.set(id, a.localizedName ?? id)
        let now = appAllowed(id, domain: nil)
        tempOverride[id] = (!now, Date().addingTimeInterval(300))
        dismiss()
        if now { accessory.hide() }
    }

    @objc func reenable(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String else { return }
        AppPrefs.set(id, "enabled", .on)
    }

    func appAllowed(_ id: String, domain: String?) -> Bool {
        if let o = tempOverride[id] {
            if o.until > Date() { return o.on }
            tempOverride[id] = nil
        }
        return AppPrefs.completionsEnabled(app: id, domain: domain, enabledByDefault: flag("enabledByDefault", true), legacyDisabled: false)
    }

    func appFlag(_ id: String, _ domain: String?, _ field: String, global: Bool) -> Bool {
        AppPrefs.resolve(app: id, domain: domain, field: field, global: global)
    }

    // MARK: event tap

    func installTap() {
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue) | (1 << CGEventType.scrollWheel.rawValue)
        let cb: CGEventTapCallBack = { _, type, event, refcon in
            Unmanaged<Controller>.fromOpaque(refcon!).takeUnretainedValue().intercept(type: type, event: event)
        }
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                eventsOfInterest: mask, callback: cb, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else {
            NSLog("Ghost Writer: could not create event tap; grant Accessibility + Input Monitoring")
            Live.tapOK = false
            if !loggedTapFailure { loggedTapFailure = true; Diag.write("tap FAILED trusted=\(AXIsProcessTrusted()) inputMonitoring=\(CGPreflightListenEventAccess())") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.installTap() }
            return
        }
        // A thread of its own: typing keeps flowing even while the main thread is busy.
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        let thread = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            CFRunLoopRun()
        }
        thread.qualityOfService = .userInteractive
        thread.start()
        NSLog("Ghost Writer: running")
        Diag.write("tap OK")
        Live.tapOK = true
    }

    /// Runs on the tap thread. Nothing here may block.
    func intercept(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            DispatchQueue.main.async { Diag.write("tap was disabled and re-enabled (\(type == .tapDisabledByTimeout ? "timeout" : "user input"))") }
            return pass
        }
        if event.getIntegerValueField(.eventSourceUserData) == ownMarker { return pass }
        if type == .scrollWheel {
            let shown = gate.disarm()
            DispatchQueue.main.async { [weak self] in
                self?.screenReader.screenMoved()
                if shown { self?.finishSuggestion(); self?.dismiss() }
            }
            return pass
        }
        var swallow = false
        if type == .keyDown {
            let key = event.getIntegerValueField(.keyboardEventKeycode), flags = event.flags
            func matches(_ name: String) -> Bool { Shortcuts.get(name)?.matches(key: key, flags: flags) ?? false }
            var k = KeyGate.Key()
            k.global = ["toggleGlobal", "toggleApp", "force", "alternatives", "synonyms"].contains(where: matches)
            k.next = matches("nextWord")
            let nextAlt = Shortcuts.get("nextWord").map { Shortcut(keyCode: $0.keyCode, mods: $0.mods | Shortcuts.opt) }
            k.full = matches("full") || (nextAlt?.matches(key: key, flags: flags) ?? false)
            k.escape = key == escKey
            k.digit = digitKeys[key]
            k.modified = !flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty
            k.chars = typedCharacter(event)
            swallow = gate.take(k, isTab: key == tabKey)
        } else {
            gate.disarm()
        }
        let seen = gate.sequence
        if let copy = event.copy() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.seenKeys = seen
                if !self.handle(type: type, event: copy, swallowed: swallow), swallow { self.repost(copy) }
            }
        }
        return swallow ? nil : pass
    }

    /// Gives a held-back key to the app after all, when it turned out there was nothing to do with it.
    func repost(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: ownMarker)
        event.post(tap: .cghidEventTap)
        if let up = event.copy() { up.type = .keyUp; up.post(tap: .cghidEventTap) }
    }

    /// Tells the tap which keys to hold back, based on what is on screen now.
    func syncGate() {
        let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        let shown = overlay.isVisible || awaitingShow
        gate.arm(suggestion: shown && suggestion != nil,
                 expected: shown && suggestion?.kind == .completion ? suggestion!.insert : "",
                 choices: shown ? (picker?.items.count ?? 0) : 0,
                 marks: marksVisible,
                 tabBlocked: appFlag(id, nil, "disableTab", global: false),
                 seen: seenKeys)
    }

    /// Runs on the main thread, after the fact. Returns true when the key was used up by Ghost Writer.
    func handle(type: CGEventType, event: CGEvent, swallowed: Bool) -> Bool {
        let frontID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""

        if type == .keyDown, swallowed {
            let key = event.getIntegerValueField(.keyboardEventKeycode), flags = event.flags
            if let sc = Shortcuts.get("toggleGlobal"), sc.matches(key: key, flags: flags) { toggle(); return true }
            if let sc = Shortcuts.get("toggleApp"), sc.matches(key: key, flags: flags) { toggleCurrentAppTemporarily(); return true }
        }
        if type == .keyDown { Live.keys += 1; Live.lastKey = Date() }
        guard enabled, appAllowed(frontID, domain: nil) else { return false }

        if type == .leftMouseUp { scheduleSelectionCheck(); refreshAccessory(); return false }
        if type != .keyDown { screenReader.screenMoved(); finishSuggestion(); dismiss(); return false }

        let key = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        let hasCommandish = flags.contains(.maskCommand) || flags.contains(.maskControl)

        if swallowed, let sc = Shortcuts.get("force"), sc.matches(key: key, flags: flags) {
            dismiss()
            pausedUntil = nil
            let gen = generation
            DispatchQueue.main.async { [weak self] in self?.fetch(gen, force: true) }
            return true
        }
        if swallowed, let sc = Shortcuts.get("alternatives"), sc.matches(key: key, flags: flags) {
            dismiss()
            triggerAlternatives()
            return true
        }
        if swallowed, let sc = Shortcuts.get("synonyms"), sc.matches(key: key, flags: flags) {
            dismiss()
            triggerAlternatives(selectionOnly: true)
            return true
        }

        if let p = picker, overlay.isVisible {
            if swallowed, flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty, let idx = digitKeys[key], idx < p.items.count { applyPicker(idx); return true }
            if swallowed, key == escKey { dismiss(); return true }
            dismiss()
        }

        // A highlighted misspelling comes first: the next-word key fixes it, then goes back to taking suggested words.
        if swallowed, marksVisible, !hasCommandish, suggestion?.kind != .typo, let n = Shortcuts.get("nextWord"), n.matches(key: key, flags: flags),
           !(key == tabKey && appFlag(frontID, nil, "disableTab", global: false)), fixNearestEarlier() { return true }

        if let s = suggestion, overlay.isVisible || awaitingShow {
            let next = Shortcuts.get("nextWord"), full = Shortcuts.get("full")
            let tabBlocked = key == tabKey && appFlag(frontID, nil, "disableTab", global: false)
            let nextAlt = next.map { Shortcut(keyCode: $0.keyCode, mods: $0.mods | Shortcuts.opt) }
            var acceptWord: Bool?
            if swallowed, !tabBlocked {
                if let n = next, n.matches(key: key, flags: flags) { acceptWord = true }
                else if let f = full, f.matches(key: key, flags: flags) { acceptWord = false }
                else if let a = nextAlt, a.matches(key: key, flags: flags) { acceptWord = false }
            }
            if let word = acceptWord {
                if s.kind == .completion { acceptCompletion(s, word: word) } else { applyReplacement(s) }
                return true
            }
            if swallowed, key == escKey {
                finishSuggestion()
                dismiss()
                if setting("escape", "pause") == "pause" { pausedUntil = Date().addingTimeInterval(4) }
                return true
            }
            // Typing the suggested character keeps the rest of the suggestion alive.
            if s.kind == .completion, !hasCommandish, !flags.contains(.maskAlternate), let first = s.insert.first, typedCharacter(event) == String(first) {
                advance(s)
                return false
            }
        }

        finishSuggestion()
        dismiss()
        marksVisible = false
        if flags.contains(.maskShift), [123, 124, 125, 126].contains(key) { scheduleSelectionCheck(); return false }
        let navKeys: Set<Int64> = [123, 124, 125, 126, 115, 119, 116, 121, 36, 76, 48, 53]
        if !hasCommandish && !navKeys.contains(key) { schedule() }
        return false
    }

    func typedCharacter(_ event: CGEvent) -> String? {
        var len = 0
        var buf = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &len, unicodeString: &buf)
        return len > 0 ? String(utf16CodeUnits: buf, count: len) : nil
    }

    // MARK: state

    /// `keepStream` lets the model go on writing while the user takes the first part of its suggestion.
    func dismiss(keepStream: Bool = false) {
        debounce?.cancel()
        quickWork?.cancel()
        altWork?.cancel()
        goalWork?.cancel()
        if !keepStream {
            // Given up on before it said anything: that counts as slow too.
            if let t = askedModelAt, Date().timeIntervalSince(t) > LoadGate.slow { modelAnswered() }
            askedModelAt = nil
            task?.cancel(); live = nil
        }
        generation += 1
        suggestion = nil
        awaitingShow = false
        picker = nil
        overlay.hide()
        gate.disarm()
    }

    func refreshAccessory() {
        guard flag("accessory", true), enabled else { accessory.hide(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
            if id != Bundle.main.bundleIdentifier, self.appAllowed(id, domain: nil), let f = focusedFieldFrame() { self.accessory.show(fieldFrame: f) }
            else { self.accessory.hide() }
        }
    }

    func modelAnswered() {
        guard let t = askedModelAt else { return }
        askedModelAt = nil
        loadGate.answered(after: Date().timeIntervalSince(t))
    }

    /// Records what the user accepted (their voice) once they move on from a suggestion.
    func finishSuggestion() {
        guard !acceptedBuffer.isEmpty else { return }
        let text = acceptedBuffer, prefix = acceptedPrefix
        acceptedBuffer = ""
        stats.record(words: text.split(separator: " ").count)
        refreshStatus()
        guard flag("learn", true), AppPrefs.recording(app: suggestionAppID, domain: suggestionDomain, global: true) else { return }
        let tail = prefix.split(whereSeparator: { ".!?\n".contains($0) }).last.map(String.init) ?? prefix
        voice.record((tail.trimmingCharacters(in: .whitespaces) + text).trimmingCharacters(in: .whitespaces), app: suggestionApp)
    }

    /// "Record text even when you accept no suggestion": keep the last finished sentence of what was typed.
    func recordTyped(_ prefix: String, appID: String, name: String, domain: String?) {
        guard flag("learn", true), flag("recordAll", false), AppPrefs.recording(app: appID, domain: domain, global: true) else { return }
        let parts = prefix.components(separatedBy: CharacterSet(charactersIn: ".!?\n"))
        guard parts.count >= 2, let s = parts.dropLast().last?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return }
        voice.record(s + ".", app: name)
    }

    /// A short answer counts once the caret has sat at the end of it.
    func considerFact(_ ctx: FieldContext, appID: String, appName: String, domain: String?) {
        factWork?.cancel()
        guard ctx.suffix.isEmpty else { return }
        let text = ctx.prefix, label = ctx.label, window = ctx.windowTitle
        guard FactStore.worthSaving(text, label: label) else { return }
        guard flag("learn", true), AppPrefs.recording(app: appID, domain: domain, global: true) else { return }
        let site = (domain?.isEmpty == false ? domain! : appID)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.frontApp().id == appID else { return }
            guard let now = readCaret(allowMidLine: true), now.suffix.isEmpty, now.prefix == text else { return }
            let around = ScreenLines.labels(nearbyLabels(now.element), skipping: now.label)
            self.facts.record(text, label: now.label.isEmpty ? label : now.label, domain: site, app: appName, window: now.windowTitle.isEmpty ? window : now.windowTitle, nearby: around)
        }
        factWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    func rememberFact(_ text: String, label: String, domain: String?, appID: String) {
        guard flag("learn", true), AppPrefs.recording(app: appID, domain: domain, global: true) else { return }
        let site = (domain?.isEmpty == false ? domain! : appID)
        facts.record(text, label: label, domain: site, app: suggestionApp, window: suggestionWindow, nearby: suggestionNearby)
    }

    func schedule() {
        factWork?.cancel()
        if let p = pausedUntil, p > Date() { return }
        if Power.onBattery && flag("batteryOnDemand", false) { return }
        let gen = generation
        screenReader.keyTyped()
        // The dictionary finishes long words right away, so it keeps up with typing; the model follows.
        let quick = DispatchWorkItem { [weak self] in self?.finishWord(gen) }
        quickWork = quick
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: quick)
        let work = DispatchWorkItem { [weak self] in self?.fetch(gen) }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + dbl("delay", 0.2), execute: work)
        if flag("goalAssist", true) {
            let g = DispatchWorkItem { [weak self] in self?.fireGoal(gen) }
            goalWork = g
            DispatchQueue.main.asyncAfter(deadline: .now() + dbl("goalDelay", 1.7), execute: g)
        }
        if setting("altMode", "shortcut") == "auto" {
            let a = DispatchWorkItem { [weak self] in
                guard let self, gen == self.generation, self.suggestion == nil, !self.overlay.isVisible else { return }
                self.triggerAlternatives()
            }
            altWork = a
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: a)
        }
    }

    func scheduleSelectionCheck() {
        guard setting("synMode", "auto") == "auto" else { return }
        dismiss()
        let gen = generation
        let work = DispatchWorkItem { [weak self] in self?.fetchSelection(gen) }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.3, dbl("synDelay", 1.5)), execute: work)
    }

    // MARK: fetching

    func frontApp() -> (name: String, id: String) {
        let a = NSWorkspace.shared.frontmostApplication
        return (a?.localizedName ?? "", a?.bundleIdentifier ?? "")
    }

    func instructions(forApp id: String, domain: String?) -> String {
        let map = defaults.dictionary(forKey: "appInstructions") as? [String: String] ?? [:]
        var parts: [String] = []
        if let d = domain, let t = map["domain:" + d], !t.isEmpty { parts.append(t) }
        if let t = map[id], !t.isEmpty { parts.append(t) }
        return parts.joined(separator: " ")
    }

    func wordCompletion(_ ctx: FieldContext) -> WordCompletion? {
        guard flag("wordComplete", true) else { return nil }
        return WordCompletion.find(prefix: ctx.prefix, suffix: ctx.suffix, counts: voice.wordCounts)
    }

    /// Retyping something that is on screen: offers the rest of that sentence as it stands there.
    func offerFromScreen(_ ctx: FieldContext, app: (name: String, id: String)) -> Bool {
        guard ctx.suffix.isEmpty, let rest = screenReader.continuation(of: ctx.prefix, maxWords: ScreenCopy.maxWords(Length.current)) else { return false }
        if Length.current == .word, Length.finishWordOnly(rest, prefix: ctx.prefix) == nil { return false }
        suggestionApp = app.name
        suggestionAppID = app.id
        suggestionDomain = ctx.domain
        suggestionPrefix = ctx.prefix
        show(Suggestion(kind: .completion, display: rest, insert: rest), ctx, style: .inline)
        return true
    }

    func finishWord(_ gen: Int) {
        let app = frontApp()
        guard gen == generation, let ctx = readCaret(allowMidLine: appFlag(app.id, nil, "midline", global: flag("midline", true))),
              appAllowed(app.id, domain: ctx.domain), ctx.suffix.isEmpty || appFlag(app.id, ctx.domain, "midline", global: flag("midline", true)),
              !offerFromScreen(ctx, app: app), let rest = wordCompletion(ctx)?.remainder else { return }
        if appFlag(app.id, ctx.domain, "autocorrect", global: flag("autocorrect", true)),
           Typo.check(prefix: ctx.prefix, ignore: voice.knownWords) != nil { return }
        suggestionApp = app.name
        suggestionAppID = app.id
        suggestionDomain = ctx.domain
        suggestionPrefix = ctx.prefix
        show(Suggestion(kind: .completion, display: rest, insert: rest), ctx, style: ctx.suffix.isEmpty ? .inline : .pill)
    }

    func fetch(_ gen: Int, force: Bool = false) {
        let app = frontApp()
        guard gen == generation, let ctx = readCaret(allowMidLine: appFlag(app.id, nil, "midline", global: flag("midline", true))) else {
            if gen == generation, lastUnreadable != app.id { lastUnreadable = app.id; Diag.write("can't read the focused field in \(app.id)") }
            return
        }
        lastUnreadable = ""
        Live.lastApp = app.name; Live.lastField = String(ctx.prefix.suffix(48)); Live.lastFieldAt = Date()
        let domain = ctx.domain
        guard appAllowed(app.id, domain: domain) else { return }
        suggestionApp = app.name
        suggestionAppID = app.id
        suggestionDomain = domain
        if !app.id.isEmpty { AppNames.set(app.id, app.name) }
        let busy = isBusy && !force
        if !busy, flag("accessory", true), let f = focusedFieldFrame() { accessory.show(fieldFrame: f) }
        recordTyped(ctx.prefix, appID: app.id, name: app.name, domain: domain)
        considerFact(ctx, appID: app.id, appName: app.name, domain: domain)
        if !busy, appFlag(app.id, domain, "autocorrect", global: flag("autocorrect", true)) { refreshEarlierMarks(ctx, known: voice.knownWords) } else { earlier = []; marksVisible = false }
        if !appFlag(app.id, domain, "midline", global: flag("midline", true)), !ctx.suffix.isEmpty { return }

        if flag("emoji", true) {
            let skin = Int(dbl("skinTone", 0)), gender = Int(dbl("emojiGender", 0)), neutral = flag("emojiNeutral", false)
            if let q = Emoji.token(in: ctx.prefix), let m = Emoji.matches(q).first {
                offerEmoji(m.emoji, label: m.name, erase: q.count + 1, ctx: ctx, skin: skin, gender: gender, neutral: neutral)
                return
            }
            if flag("emoticons", true), let e = Emoji.emoticon(in: ctx.prefix) {
                offerEmoji(e.emoji, label: e.token, erase: e.token.count, ctx: ctx, skin: skin, gender: gender, neutral: neutral)
                return
            }
        }
        if offerFromScreen(ctx, app: app) { return }
        if appFlag(app.id, domain, "autocorrect", global: flag("autocorrect", true)), let fix = Typo.check(prefix: ctx.prefix, ignore: voice.knownWords) {
            var s = Suggestion(kind: .typo, display: "→ " + fix.replacement, insert: fix.replacement + (fix.trailingSpace ? " " : ""),
                               erase: fix.word.count + (fix.trailingSpace ? 1 : 0))
            s.markRect = misspellingRect(ctx, fix: fix)
            show(s, ctx, style: ctx.suffix.isEmpty ? .inline : .pill)
            return
        }
        let site = (domain?.isEmpty == false ? domain! : app.id)
        let resumeSaved = !(defaults.string(forKey: "resume") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let factsSaved = !facts.lines(domain: site, label: ctx.label).isEmpty
        let singleLine = focusedFieldFrame().map { $0.height < 72 } ?? false
        guard FieldFacts.shouldLook(typed: ctx.prefix, label: ctx.label, singleLine: singleLine, resumeSaved: resumeSaved, factsSaved: factsSaved) else { return }

        // A swamped Mac gets no model calls or screen reading: they would only add to it and arrive too late.
        if busy { return }
        // Reading the window can be slow and would hold up the keyboard here, so it happens in the background.
        let wantScreen = flag("screenAware", true)
        let caret = ctx.caretRect
        screenQueue.async { [weak self] in
            let screen = wantScreen ? ctx.screenText() : ""
            let beside = nearbyLabels(ctx.element)
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                self.screenReader.freshLabels(caret: caret, field: focusedFieldFrame()) { extra in
                    guard gen == self.generation else { return }
                    self.askModel(gen, app: app, domain: domain, ctx: ctx, screen: screen, beside: beside + extra)
                }
            }
        }
    }

    func askModel(_ gen: Int, app: (name: String, id: String), domain: String?, ctx: FieldContext, screen: String, beside: [String] = [], leaveOut: [String] = []) {
        guard gen == generation else { return }
        var pc = PromptContext(prefix: ctx.prefix, suffix: ctx.suffix)
        pc.leaveOut = leaveOut
        pc.appName = app.name
        pc.windowTitle = ctx.windowTitle
        pc.fieldLabel = ctx.label
        pc.nearby = ScreenLines.labels(screenReader.labels(caret: ctx.caretRect, field: focusedFieldFrame()) + beside, skipping: ctx.label)
        pc.screenText = withScreenReading(screen, ctx: ctx)
        pc.resume = defaults.string(forKey: "resume") ?? ""
        let site = (domain?.isEmpty == false ? domain! : app.id)
        pc.facts = facts.lines(domain: site, label: ctx.label).joined(separator: "\n")
        suggestionNearby = pc.nearby
        suggestionWindow = ctx.windowTitle
        if ctx.prefix.trimmingCharacters(in: .whitespacesAndNewlines).count < 3, !FieldFacts.filling(pc) { return }
        if flag("otherWindows", true) {
            pc.otherWindows = Relevance.filter(otherWindows.text(frontPID: NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0), draft: ctx.prefix)
        }
        if flag("clipboard", false) { pc.clipboard = Relevance.filter(Clipboard.read(), draft: ctx.prefix, maxChars: 500) }
        pc.instructions = defaults.string(forKey: "instructions") ?? ""
        pc.appInstructions = instructions(forApp: app.id, domain: domain)
        pc.language = Language.note()
        let level = max(0, min(5, Int(dbl("personalization", 3))))
        pc.voiceExamples = voice.examples(for: ctx.prefix, count: [0, 0, 1, 2, 3, 5][level], maxAgeDays: dbl("memoryDays", 7))
        pc.vocabulary = voice.vocabulary(limit: level >= 2 ? level * 6 : 0)
        pc.style = WritingStyle.current
        // With a chosen style, fewer own sentences, or they drown it out.
        pc.recent = voice.latest(level * (pc.style == .mine ? 4 : 1), before: ctx.prefix, maxAgeDays: dbl("memoryDays", 7))

        let onBattery = Power.onBattery
        var model = modelName()
        let small = setting("batteryModel", "")
        if onBattery, !small.isEmpty { model = small }
        let length = Power.length(base: Length.current, onBattery: onBattery, shorter: flag("batteryShorter", false))
        let kind = FieldFacts.kind(pc)
        let fieldKey = CompletionCache.fieldKey(pc.fieldLabel)
        let pageKey = CompletionCache.pageKey(nearby: pc.nearby, screen: pc.screenText)
        if let cached = completionCache.rest(model: model, field: fieldKey, page: pageKey, draft: ctx.prefix) {
            task?.cancel()
            live = nil
            cacheAsk = nil
            suggestionPrefix = ctx.prefix
            show(Suggestion(kind: .completion, display: cached, insert: cached), ctx, style: ctx.suffix.isEmpty ? .inline : .pill)
            return
        }
        let p = Prompt.build(pc, model: model)
        task?.cancel()
        live = LiveSuggestion(prefix: ctx.prefix, suffix: ctx.suffix, word: wordCompletion(ctx), wordOnly: kind == .value ? false : length == .word)
        live!.shown = pc.examples
        // If all it has is a copied sentence, ask once more without that sentence.
        askAgain = leaveOut.isEmpty ? { [weak self] in self?.askModel(gen, app: app, domain: domain, ctx: ctx, screen: screen, beside: beside, leaveOut: $0) } : nil
        liveID += 1
        let id = liveID
        cacheAsk = CompletionCache.Ask(model: model, field: fieldKey, page: pageKey, draft: ctx.prefix)
        suggestionPrefix = ctx.prefix
        askedModelAt = Date()
        let tokens = kind == .value ? max(length.tokens, Length.medium.tokens) : length.tokens
        task = LLM.stream(model: model, baseURL: modelURL(),
                          prompt: p.prompt, stops: p.stops, numPredict: tokens,
                          temperature: dbl("temperature", 0.2), least: Eagerness.current.least) { [weak self] raw, finished in
            DispatchQueue.main.async { self?.streamed(id, raw, finished) }
        }
    }

    /// Adds what was read from the screen to what Accessibility reported.
    func withScreenReading(_ screen: String, ctx: FieldContext) -> String {
        let seen = screenReader.text(field: focusedFieldFrame(), caret: ctx.caretRect, draft: ctx.prefix)
        return [screen, seen].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    func streamed(_ id: Int, _ raw: String, _ finished: Bool) {
        guard id == liveID, live != nil, picker == nil else { return }
        modelAnswered()
        live!.update(raw: raw, finished: finished)
        if finished, let ask = cacheAsk, !live!.rejected,
           !live!.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            completionCache.store(model: ask.model, field: ask.field, page: ask.page, draft: ask.draft, completion: live!.text)
        }
        if live!.rejected { task?.cancel(); live = nil; return }   // keep the dictionary's ending
        let rest = live!.remaining
        if rest.trimmingCharacters(in: .whitespaces).isEmpty {
            if finished, live!.typed.isEmpty, !live!.copied.isEmpty, let again = askAgain { askAgain = nil; again(live!.copied); return }
            if finished, suggestion == nil, !live!.typed.isEmpty { live = nil; schedule() }   // everything was taken: go on from there
            return
        }
        if suggestion?.insert == rest { return }
        guard let now = readCaret(allowMidLine: true), live!.matches(field: now.prefix) else { return }   // the next update tries again
        show(Suggestion(kind: .completion, display: rest, insert: rest), now, style: now.suffix.isEmpty ? .inline : .pill)
    }

    /// After part of a suggestion was taken: redraws what is left once the app has moved its caret.
    /// Waits until the app shows the text just typed: drawing at its old caret would cover that text.
    func redraw(_ gen: Int, after delay: Double, tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, gen == self.generation, let s = self.suggestion else { return }
            if let ctx = readCaret(allowMidLine: true), ctx.prefix.hasSuffix(String(self.suggestionPrefix.suffix(24))) {
                self.show(s, ctx, style: ctx.suffix.isEmpty ? .inline : .pill)
            } else if tries > 0 {
                self.redraw(gen, after: 0.1, tries: tries - 1)
            } else {
                self.suggestion = nil
                self.awaitingShow = false
                self.syncGate()
            }
        }
    }

    func showRest(_ rest: String, after delay: Double) {
        var rest = rest
        if let l = live, l.remaining.count > rest.count { rest = l.remaining }
        guard !rest.trimmingCharacters(in: .whitespaces).isEmpty else {
            if live == nil || live!.finished { live = nil; schedule() }   // otherwise the model is still writing the next words
            return
        }
        suggestion = Suggestion(kind: .completion, display: rest, insert: rest)
        awaitingShow = true
        syncGate()
        redraw(generation, after: delay, tries: 10)
    }

    /// After a pause in an AI chat box: infer the goal and offer numbered ideas to add.
    func fireGoal(_ gen: Int) {
        guard !isBusy, gen == generation, picker == nil else { return }   // a still-visible inline suggestion is replaced by the ideas
        let app = frontApp()
        guard appAllowed(app.id, domain: nil), let ctx = readCaret(allowMidLine: true), ctx.suffix.isEmpty else { return }
        // A cleared or shortened field means a new message: start over (checked before the length gate below,
        // otherwise an emptied field never resets and the next message of similar length gets no ideas).
        if ctx.prefix.count < lastGoalLen { lastGoalLen = 0 }
        guard ctx.prefix.trimmingCharacters(in: .whitespacesAndNewlines).count >= 20 else { return }
        let domain = ctx.domain
        guard ctx.prefix.count >= lastGoalLen + 40 || lastGoalLen == 0 else { return }
        guard appAllowed(app.id, domain: domain), Goal.enabled(app: app.id, domain: domain, windowTitle: ctx.windowTitle) else { return }
        if Power.onBattery && flag("batteryOnDemand", false) { return }
        screenQueue.async { [weak self] in
            let screen = ctx.screenText(budget: 1400)
            DispatchQueue.main.async { self?.askGoal(gen, app: app, ctx: ctx, screen: screen) }
        }
    }

    func askGoal(_ gen: Int, app: (name: String, id: String), ctx: FieldContext, screen: String) {
        guard gen == generation, picker == nil else { return }
        var pc = PromptContext(prefix: ctx.prefix)
        pc.appName = app.name
        // Only the draft, the visible conversation and the user's instructions: saved sentences, vocabulary and other windows
        // pull unrelated topics into the ideas (a 3B model latches onto them).
        pc.screenText = withScreenReading(screen, ctx: ctx)
        pc.instructions = defaults.string(forKey: "instructions") ?? ""
        pc.language = Language.note()
        let goalModel = setting("goalModel", "")
        let model = goalModel.isEmpty ? modelName() : goalModel
        let p = Goal.prompt(pc, model: model)
        task?.cancel()
        task = LLM.generate(model: model, baseURL: modelURL(), prompt: p.prompt, stops: p.stops,
                            numPredict: 150, temperature: 0.5, timeout: 25) { [weak self] raw in
            DispatchQueue.main.async {
                guard let self, gen == self.generation, let raw, let now = readCaret(allowMidLine: true), now.prefix == ctx.prefix else { return }
                let r = Goal.parse(raw, draft: ctx.prefix)
                guard !r.ideas.isEmpty else { return }
                func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n - 1)) + "…" : s }
                var lines: [String] = []
                if !r.goal.isEmpty { lines.append("◎ " + clip(r.goal, 90)) }
                for (i, idea) in r.ideas.enumerated() { lines.append("\(i + 1)  " + clip(idea, 100)) }
                self.lastGoalLen = ctx.prefix.count
                var pk = Picker(items: r.ideas.map { Goal.insertion($0, after: ctx.prefix) }, erase: 0, trailing: "")
                pk.isIdea = true
                self.suggestion = nil
                self.live = nil
                self.picker = pk
                self.overlay.show(lines.joined(separator: "\n"), at: now.caretRect, style: .list, hint: nil)
                self.syncGate()
            }
        }
    }

    func offerEmoji(_ emoji: String, label: String, erase: Int, ctx: FieldContext, skin: Int, gender: Int, neutral: Bool) {
        let vs = Emoji.variants(emoji, skin: skin, gender: gender, includeNeutral: neutral)
        if vs.count > 1 {
            picker = Picker(items: vs, erase: erase, trailing: "")
            overlay.show(vs.enumerated().map { "\($0.offset + 1)  \($0.element)" }.joined(separator: "\n"), at: ctx.caretRect, style: .list, hint: nil)
            syncGate()
            return
        }
        let v = vs.first ?? emoji
        show(Suggestion(kind: .emoji, display: "\(v)  \(label)", insert: v, erase: erase), ctx, style: ctx.suffix.isEmpty ? .inline : .pill)
    }

    func show(_ s: Suggestion, _ ctx: FieldContext, style: OverlayStyle) {
        suggestionLabel = ctx.label
        suggestionWindow = ctx.windowTitle
        suggestion = s
        awaitingShow = false
        Live.lastSuggestion = (s.kind == .typo ? "fix: " : "") + s.display; Live.lastSuggestionAt = Date()
        // Draw after the caret only where there is room for it; otherwise below, so it never covers what is written.
        var rect = ctx.caretRect, style = style
        if style == .inline {
            let field = focusedFieldFrame()
            let font = NSFont.systemFont(ofSize: max(11, min(28, rect.height * 0.78)))
            let width = (s.display as NSString).size(withAttributes: [.font: font]).width
            if !Placement.fitsInline(caret: rect, field: field, width: width, estimated: ctx.estimated) {
                style = .pill
                if ctx.estimated, let f = field { rect = CGRect(x: f.minX + 6, y: f.maxY - 16, width: 0, height: 16) }
            }
        }
        overlay.show(s.display, at: rect, style: style, hint: Shortcuts.get("nextWord").map { $0.keyCode == 48 ? "tab" : $0.display } ?? "tab")
        if !ctx.estimated, let m = s.markRect { overlay.showMarks(earlierRects + [m]); marksVisible = !earlierRects.isEmpty }
        syncGate()
    }

    /// Where the misspelled word sits on screen: the app's own text bounds when available, else measured back from the caret.
    func misspellingRect(_ ctx: FieldContext, fix: TypoFix) -> CGRect {
        let tail = fix.trailingSpace ? 1 : 0
        let wordLen = (fix.word as NSString).length
        let font = NSFont.systemFont(ofSize: max(11, min(28, ctx.caretRect.height * 0.78)))
        let w = (fix.word as NSString).size(withAttributes: [.font: font]).width
        let sp = tail == 1 ? (" " as NSString).size(withAttributes: [.font: font]).width : 0
        // Trust the app's own bounds only when they are about as wide as the word (some apps return the whole line).
        if let r = rectBeforeCaret(ctx, back: tail, length: wordLen), r.width > w * 0.6, r.width < w * 1.6,
           abs(r.maxX - (ctx.caretRect.maxX - sp)) < max(12, w * 0.5) { return CGRect(x: r.minX, y: ctx.caretRect.minY, width: r.width, height: ctx.caretRect.height) }
        // caretRect is the character before the caret, so its right edge is the caret position.
        return CGRect(x: ctx.caretRect.maxX - sp - w, y: ctx.caretRect.minY, width: w, height: ctx.caretRect.height)
    }

    /// Red-highlights misspelled words earlier in the text. Tab fixes the one nearest the caret when nothing else is suggested.
    func refreshEarlierMarks(_ ctx: FieldContext, known: Set<String>) {
        earlier = []
        marksVisible = false
        guard flag("markTypos", true), canReplaceText(ctx.element) else { return }
        let ns = ctx.prefix as NSString
        let base = ctx.caretIndex - ns.length
        let font = NSFont.systemFont(ofSize: max(11, min(28, ctx.caretRect.height * 0.78)))
        for hit in Typo.scan(prefix: ctx.prefix, ignore: known) {
            guard let r = rectOfRange(ctx.element, location: base + hit.range.location, length: hit.range.length) else { continue }
            let w = (hit.fix.word as NSString).size(withAttributes: [.font: font]).width
            guard r.width > w * 0.6, r.width < w * 1.6 else { continue }
            earlier.append(EarlierTypo(location: base + hit.range.location, length: hit.range.length, replacement: hit.fix.replacement,
                                       rect: CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height)))
        }
        earlierElement = ctx.element
        earlierCaret = ctx.caretIndex
        if !earlier.isEmpty { overlay.showMarks(earlierRects); marksVisible = true }
        syncGate()
    }

    func fixNearestEarlier() -> Bool {
        guard marksVisible, let hit = earlier.last, let el = earlierElement else { return false }
        let ok = replaceRange(el, location: hit.location, length: hit.length, with: hit.replacement, caret: earlierCaret)
        dismiss()
        earlier = []
        marksVisible = false
        if ok { schedule() }
        return ok
    }

    func fetchSelection(_ gen: Int) {
        guard gen == generation, let sel = readSelection() else { return }
        requestPicker(word: sel.text, before: sel.before, after: sel.after, rect: sel.rect, synonyms: true, erase: 0, trailing: "", gen: gen)
    }

    /// Alternatives shortcut: synonyms for a selection, or other words for the one just typed.
    func triggerAlternatives(selectionOnly: Bool = false) {
        let gen = generation
        if let sel = readSelection() {
            requestPicker(word: sel.text, before: sel.before, after: sel.after, rect: sel.rect, synonyms: true, erase: 0, trailing: "", gen: gen)
            return
        }
        if selectionOnly { return }
        guard let ctx = readCaret(allowMidLine: true),
              let re = try? NSRegularExpression(pattern: "([A-Za-z][A-Za-z'’-]*)( ?)$"),
              let m = re.firstMatch(in: ctx.prefix, range: NSRange(location: 0, length: (ctx.prefix as NSString).length)) else { return }
        let ns = ctx.prefix as NSString
        let word = ns.substring(with: m.range(at: 1))
        let trailing = ns.substring(with: m.range(at: 2))
        let before = ns.substring(to: m.range(at: 1).location)
        requestPicker(word: word, before: String(before.suffix(160)), after: ctx.suffix, rect: ctx.caretRect, synonyms: false,
                      erase: word.count + trailing.count, trailing: trailing, gen: gen)
    }

    func requestPicker(word: String, before: String, after: String, rect: CGRect, synonyms: Bool, erase: Int, trailing: String, gen: Int) {
        let model = modelName()
        let p = Alternatives.prompt(word: word, before: before, after: after, synonyms: synonyms, model: model)
        task?.cancel()
        task = LLM.generate(model: model, baseURL: modelURL(), prompt: p.prompt, stops: p.stops,
                            numPredict: 60, temperature: 0.3, timeout: 15) { [weak self] raw in
            DispatchQueue.main.async {
                guard let self, gen == self.generation, let raw else { return }
                let items = Alternatives.parse(raw, exclude: word)
                guard !items.isEmpty else { return }
                self.picker = Picker(items: items, erase: erase, trailing: trailing)
                let text = items.enumerated().map { "\($0.offset + 1)  \($0.element)" }.joined(separator: "\n")
                self.overlay.show(text, at: rect, style: .list, hint: nil)
                self.syncGate()
            }
        }
    }

    func applyPicker(_ idx: Int) {
        guard let p = picker else { return }
        let item = p.items[idx]
        dismiss()
        if p.isIdea { stats.record(words: item.split(separator: " ").count) }
        refreshStatus()
        typeText(item + p.trailing, erase: p.erase)
        if p.isIdea { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.schedule() } }  // let the completion finish the starter
    }

    // MARK: accepting

    func acceptCompletion(_ s: Suggestion, word: Bool) {
        if acceptedBuffer.isEmpty { acceptedPrefix = suggestionPrefix }
        var chunk = s.insert, remainder = ""
        if word {
            let fw = Punct.firstWord(s.insert, trailingSpace: flag("trailingSpace", false))
            chunk = fw.word
            remainder = fw.rest
        }
        let p = Punct.apply(chunk, full: !word, mode: PunctMode.current)
        let rest = p.rest + remainder
        dismiss(keepStream: true)
        live?.take(shown: s.insert, rest: rest, typed: p.typed)
        acceptedBuffer += p.typed
        typeText(p.typed, erase: 0)
        let full = suggestionPrefix + p.typed
        suggestionPrefix += p.typed
        if !word { rememberFact(full, label: suggestionLabel, domain: suggestionDomain, appID: suggestionAppID) }
        if rest.trimmingCharacters(in: .whitespaces).isEmpty, live?.finished != false { finishSuggestion() }
        showRest(rest, after: 0.15)
    }

    func applyReplacement(_ s: Suggestion) {
        dismiss()
        typeText(s.insert, erase: s.erase)
    }

    func advance(_ s: Suggestion) {
        let rest = String(s.insert.dropFirst())
        suggestionPrefix += String(s.insert.prefix(1))
        dismiss(keepStream: true)
        live?.take(shown: s.insert, rest: rest, typed: String(s.insert.prefix(1)))
        showRest(rest, after: 0.08)
    }

    func typeText(_ s: String, erase: Int) {
        func post(key: CGKeyCode, units: [UniChar]?, flags: CGEventFlags = []) {
            for down in [true, false] {
                guard let ev = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else { continue }
                ev.setIntegerValueField(.eventSourceUserData, value: ownMarker)
                if let u = units { ev.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u) }
                if !flags.isEmpty { ev.flags = flags }
                ev.post(tap: .cghidEventTap)
            }
        }
        for _ in 0..<erase { post(key: CGKeyCode(backspaceKey), units: nil) }
        let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        if AppPrefs.get(id, "compat") == .on || Insertion.usesPaste(s) {
            // Compatibility mode: paste instead of synthesising characters, for apps that ignore the latter.
            let pb = NSPasteboard.general
            let saved = pb.string(forType: .string)
            pb.clearContents()
            pb.setString(s, forType: .string)
            post(key: 9, units: nil, flags: .maskCommand)  // ⌘V
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                pb.clearContents()
                if let saved { pb.setString(saved, forType: .string) }
            }
            return
        }
        let units = Array(s.utf16)
        var i = 0
        while i < units.count {
            post(key: 0, units: Array(units[i..<min(i + 16, units.count)]))
            i += 16
        }
    }
}

// MARK: - Main

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        controller.openSettings()
        return true
    }
    func applicationWillTerminate(_ notification: Notification) { ModelRunner.stop() }
}

/// Starts the model server that ships with Ghost Writer. A custom URL is left to whoever runs it.
enum ModelRunner {
    private static var proc: Process?

    static func runtimeBinary() -> URL? {
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("ollama-runtime/ollama")
        if let bundled, FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled }
        let installed = URL(fileURLWithPath: "/Applications/Ollama.app/Contents/Resources/ollama")
        if FileManager.default.isExecutableFile(atPath: installed.path) { return installed }
        return nil
    }

    static func start() {
        guard ModelHome.manages(modelURL()) else { return }
        if proc?.isRunning == true { return }
        if reachable() { return }
        // shortcut: the runner is the Ollama binary copied beside the app, so a Mac without Ollama.app still works
        guard let bin = runtimeBinary() else { Diag.write("no model runner"); return }
        let models = Paths.dir.appendingPathComponent("models")
        try? FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = bin
        p.arguments = ["serve"]
        p.currentDirectoryURL = bin.deletingLastPathComponent()
        var env = ProcessInfo.processInfo.environment
        env["OLLAMA_HOST"] = "http://127.0.0.1:\(ModelHome.port)"
        env["OLLAMA_MODELS"] = models.path
        env["OLLAMA_NOPRUNE"] = "1"
        p.environment = env
        let logURL = Paths.dir.appendingPathComponent("model.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        if let h = try? FileHandle(forWritingTo: logURL) {
            _ = try? h.seekToEnd()
            p.standardOutput = h
            p.standardError = h
        }
        do {
            try p.run()
            proc = p
            Diag.write("model server pid \(p.processIdentifier)")
        } catch {
            Diag.write("model server failed \(error.localizedDescription)")
        }
    }

    static func stop() {
        proc?.terminate()
        proc = nil
    }

    private static func reachable() -> Bool {
        guard let u = URL(string: modelURL() + "/api/version") else { return false }
        var req = URLRequest(url: u)
        req.timeoutInterval = 0.4
        let sem = DispatchSemaphore(value: 0)
        var up = false
        URLSession.shared.dataTask(with: req) { _, resp, _ in
            up = (resp as? HTTPURLResponse)?.statusCode == 200
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 0.5)
        return up
    }
}

let app = NSApplication.shared

/// `Ghost Writer --snapshot <dir>`: renders every settings page to PNG files (for visual checks) without touching the keyboard.
func snapshotSettings(to dir: String) {
    app.setActivationPolicy(.accessory)
    let s = SettingsController(voice: VoiceStore(dir: Paths.dir), stats: Stats(dir: Paths.dir), facts: FactStore(dir: Paths.dir))
    s.window.setFrameOrigin(NSPoint(x: 100, y: 100))
    s.window.orderFront(nil)
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for (i, p) in SettingsController.pages.enumerated() {
        s.sidebar.selectRowIndexes([i], byExtendingSelection: false)
        if p.title == "App Settings", s.appIDs.count > 2 { s.appTable.selectRowIndexes([2], byExtendingSelection: false) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        guard let v = s.window.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
        v.cacheDisplay(in: v.bounds, to: rep)
        let img = NSImage(size: v.bounds.size)
        img.lockFocus()
        s.window.effectiveAppearance.performAsCurrentDrawingAppearance { NSColor.windowBackgroundColor.setFill() }
        NSColor(calibratedWhite: 0.16, alpha: 1).setFill()
        NSRect(origin: .zero, size: v.bounds.size).fill()
        rep.draw(in: NSRect(origin: .zero, size: v.bounds.size))
        img.unlockFocus()
        guard let tiff = img.tiffRepresentation, let out = NSBitmapImageRep(data: tiff) else { continue }
        try? out.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(i)-\(p.title.replacingOccurrences(of: " ", with: "")).png"))
    }
    exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
    snapshotSettings(to: CommandLine.arguments[i + 1])
}

/// `Ghost Writer --probe <seconds>`: after the delay, reads the focused text field of the front app and asks the model for a
/// completion, exactly as typing would (without the keyboard hook). For checking that an app is readable.
if let i = CommandLine.arguments.firstIndex(of: "--probe") {
    let wait = Double(CommandLine.arguments.dropFirst(i + 1).first ?? "3") ?? 3
    Thread.sleep(forTimeInterval: wait)
    let front = NSWorkspace.shared.frontmostApplication
    print("front app:", front?.bundleIdentifier ?? "?")
    guard let ctx = readCaret(allowMidLine: true) else { print("RESULT: cannot read a focused text field here"); exit(1) }
    print("prefix (last 60):", String(ctx.prefix.suffix(60)).debugDescription)
    print("caret rect:", ctx.caretRect)
    var pc = PromptContext(prefix: ctx.prefix, suffix: ctx.suffix)
    pc.appName = front?.localizedName ?? ""
    pc.otherWindows = Relevance.filter(otherWindowsText(frontPID: front?.processIdentifier ?? 0), draft: ctx.prefix)
    print("other windows context:\n" + pc.otherWindows.prefix(700))
    pc.language = Language.note()
    let model = modelName()
    let p = Prompt.build(pc, model: model)
    let raw = LLM.generateSync(model: model, baseURL: modelURL(), prompt: p.prompt, stops: p.stops, numPredict: 22) ?? ""
    print("suggestion:", Clean.completion(raw, prefix: ctx.prefix, suffix: ctx.suffix).debugDescription)
    if let f = focusedFieldFrame() { print("field frame:", f, "accessory spot free:", AccessoryButton.isFree(CGRect(x: f.maxX - 24, y: f.minY - 28, width: 24, height: 24))) }
    if let t = Typo.check(prefix: ctx.prefix, ignore: []) { print("typo fix:", t.word, "->", t.replacement) }
    exit(0)
}

app.setActivationPolicy(ProcessInfo.processInfo.environment["GHOSTY_REGULAR"] != nil ? .regular : .accessory)  // regular only for UI checks
let appDelegate = AppDelegate()
app.delegate = appDelegate
let controller = Controller()
controller.start()
app.run()
