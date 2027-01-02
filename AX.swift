import Cocoa
import ApplicationServices

// Accessibility helpers: reading the focused field, caret/selection geometry and window context.

func axAttr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
}

struct FieldContext {
    let element: AXUIElement
    let prefix: String
    let suffix: String        // rest of the current line after the caret (mid-line completion)
    let caretRect: CGRect     // AX coordinates (top-left origin)
    var caretIndex: Int = 0   // UTF-16 offset of the caret in the whole field
    var estimated = false     // the app did not say where the caret is, so `caretRect` is a guess
    var label = ""            // accessible name: description, linked label, or placeholder

    var windowTitle: String {
        guard let w = axAttr(element, kAXWindowAttribute as String) else { return "" }
        return axAttr(w as! AXUIElement, kAXTitleAttribute as String) as? String ?? ""
    }

    /// Host of the page shown in the window (browsers expose it as AXDocument), for per-site instructions.
    var domain: String? {
        guard let w = axAttr(element, kAXWindowAttribute as String),
              let doc = axAttr(w as! AXUIElement, kAXDocumentAttribute as String) as? String,
              let host = URL(string: doc)?.host else { return nil }
        return host
    }

    /// Text visible elsewhere in the window, gathered through Accessibility (no screen recording needed).
    func screenText(budget: Int = 700) -> String {
        guard let w = axAttr(element, kAXWindowAttribute as String) else { return "" }
        return collectText(w as! AXUIElement, skip: element, budget: budget)
    }
}

/// Visible static text / text fields under `root` (secure fields are never read).
func collectText(_ root: AXUIElement, skip: AXUIElement?, budget: Int, maxNodes: Int = 400) -> String {
    var out: [String] = []
    var visited = 0
    func walk(_ el: AXUIElement, _ depth: Int) {
        guard depth < 7, visited < maxNodes else { return }
        visited += 1
        if let s = skip, CFEqual(el, s) { return }
        let role = axAttr(el, kAXRoleAttribute as String) as? String ?? ""
        let sub = axAttr(el, kAXSubroleAttribute as String) as? String ?? ""
        if role == "AXSecureTextField" || sub == "AXSecureTextField" { return }
        if role == "AXStaticText" || role == "AXTextArea" || role == "AXTextField" {
            if let v = axAttr(el, kAXValueAttribute as String) as? String {
                let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.count > 2 { out.append(contentsOf: t.suffix(600).split(separator: "\n").map { String($0.suffix(240)) }) }
            }
        }
        if let kids = axAttr(el, kAXChildrenAttribute as String) as? [AXUIElement] {
            for k in kids { walk(k, depth + 1) }
        }
    }
    walk(root, 0)
    let body = ScreenLines.clean(out, draft: "", maxChars: budget)
    let labels = ScreenLines.labels(out)
    if labels.isEmpty { return body }
    if body.isEmpty { return labels }
    return labels + "\n" + body
}

/// Every paragraph of text in a window, joined across links and bold runs. Goes deep, because web pages nest far down,
/// so it stops at `deadline`. Secure fields and `skip` (the field being typed in) are never read.
func paragraphs(in root: AXUIElement, skip: AXUIElement?, deadline: Date) -> [String] {
    var out: [String] = [], run = ""
    func flush() {
        let t = run.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.contains(" ") { out.append(t) }
        run = ""
    }
    func walk(_ el: AXUIElement, _ depth: Int) {
        guard depth < 60, Date() < deadline else { return }
        if let s = skip, CFEqual(el, s) { return }
        let role = axAttr(el, kAXRoleAttribute as String) as? String ?? ""
        if role == "AXSecureTextField" || role == "AXMenuBar" { return }
        if role == "AXStaticText" {
            guard let v = axAttr(el, kAXValueAttribute as String) as? String, !v.isEmpty else { return }
            if let a = run.last, let b = v.first, !a.isWhitespace, !b.isWhitespace, b.isLetter || b.isNumber { run += " " }
            run += v.prefix(4000)
            return
        }
        if role == "AXTextArea" || role == "AXTextField" {
            if axAttr(el, kAXSubroleAttribute as String) as? String == "AXSecureTextField" { return }
            flush()
            if let v = axAttr(el, kAXValueAttribute as String) as? String { out += v.prefix(20_000).split(separator: "\n").map(String.init) }
            return
        }
        let inline = role == "AXLink"
        if !inline { flush() }
        for k in axAttr(el, kAXChildrenAttribute as String) as? [AXUIElement] ?? [] { walk(k, depth + 1) }
        if !inline { flush() }
    }
    walk(root, 0)
    flush()
    return out
}

/// The text of the windows on screen, through Accessibility. Apps where recording is off are skipped.
func visibleParagraphs(frontPID: pid_t, thisWindow: Bool, others: Bool, seconds: Double = 1.5) -> [String] {
    let deadline = Date().addingTimeInterval(seconds)
    let field = focusedElement()
    let front = field.flatMap { axAttr($0, kAXWindowAttribute as String) }.map { $0 as! AXUIElement }
    func mayRead(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier.map { AppPrefs.recording(app: $0, domain: nil, global: true) } ?? false
    }
    var out: [String] = []
    if thisWindow, let w = front, mayRead(frontPID) { out += paragraphs(in: w, skip: field, deadline: deadline) }
    guard others, let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return out }
    var pids: [pid_t] = []
    for w in list where (w[kCGWindowLayer as String] as? Int) == 0 {
        if let p = w[kCGWindowOwnerPID as String] as? pid_t, p != getpid(), !pids.contains(p), mayRead(p) { pids.append(p) }
    }
    for pid in pids.prefix(4) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        for w in axAttr(app, kAXWindowsAttribute as String) as? [AXUIElement] ?? [] where Date() < deadline {
            if let f = front, CFEqual(f, w) { continue }
            if axAttr(w, kAXMinimizedAttribute as String) as? Bool == true { continue }
            out += paragraphs(in: w, skip: field, deadline: deadline)
        }
    }
    return out
}

/// When each app was last brought forward. A window left open since this morning is not what you are working on.
enum RecentApps {
    private static let lock = NSLock()
    private static var seen: [String: Date] = [:]
    static func touch(_ id: String) { lock.lock(); defer { lock.unlock() }; seen[id] = Date() }
    static func isRecent(_ id: String, within: TimeInterval = 900) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return seen[id].map { Date().timeIntervalSince($0) < within } ?? false
    }
}

private var otherWindowsCache: (at: Date, pid: pid_t, text: String)?

/// Text from the other windows currently visible on screen (other apps, other windows), most recent first.
/// Skips password managers and any app where recording is switched off. Cached for a few seconds.
func otherWindowsText(frontPID: pid_t, totalBudget: Int = 900, maxWindows: Int = 4) -> String {
    if let c = otherWindowsCache, c.pid == frontPID, Date().timeIntervalSince(c.at) < 6 { return c.text }
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return "" }
    var parts: [String] = []
    var used = 0
    var seenWindows = 0
    for w in list {
        guard seenWindows < maxWindows, used < totalBudget else { break }
        guard (w[kCGWindowLayer as String] as? Int) == 0, let pid = w[kCGWindowOwnerPID as String] as? pid_t,
              pid != getpid(), let b = w[kCGWindowBounds as String] as? [String: CGFloat],
              (b["Width"] ?? 0) > 200, (b["Height"] ?? 0) > 120 else { continue }
        let isFrontWindow = pid == frontPID
        guard let running = NSRunningApplication(processIdentifier: pid), let id = running.bundleIdentifier,
              AppPrefs.recording(app: id, domain: nil, global: true),
              RecentApps.isRecent(id) || isFrontWindow else { continue }
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.25)
        guard let wins = axAttr(appEl, kAXWindowsAttribute as String) as? [AXUIElement], !wins.isEmpty else { continue }
        // Match the AX window to this on-screen window by position; fall back to the app's first window.
        var match = wins[0]
        for cand in wins {
            if let pv = axAttr(cand, kAXPositionAttribute as String) {
                var pt = CGPoint.zero
                if AXValueGetValue(pv as! AXValue, .cgPoint, &pt), abs(pt.x - (b["X"] ?? 0)) < 6, abs(pt.y - (b["Y"] ?? 0)) < 6 { match = cand; break }
            }
        }
        let title = axAttr(match, kAXTitleAttribute as String) as? String ?? ""
        // Keep sentence-like lines only; sidebar labels, file names and button captions are noise.
        let raw = collectText(match, skip: nil, budget: 700, maxNodes: 200)
        let text = String(raw.split(separator: "\n").filter { $0.split(separator: " ").count >= 4 }.joined(separator: "\n").prefix(min(350, totalBudget - used)))
        guard !text.isEmpty else { continue }
        seenWindows += 1
        used += text.count
        let name = running.localizedName ?? id
        parts.append("[\(name)\(title.isEmpty ? "" : " — " + title)\(isFrontWindow ? ", another window" : "")]\n" + text)
    }
    let result = parts.joined(separator: "\n\n")
    otherWindowsCache = (Date(), frontPID, result)
    return result
}

/// Other windows' text without waiting for it: reading it can take seconds, and the main thread also runs the keyboard hook.
/// Hands out the last copy and refreshes it in the background. Use from the main thread.
final class OtherWindows {
    private let queue = DispatchQueue(label: "ghosty.other-windows", qos: .utility)
    private var latest: (at: Date, pid: pid_t, text: String)?
    private var refreshing = false

    func text(frontPID: pid_t) -> String {
        let usable = latest.flatMap { $0.pid == frontPID && Date().timeIntervalSince($0.at) < 60 ? $0 : nil }
        if usable == nil || Date().timeIntervalSince(usable!.at) > 6 { refresh(frontPID: frontPID) }
        return usable?.text ?? ""
    }

    func refresh(frontPID: pid_t) {
        guard !refreshing else { return }
        refreshing = true
        queue.async {
            let text = otherWindowsText(frontPID: frontPID)
            DispatchQueue.main.async { self.latest = (Date(), frontPID, text); self.refreshing = false }
        }
    }
}

private func focusedElement() -> AXUIElement? {
    // The system-wide query fails in Chrome and many Electron apps; asking the front app directly works there.
    var focus = axAttr(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as String)
    if focus == nil, let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() {
        focus = axAttr(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedUIElementAttribute as String)
    }
    guard let f = focus else { return nil }
    let el = f as! AXUIElement
    if let sub = axAttr(el, kAXSubroleAttribute as String) as? String, sub == "AXSecureTextField" { return nil }
    if let role = axAttr(el, kAXRoleAttribute as String) as? String, role == "AXSecureTextField" { return nil }
    return el
}

private func boundsFor(_ el: AXUIElement, location: Int, length: Int) -> CGRect? {
    var r = CFRange(location: location, length: length)
    guard let rv = AXValueCreate(.cfRange, &r) else { return nil }
    var out: CFTypeRef?
    guard AXUIElementCopyParameterizedAttributeValue(el, kAXBoundsForRangeParameterizedAttribute as CFString, rv, &out) == .success,
          let bv = out else { return nil }
    var rect = CGRect.zero
    guard AXValueGetValue(bv as! AXValue, .cgRect, &rect), rect.height > 0 else { return nil }
    return rect
}

/// Screen rect (AX coordinates) of `length` characters ending `back` characters before the caret, if the app reports it.
func rectBeforeCaret(_ ctx: FieldContext, back: Int, length: Int) -> CGRect? {
    let loc = ctx.caretIndex - back - length
    guard loc >= 0, length > 0 else { return nil }
    return boundsFor(ctx.element, location: loc, length: length)
}

/// Bounds of a character range, for highlighting.
func rectOfRange(_ el: AXUIElement, location: Int, length: Int) -> CGRect? { boundsFor(el, location: location, length: length) }

/// Whether the field lets us replace text through Accessibility (needed to fix a word that is not at the caret).
func canReplaceText(_ el: AXUIElement) -> Bool {
    var settable = DarwinBoolean(false)
    return AXUIElementIsAttributeSettable(el, kAXSelectedTextAttribute as CFString, &settable) == .success && settable.boolValue
}

/// Replaces a range of the field's text and puts the caret back where it was (shifted by the length change).
func replaceRange(_ el: AXUIElement, location: Int, length: Int, with text: String, caret: Int) -> Bool {
    var r = CFRange(location: location, length: length)
    guard let rv = AXValueCreate(.cfRange, &r),
          AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, rv) == .success,
          AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, text as CFString) == .success else { return false }
    var c = CFRange(location: max(0, caret + (text as NSString).length - length), length: 0)
    if let cv = AXValueCreate(.cfRange, &c) { _ = AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, cv) }
    return true
}

/// The caret context, or nil when text is selected / the field can't be read.
/// With `allowMidLine` false it also returns nil when text follows the caret on the same line.
func readCaret(allowMidLine: Bool) -> FieldContext? {
    guard let el = focusedElement(),
          let text = axAttr(el, kAXValueAttribute as String) as? String,
          let rangeVal = axAttr(el, kAXSelectedTextRangeAttribute as String) else { return nil }
    var sel = CFRange()
    guard AXValueGetValue(rangeVal as! AXValue, .cfRange, &sel), sel.length == 0 else { return nil }
    let ns = text as NSString
    let caret = sel.location
    guard caret <= ns.length else { return nil }

    var suffix = ""
    if caret < ns.length {
        let rest = ns.substring(from: caret)
        let line = String(rest.prefix(while: { $0 != "\n" }))
        if !line.allSatisfy({ $0 == " " || $0 == "\t" }) {
            guard allowMidLine else { return nil }
            suffix = String(line.prefix(200))
        }
    }
    let start = max(0, caret - 1200)
    let prefix = ns.substring(with: NSRange(location: start, length: caret - start))

    var found = boundsFor(el, location: max(0, caret - 1), length: caret > 0 ? 1 : 0)
    // A line break's bounds are at the end of the line above, so use the character after the caret instead.
    if prefix.hasSuffix("\n") { found = caret < ns.length ? boundsFor(el, location: caret, length: 1).map { CGRect(x: $0.minX, y: $0.minY, width: 0, height: $0.height) } : nil }
    if found == nil, caret < ns.length, !prefix.hasSuffix("\n") { found = boundsFor(el, location: caret, length: 1) }   // empty field or caret at the start
    var estimated = false
    if found == nil, let fr = focusedFieldFrame() { found = CGRect(x: fr.minX + 6, y: fr.minY + 4, width: 0, height: 16); estimated = true }
    guard var rect = found else { return nil }
    if caret == 0 { rect.size.width = 0 }
    return FieldContext(element: el, prefix: prefix, suffix: suffix, caretRect: rect, caretIndex: caret, estimated: estimated, label: fieldLabel(el, value: text))
}

func axFrame(_ el: AXUIElement) -> CGRect? {
    guard let pv = axAttr(el, kAXPositionAttribute as String), let sv = axAttr(el, kAXSizeAttribute as String) else { return nil }
    var pt = CGPoint.zero, sz = CGSize.zero
    guard AXValueGetValue(pv as! AXValue, .cgPoint, &pt), AXValueGetValue(sv as! AXValue, .cgSize, &sz), sz.width > 1, sz.height > 1 else { return nil }
    return CGRect(origin: pt, size: sz)
}

/// The name of the control, not its current text. Chrome puts a <label> in AXDescription.
func fieldLabel(_ el: AXUIElement, value: String) -> String {
    let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
    func clean(_ raw: String?) -> String? {
        guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), t.count > 1, t.count <= 80, t != value else { return nil }
        return t
    }
    if let s = clean(axAttr(el, kAXDescriptionAttribute as String) as? String) { return s }
    if let titleEl = axAttr(el, kAXTitleUIElementAttribute as String) {
        let e = titleEl as! AXUIElement
        if let s = clean(axAttr(e, kAXValueAttribute as String) as? String) { return s }
    }
    if let s = clean(axAttr(el, "AXPlaceholderValue") as? String) { return s }
    if let s = clean(axAttr(el, kAXTitleAttribute as String) as? String) { return s }
    return ""
}

/// Short static text just above or to the left of the field. shortcut: climbs four parents and reads 250 nodes, so a label further out in the page is missed.
func nearbyLabels(_ el: AXUIElement) -> [String] {
    guard let field = axFrame(el) else { return [] }
    var root = el
    for _ in 0..<4 {
        guard let p = axAttr(root, kAXParentAttribute as String) else { break }
        root = p as! AXUIElement
    }
    var found: [(CGRect, String)] = []
    var seen = 0
    func consider(_ node: AXUIElement) {
        if CFEqual(node, el) { return }
        guard axAttr(node, kAXRoleAttribute as String) as? String == "AXStaticText",
              let raw = axAttr(node, kAXValueAttribute as String) as? String else { return }
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count > 1, t.count <= 60, let r = axFrame(node), axNear(r, field) else { return }
        found.append((r, t))
    }
    func walk(_ node: AXUIElement, _ depth: Int) {
        guard depth < 8, seen < 250 else { return }
        seen += 1
        consider(node)
        guard depth < 7, let kids = axAttr(node, kAXChildrenAttribute as String) as? [AXUIElement] else { return }
        for k in kids { walk(k, depth + 1) }
    }
    walk(root, 0)
    return found.sorted { $0.0.minY < $1.0.minY }.map { $0.1 }
}

/// AX coordinates, top-left origin. A label sits just above the box or on its left.
func axNear(_ line: CGRect, _ field: CGRect) -> Bool {
    let above = line.maxY <= field.minY + 6 && field.minY - line.maxY < 520
        && line.midX > field.minX - 160 && line.midX < field.maxX + 160
    let left = line.maxX <= field.minX + 6 && field.minX - line.maxX < 360
        && line.midY > field.minY - 24 && line.midY < field.maxY + 24
    return above || left
}

struct SelectionContext {
    let text: String
    let before: String
    let after: String
    let rect: CGRect
}

/// A short selected phrase (up to three words) with the sentence around it.
func readSelection() -> SelectionContext? {
    guard let el = focusedElement(),
          let text = axAttr(el, kAXValueAttribute as String) as? String,
          let rangeVal = axAttr(el, kAXSelectedTextRangeAttribute as String) else { return nil }
    var sel = CFRange()
    guard AXValueGetValue(rangeVal as! AXValue, .cfRange, &sel), sel.length > 0, sel.length <= 40 else { return nil }
    let ns = text as NSString
    guard sel.location + sel.length <= ns.length else { return nil }
    let selected = ns.substring(with: NSRange(location: sel.location, length: sel.length))
    let words = selected.split(separator: " ")
    guard !words.isEmpty, words.count <= 3, selected.contains(where: { $0.isLetter }) else { return nil }
    let bStart = max(0, sel.location - 160)
    let before = ns.substring(with: NSRange(location: bStart, length: sel.location - bStart))
    let aEnd = min(ns.length, sel.location + sel.length + 100)
    let after = ns.substring(with: NSRange(location: sel.location + sel.length, length: aEnd - sel.location - sel.length))
    guard let rect = boundsFor(el, location: sel.location, length: sel.length) else { return nil }
    return SelectionContext(text: selected, before: before, after: after, rect: rect)
}

/// Frame (AX coordinates) of the focused text field, for placing the floating accessory button.
func focusedFieldFrame() -> CGRect? {
    guard let el = focusedElement(), axAttr(el, kAXValueAttribute as String) is String,
          let pv = axAttr(el, kAXPositionAttribute as String), let sv = axAttr(el, kAXSizeAttribute as String) else { return nil }
    var pt = CGPoint.zero, sz = CGSize.zero
    guard AXValueGetValue(pv as! AXValue, .cgPoint, &pt), AXValueGetValue(sv as! AXValue, .cgSize, &sz), sz.width > 40, sz.height > 12 else { return nil }
    return CGRect(origin: pt, size: sz)
}
