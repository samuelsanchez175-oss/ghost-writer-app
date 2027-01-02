import Cocoa
import ScreenCaptureKit
import Vision

// The words on screen, for finishing what the user retypes and as context for the model. Two sources: Accessibility, and
// a picture of the screen for text that apps don't expose. Pictures stay in memory just long enough to read and are never saved.

enum OCR {
    /// The text lines in an image that shows `area` of the screen.
    static func lines(in image: CGImage, area: CGRect) -> [SeenLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { r in
            guard let t = r.topCandidates(1).first?.string else { return nil }
            let b = r.boundingBox   // 0...1, with the origin at the bottom left
            return SeenLine(text: t, rect: CGRect(x: area.minX + b.minX * area.width, y: area.minY + (1 - b.maxY) * area.height,
                                                  width: b.width * area.width, height: b.height * area.height))
        }
    }
}

/// Keeps the text last seen on screen. Asking never waits: looking happens in the background. Use from the main thread.
final class ScreenReader {
    private var timing = LookTiming()
    private var accessible: (at: Date, blocks: [String]) = (.distantPast, [])
    private var pictured: (at: Date, field: CGRect?, lines: [SeenLine], blocks: [String]) = (.distantPast, nil, [], [])
    private var near: (at: Date, caret: CGRect, lines: [String]) = (.distantPast, .zero, [])
    private var cropEpoch: UUID?
    private var waiters: [([String]) -> Void] = []
    private var walking = false, capturing = false, cropping = false
    private var noPictureUntil = Date.distantPast
    private let queue = DispatchQueue(label: "ghosty.visible-text", qos: .utility)
    static let keep: TimeInterval = 120
    var onNewText: (() -> Void)?

    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    /// The user scrolled, clicked or changed app, so what was read may be out of date.
    func screenMoved() { timing.screenMoved() }

    /// Call for every typed key. Looks at the screen when typing starts again after a pause, or after the screen changed.
    func keyTyped() {
        let thisWindow = flag("screenAware", true), others = flag("otherWindows", true), picture = flag("screenOCR", true) && ScreenReader.allowed
        guard thisWindow || others || picture else { accessible.blocks = []; pictured.lines = []; pictured.blocks = []; return }
        guard timing.key() else { return }
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        if (thisWindow || others) && !walking {
            walking = true
            queue.async { [weak self] in
                let found = visibleParagraphs(frontPID: pid, thisWindow: thisWindow, others: others)
                DispatchQueue.main.async { self?.accessible = (Date(), found); self?.walking = false; self?.onNewText?() }
            }
        }
        if picture, !capturing, Date() > noPictureUntil, #available(macOS 14.0, *) {
            capturing = true
            let field = focusedFieldFrame(), wide = others, started = Date()
            Task.detached(priority: .utility) { [weak self] in
                let lines = SeenText.outside(field, await ScreenReader.look(pid: pid, field: field, everything: wide))
                let blocks = SeenText.paragraphs(lines)
                await MainActor.run { [weak self] in self?.pictured = (Date(), field, lines, blocks); self?.capturing = false; self?.onNewText?()
                    // Reading a picture takes real work: on a Mac too loaded to do it quickly, leave long gaps.
                    let took = Date().timeIntervalSince(started)
                    if took > 4 { self?.noPictureUntil = Date().addingTimeInterval(min(600, took * 10)) }
                }
            }
        }
    }

    /// The rest of the sentence the user is retyping from the screen, or nil. Text read through Accessibility is exact, so
    /// it goes first.
    func continuation(of draft: String, maxWords: Int) -> String? {
        let now = Date()
        for (at, blocks) in [(accessible.at, accessible.blocks), (pictured.at, pictured.blocks)] where now.timeIntervalSince(at) < Self.keep {
            if let t = ScreenCopy.continuation(of: draft, in: blocks, maxWords: maxWords) { return t }
        }
        return nil
    }

    /// Reads a tight crop around the caret, including one- and two-word labels. Does not wait for a pause, and does not replace the wider picture used to finish a retyped sentence. Calls `done` on the main queue.
    func freshLabels(caret: CGRect, field: CGRect?, done: @escaping ([String]) -> Void) {
        guard flag("screenOCR", true), Self.allowed, #available(macOS 14.0, *) else { done([]); return }
        if Date().timeIntervalSince(near.at) < 2,
           abs(near.caret.midX - caret.midX) < 80, abs(near.caret.midY - caret.midY) < 40 {
            done(near.lines); return
        }
        waiters.append(done)
        if cropping { return }
        cropping = true
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        let epoch = UUID()
        cropEpoch = epoch
        // shortcut: a crop that takes longer than 3s lets the suggestion go out with the previous read
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.cropEpoch == epoch else { return }
            self.cropEpoch = nil
            self.cropping = false
            let pending = self.waiters
            self.waiters = []
            pending.forEach { $0(self.near.lines) }
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            let lines = await ScreenReader.cropLook(pid: pid, caret: caret, field: field)
            let texts = lines.map { $0.text }
            await MainActor.run { [weak self] in
                guard let self else { return }
                let current = self.cropEpoch == epoch
                // A newer crop owns the read. A timed-out crop can still refresh the cache once nothing else is in flight.
                if current || self.cropEpoch == nil { self.near = (Date(), caret, texts) }
                guard current else { return }
                self.cropping = false
                self.cropEpoch = nil
                let pending = self.waiters
                self.waiters = []
                pending.forEach { $0(texts) }
            }
        }
    }

    /// Short lines above the caret from the wider picture. The fresh crop is what the next suggestion waits on.
    func labels(caret: CGRect, field: CGRect?) -> [String] {
        guard flag("screenOCR", true), Date().timeIntervalSince(pictured.at) < Self.keep else { return [] }
        return SeenText.above(caret: caret, field: field, pictured.lines)
    }

    /// What is on screen that bears on the draft, for the model.
    func text(field: CGRect?, caret: CGRect, draft: String) -> String {
        var parts: [String] = []
        // Paragraphs that share words with the draft, plus the lines around the caret even when they share none.
        if Date().timeIntervalSince(accessible.at) < Self.keep {
            let related = Relevance.filter(accessible.blocks.map { String($0.prefix(300)) }.joined(separator: "\n"), draft: draft, maxChars: 500)
            if !related.isEmpty { parts.append(related) }
        }
        guard flag("screenOCR", true), Date().timeIntervalSince(pictured.at) < Self.keep else { return parts.joined(separator: "\n") }
        let above = SeenText.above(caret: caret, field: field, pictured.lines)
        let labels = ScreenLines.labels(above)
        let sentences = ScreenLines.clean(above, draft: draft)
        if !labels.isEmpty { parts.append(labels) }
        if !sentences.isEmpty { parts.append(sentences) }
        return parts.joined(separator: "\n")
    }

    /// Captures the display being typed on, or only the window in use when other windows are switched off, and reads it.
    /// Apps where recording is off are left out of the picture.
    @available(macOS 14.0, *)
    private static func look(pid: pid_t, field: CGRect?, everything: Bool) async -> [SeenLine] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return [] }
        func mayRead(_ a: SCRunningApplication) -> Bool {
            a.processID != getpid() && AppPrefs.recording(app: a.bundleIdentifier, domain: nil, global: true)
        }
        let mine = content.windows.first { $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.frame.width > 200 }
        let at = field.map { CGPoint(x: $0.midX, y: $0.midY) } ?? mine.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) } ?? .zero
        let filter: SCContentFilter, area: CGRect
        if everything {
            guard let display = content.displays.first(where: { $0.frame.contains(at) }) ?? content.displays.first else { return [] }
            filter = SCContentFilter(display: display, including: content.applications.filter(mayRead), exceptingWindows: [])
            area = display.frame
        } else {
            guard let w = mine, let owner = w.owningApplication, mayRead(owner) else { return [] }
            filter = SCContentFilter(desktopIndependentWindow: w)
            area = w.frame
        }
        let config = SCStreamConfiguration()
        config.width = Int(area.width * 2)
        config.height = Int(area.height * 2)
        config.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return [] }
        return OCR.lines(in: image, area: area)
    }

    /// The band around the caret only, so a label read does not OCR the whole display.
    @available(macOS 14.0, *)
    private static func cropLook(pid: pid_t, caret: CGRect, field: CGRect?) async -> [SeenLine] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return [] }
        func mayRead(_ a: SCRunningApplication) -> Bool {
            a.processID != getpid() && AppPrefs.recording(app: a.bundleIdentifier, domain: nil, global: true)
        }
        let at = CGPoint(x: (field ?? caret).midX, y: (field ?? caret).midY)
        guard let display = content.displays.first(where: { $0.frame.contains(at) }) ?? content.displays.first else { return [] }
        if let owner = content.applications.first(where: { $0.processID == pid }), !mayRead(owner) { return [] }
        let crop = SeenText.neighborhood(caret: caret, field: field, limit: display.frame)
        guard !crop.isNull else { return [] }
        let filter = SCContentFilter(display: display, including: content.applications.filter(mayRead), exceptingWindows: [])
        let local = SeenText.localCrop(crop, display: display.frame)
        let config = SCStreamConfiguration()
        config.sourceRect = local
        config.width = max(1, Int(local.width * 2))
        config.height = max(1, Int(local.height * 2))
        config.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return [] }
        return OCR.lines(in: image, area: crop)
    }
}
