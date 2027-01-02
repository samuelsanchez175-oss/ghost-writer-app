import Foundation
import AppKit
import IOKit.ps

// Feature logic that needs no window: shortcuts, completion length, punctuation rules, emoji options,
// per-app preferences, battery mode and statistics series. Tested by Tests.swift.

// MARK: - Shortcuts

struct Shortcut: Codable, Equatable {
    var keyCode: Int
    var mods: UInt64

    static let modMask: UInt64 = CGEventFlags.maskCommand.rawValue | CGEventFlags.maskControl.rawValue
        | CGEventFlags.maskAlternate.rawValue | CGEventFlags.maskShift.rawValue

    func matches(key: Int64, flags: CGEventFlags) -> Bool {
        Int(key) == keyCode && (flags.rawValue & Shortcut.modMask) == mods
    }

    static let keyNames: [Int: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
        16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
        30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "↩", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",",
        44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space", 50: "`", 51: "⌫", 53: "⎋", 123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]

    var display: String {
        var s = ""
        if mods & CGEventFlags.maskControl.rawValue != 0 { s += "⌃" }
        if mods & CGEventFlags.maskAlternate.rawValue != 0 { s += "⌥" }
        if mods & CGEventFlags.maskShift.rawValue != 0 { s += "⇧" }
        if mods & CGEventFlags.maskCommand.rawValue != 0 { s += "⌘" }
        return s + (Shortcut.keyNames[keyCode] ?? "key \(keyCode)")
    }

    static func from(event: NSEvent) -> Shortcut {
        var m: UInt64 = 0
        let f = event.modifierFlags
        if f.contains(.control) { m |= CGEventFlags.maskControl.rawValue }
        if f.contains(.option) { m |= CGEventFlags.maskAlternate.rawValue }
        if f.contains(.shift) { m |= CGEventFlags.maskShift.rawValue }
        if f.contains(.command) { m |= CGEventFlags.maskCommand.rawValue }
        return Shortcut(keyCode: Int(event.keyCode), mods: m)
    }
}

enum Shortcuts {
    static let ctrl = CGEventFlags.maskControl.rawValue
    static let opt = CGEventFlags.maskAlternate.rawValue
    static let cmd = CGEventFlags.maskCommand.rawValue

    /// Every configurable action with its default (nil = unassigned).
    static let defaultsByID: [String: Shortcut?] = [
        "nextWord": Shortcut(keyCode: 48, mods: 0),
        "full": Shortcut(keyCode: 50, mods: 0),
        "force": Shortcut(keyCode: 50, mods: ctrl),
        "toggleApp": Shortcut(keyCode: 50, mods: ctrl | opt | cmd),
        "toggleGlobal": nil,
        "alternatives": Shortcut(keyCode: 49, mods: ctrl | opt),
        "synonyms": nil,
    ]

    static func get(_ id: String) -> Shortcut? {
        if let s = defaults.string(forKey: "shortcut.\(id)") {
            if s == "none" { return nil }
            if let d = s.data(using: .utf8), let sc = try? JSONDecoder().decode(Shortcut.self, from: d) { return sc }
        }
        return defaultsByID[id] ?? nil
    }

    static func set(_ id: String, _ sc: Shortcut?) {
        guard let sc else { defaults.set("none", forKey: "shortcut.\(id)"); return }
        if let d = try? JSONEncoder().encode(sc), let s = String(data: d, encoding: .utf8) { defaults.set(s, forKey: "shortcut.\(id)") }
    }

    static func reset(_ id: String) { defaults.removeObject(forKey: "shortcut.\(id)") }
}

// MARK: - Completion length

enum Length: String, CaseIterable {
    case word, short, medium, long

    var title: String {
        switch self {
        case .word: return "Current word only"
        case .short: return "Short (~ 1 – 2 words)"
        case .medium: return "Medium (~ 2 – 4 words)"
        case .long: return "Long (~ 5 – 10 words)"
        }
    }
    var tokens: Int {
        switch self { case .word: return 8; case .short: return 10; case .medium: return 22; case .long: return 48 }
    }
    var shorter: Length {
        switch self { case .long: return .medium; case .medium: return .short; default: return self }
    }
    static var current: Length { Length(rawValue: setting("length", "medium")) ?? .medium }

    /// "Current word only": finish the word being typed, never suggest the next one.
    static func finishWordOnly(_ completion: String, prefix: String) -> String? {
        guard let last = prefix.last, last.isLetter || last.isNumber || last == "'" else { return nil }
        let w = String(completion.prefix(while: { $0.isLetter || $0.isNumber || $0 == "'" || $0 == "’" }))
        return w.isEmpty ? nil : w
    }
}

// MARK: - How suggestions sound, and how readily they appear

enum WritingStyle: String, CaseIterable {
    case mine, casual, developer, professional

    var title: String {
        switch self {
        case .mine: return "Like my own writing"
        case .casual: return "Casual"
        case .developer: return "Developer jargon"
        case .professional: return "Professional"
        }
    }
    var note: String {
        switch self {
        case .mine: return ""
        case .casual: return "They are relaxed and chatty, with short everyday words and contractions."
        case .developer: return "They are a software developer and use developer jargon: repos, branches, pull requests, builds, tests, endpoints, deploys, refactoring."
        case .professional: return "They are writing for work: polite, clear and complete sentences, without slang."
        }
    }
    /// Small models follow examples far better than descriptions.
    var samples: [String] {
        switch self {
        case .mine: return []
        case .casual: return ["No worries, just let me know whenever you get a sec.",
                              "I'm down for whatever works for you guys.",
                              "Honestly this turned out way better than I expected.",
                              "Wanna grab lunch on Friday if you're around?",
                              "Sorry, totally forgot to text you back."]
        case .developer: return ["Rebase the branch onto main and squash the fixup commits.",
                                 "CI is red because the lockfile is out of sync.",
                                 "The endpoint returns a 500 when the payload is empty.",
                                 "Can you add a unit test for that edge case?",
                                 "Move this into a shared helper so both components can import it.",
                                 "Profile the query first, it's probably missing an index."]
        case .professional: return ["Thank you for your patience while we reviewed the proposal.",
                                    "Please let me know if you have any questions.",
                                    "I have attached the updated schedule for your review.",
                                    "We would be happy to arrange a call next week.",
                                    "The team has completed the first phase on time."]
        }
    }
    static var current: WritingStyle { WritingStyle(rawValue: setting("style", "mine")) ?? .mine }
}

enum Eagerness: String, CaseIterable {
    case sure, balanced, always

    var title: String {
        switch self {
        case .sure: return "Only when sure"
        case .balanced: return "Balanced"
        case .always: return "As often as possible"
        }
    }
    /// How likely each suggested word has to be, by the model's own estimate.
    var least: Double {
        switch self { case .sure: return 0.5; case .balanced: return 0.2; case .always: return 0 }
    }
    static var current: Eagerness { Eagerness(rawValue: setting("eagerness", "balanced")) ?? .balanced }
}

// MARK: - Trailing punctuation

enum PunctMode: String, CaseIterable {
    case always, withFull, never
    var title: String {
        switch self {
        case .always: return "Always"
        case .withFull: return "Only with full completion"
        case .never: return "Never"
        }
    }
    static var current: PunctMode { PunctMode(rawValue: setting("punct", "withFull")) ?? .withFull }
}

enum Punct {
    static let marks: Set<Character> = [".", ",", ";", ":", "!", "?"]

    /// Splits trailing sentence punctuation off `s`: ("there,", ",") style.
    static func split(_ s: String) -> (body: String, trail: String) {
        var body = s
        var trail = ""
        while let l = body.last, marks.contains(l) { trail = String(l) + trail; body.removeLast() }
        return (body, trail)
    }

    /// The text to type now and the part that stays as the remaining suggestion.
    static func apply(_ chunk: String, full: Bool, mode: PunctMode) -> (typed: String, rest: String) {
        let keep: Bool
        switch mode {
        case .always: keep = true
        case .withFull: keep = full
        case .never: keep = false
        }
        if keep { return (chunk, "") }
        let sp = split(chunk)
        if sp.trail.isEmpty || sp.body.trimmingCharacters(in: .whitespaces).isEmpty { return (chunk, "") }
        return (sp.body, sp.trail)
    }

    /// First word of a suggestion (with its leading spaces); `trailingSpace` also takes the space after it.
    static func firstWord(_ s: String, trailingSpace: Bool) -> (word: String, rest: String) {
        let chars = Array(s)
        var i = 0
        while i < chars.count, chars[i] == " " { i += 1 }
        while i < chars.count, chars[i] != " " { i += 1 }
        if trailingSpace, i < chars.count, chars[i] == " " { i += 1 }
        return (String(chars[0..<i]), String(chars[i...]))
    }
}

// MARK: - Emoji options

extension Emoji {
    static let emoticons: [(String, String)] = [
        (":-)", "🙂"), (":)", "🙂"), (";-)", "😉"), (";)", "😉"), (":-(", "🙁"), (":(", "🙁"), (":-D", "😄"), (":D", "😄"),
        ("<3", "❤️"), (":-P", "😛"), (":P", "😛"), (":'(", "😢"), (":-O", "😮"), (":O", "😮"), (":-|", "😐"), (":|", "😐"),
        ("xD", "😆"), ("XD", "😆"), (":*", "😘"), ("B)", "😎"), (":/", "😕"), (":-/", "😕"), (">:(", "😠"),
    ]

    /// A text emoticon typed at the very end of `prefix` (after a space or at the start).
    static func emoticon(in prefix: String) -> (token: String, emoji: String)? {
        for (t, e) in emoticons.sorted(by: { $0.0.count > $1.0.count }) where prefix.hasSuffix(t) {
            let before = prefix.dropLast(t.count)
            if before.isEmpty || before.last == " " || before.last == "\n" { return (t, e) }
        }
        return nil
    }

    /// `skin` 0 = default, 1...5 = light...dark. `gender` 0 neutral, 1 man, 2 woman. Returns the variants to offer.
    static func variants(_ e: String, skin: Int, gender: Int, includeNeutral: Bool) -> [String] {
        let scalars = Array(e.unicodeScalars)
        guard let first = scalars.first else { return [e] }
        var out: [String] = []
        func build(skin s: Int, gender g: Int) -> String {
            var u = String.UnicodeScalarView()
            u.append(first)
            if s > 0, first.properties.isEmojiModifierBase, let m = Unicode.Scalar(0x1F3FA + UInt32(s)) { u.append(m) }
            else { for x in scalars.dropFirst() { u.append(x) } }
            if g > 0, personEmoji.contains(first.value) {
                u.append(Unicode.Scalar(0x200D)!)
                u.append(Unicode.Scalar(g == 1 ? 0x2642 : 0x2640)!)
                u.append(Unicode.Scalar(0xFE0F)!)
            }
            return String(u)
        }
        out.append(build(skin: skin, gender: gender))
        if includeNeutral, skin > 0 || gender > 0 { out.append(build(skin: 0, gender: 0)) }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    /// People emoji that exist as separate man/woman variants (firefighter, shrug, facepalm…).
    static let personEmoji: Set<UInt32> = [0x1F937, 0x1F926, 0x1F645, 0x1F646, 0x1F481, 0x1F64B, 0x1F647, 0x1F64D, 0x1F64E, 0x1F471,
                                           0x1F486, 0x1F487, 0x1F6B6, 0x1F3C3, 0x1F9D8]
}

// MARK: - Power

enum Power {
    static var onBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return false }
        return type == "Battery Power"
    }

    /// Length and model after battery rules.
    static func length(base: Length, onBattery: Bool, shorter: Bool) -> Length { onBattery && shorter ? base.shorter : base }
}

// MARK: - Per-app preferences

enum Tri: String, CaseIterable { case dflt = "default", on, off
    var title: String { switch self { case .dflt: return "Default"; case .on: return "On"; case .off: return "Off" } }
}

enum AppPrefs {
    static let key = "appPrefs"
    /// Apps where completions are off until the user turns them on (own autocomplete, secrets, file lists).
    static let builtinOff: [String: String] = [
        "com.apple.Passwords": "Passwords", "com.apple.keychainaccess": "Keychain Access", "com.apple.finder": "Finder",
        "com.apple.dt.Xcode": "Xcode", "com.apple.iCal": "Calendar", "com.apple.Preview": "Preview",
        "com.1password.1password": "1Password", "com.agilebits.onepassword7": "1Password 7",
        "com.bitwarden.desktop": "Bitwarden",
    ]
    static let builtinNoRecord: Set<String> = [
        "com.apple.Passwords", "com.apple.keychainaccess", "com.apple.systempreferences",
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
    ]

    static var all: [String: [String: String]] {
        get { defaults.dictionary(forKey: key) as? [String: [String: String]] ?? [:] }
        set { defaults.set(newValue, forKey: key) }
    }

    static func get(_ id: String, _ field: String) -> Tri {
        Tri(rawValue: all[id]?[field] ?? "default") ?? .dflt
    }

    static func set(_ id: String, _ field: String, _ v: Tri) {
        var a = all
        var m = a[id] ?? [:]
        if v == .dflt { m[field] = nil } else { m[field] = v.rawValue }
        a[id] = m.isEmpty ? nil : m
        all = a
    }

    static func hasCustom(_ id: String) -> Bool { !(all[id]?.isEmpty ?? true) }

    /// Resolves a per-app switch: site first, then app, then the global default.
    static func resolve(app: String, domain: String?, field: String, global: Bool, builtin: Bool? = nil) -> Bool {
        if let d = domain {
            let t = get("domain:" + d, field)
            if t != .dflt { return t == .on }
        }
        let t = get(app, field)
        if t != .dflt { return t == .on }
        return builtin ?? global
    }

    static func completionsEnabled(app: String, domain: String?, enabledByDefault: Bool, legacyDisabled: Bool) -> Bool {
        if legacyDisabled && get(app, "enabled") == .dflt { return false }
        let builtin: Bool? = builtinOff[app] != nil ? false : nil
        return resolve(app: app, domain: domain, field: "enabled", global: enabledByDefault, builtin: builtin)
    }

    static func recording(app: String, domain: String?, global: Bool) -> Bool {
        resolve(app: app, domain: domain, field: "record", global: global, builtin: builtinNoRecord.contains(app) ? false : nil)
    }

    static func subtitle(_ id: String, enabledByDefault: Bool, legacyDisabled: Bool) -> String {
        let on = completionsEnabled(app: id, domain: nil, enabledByDefault: enabledByDefault, legacyDisabled: legacyDisabled)
        var parts: [String] = []
        if !on { parts.append("Completions off") }
        if get(id, "record") == .off || (builtinNoRecord.contains(id) && get(id, "record") == .dflt) { parts.append("Writing not recorded") }
        if !parts.isEmpty { return parts.joined(separator: " · ") }
        return hasCustom(id) ? "Custom settings" : (builtinOff[id] != nil ? "Built-in settings" : "Default settings")
    }
}

// MARK: - Statistics series

enum StatsGroup: String, CaseIterable { case day = "Day", week = "Week", month = "Month" }
enum StatsMetric: String, CaseIterable { case words = "Words", completions = "Completions", minutes = "Minutes saved" }

extension Stats {
    /// Typing speed used for "time saved" (words per minute).
    static let typingWPM = 40.0

    static func buckets(days: [String: Int], range: Int?, group: StatsGroup, now: Date = Date()) -> [(label: String, value: Int)] {
        let cal = Calendar.current
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        let start: Date? = range.flatMap { cal.date(byAdding: .day, value: -($0 - 1), to: cal.startOfDay(for: now)) }
        let first = start ?? days.keys.compactMap { f.date(from: $0) }.min() ?? now
        var out: [(String, Int)] = []
        var cursor = cal.startOfDay(for: first)
        let end = cal.startOfDay(for: now)
        let lf = DateFormatter()
        func bucketStart(_ d: Date) -> Date {
            switch group {
            case .day: return d
            case .week: return cal.dateInterval(of: .weekOfYear, for: d)?.start ?? d
            case .month: return cal.dateInterval(of: .month, for: d)?.start ?? d
            }
        }
        lf.dateFormat = group == .month ? "MMM" : "MMM d"
        var order: [Date] = []
        var sums: [Date: Int] = [:]
        while cursor <= end {
            let b = bucketStart(cursor)
            if sums[b] == nil { sums[b] = 0; order.append(b) }
            sums[b]! += days[f.string(from: cursor)] ?? 0
            cursor = cal.date(byAdding: .day, value: 1, to: cursor)!
        }
        for b in order { out.append((lf.string(from: b), sums[b]!)) }
        return out
    }
}

// MARK: - App names

enum AppNames {
    static var map: [String: String] {
        get { defaults.dictionary(forKey: "appNames") as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: "appNames") }
    }
    static func set(_ id: String, _ name: String) { var m = map; if m[id] != name { m[id] = name; map = m } }
    static func name(_ id: String) -> String {
        if id.hasPrefix("domain:") { return String(id.dropFirst(7)) }
        return map[id] ?? AppPrefs.builtinOff[id] ?? id
    }
    /// One-time move of the old "disabled apps" list into per-app preferences.
    static func migrateLegacy() {
        guard let legacy = defaults.dictionary(forKey: "disabledApps") as? [String: String], !legacy.isEmpty else { return }
        for (id, name) in legacy { AppPrefs.set(id, "enabled", .off); set(id, name) }
        defaults.removeObject(forKey: "disabledApps")
    }
}

// MARK: - Goal ideas (proactive help while drafting a message to an AI)

enum Goal {
    static let chatApps: Set<String> = ["com.anthropic.claudefordesktop", "com.openai.chat", "com.perplexity.mac", "com.google.GeminiMacOS"]
    static let chatDomains = ["claude.ai", "chatgpt.com", "chat.openai.com", "gemini.google.com", "perplexity.ai", "grok.com",
                              "copilot.microsoft.com", "chat.mistral.ai", "poe.com", "chat.deepseek.com"]
    static let terminals: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty"]
    static let agentWords = ["claude", "codex", "gemini", "aider", "opencode", "copilot"]

    /// True for AI chat apps, AI chat sites, and terminals whose title shows a coding agent.
    static func isChat(app: String, domain: String?, windowTitle: String) -> Bool {
        if chatApps.contains(app) { return true }
        if let d = domain?.lowercased(), chatDomains.contains(where: { d == $0 || d.hasSuffix("." + $0) }) { return true }
        if terminals.contains(app) { let t = windowTitle.lowercased(); return agentWords.contains { t.contains($0) } }
        return false
    }

    /// Master switch, then a per-app/site override, then the built-in chat detection.
    static func enabled(app: String, domain: String?, windowTitle: String) -> Bool {
        guard flag("goalAssist", true) else { return false }
        return AppPrefs.resolve(app: app, domain: domain, field: "goalAssist", global: isChat(app: app, domain: domain, windowTitle: windowTitle))
    }

    static func prompt(_ c: PromptContext, model: String) -> (prompt: String, stops: [String]) {
        var system = "You are a thinking partner built into the user's keyboard. The user is drafting a message to an AI assistant. "
            + "Work out what they are trying to achieve, then help them think of what else to tell the assistant. "
            + "Reply in exactly this format and nothing else:\nGOAL: <their goal in one short line>\n1. <sentence starter>\n2. <sentence starter>\n3. <sentence starter>\n"
            + "Each item is a short first-person SENTENCE STARTER (4 to 9 words) that stops right where the user would fill in a detail they haven't given yet, "
            + "such as their situation, a constraint, the format they want, an example, or how they will judge success. "
            + "The user will finish the sentence themselves, so never write the detail. Do not write instructions to the assistant. "
            + "Example. Draft: \"I need help planning a trip to Japan.\" Items: \"I'm travelling for\" / \"My total budget is about\" / \"The thing I care most about is\". "
            + "Write ONLY the new words that come after the draft: never restate any part of the draft. Never ask the user questions."
        if !c.language.isEmpty { system += " " + c.language }
        let ins = c.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ins.isEmpty { system += "\nThe user's preferences: " + ins }
        var parts: [String] = []
        if !c.screenText.isEmpty { parts.append("The conversation and page text visible on screen:\n" + c.screenText) }
        if !c.otherWindows.isEmpty { parts.append("Text in the user's other open windows (use only if clearly related to the draft, otherwise ignore):\n" + String(c.otherWindows.prefix(500))) }
        if !c.vocabulary.isEmpty { parts.append("Names and terms the user uses: " + c.vocabulary.joined(separator: ", ")) }
        if !c.voiceExamples.isEmpty { parts.append("How the user writes:\n" + c.voiceExamples.map { "- " + $0 }.joined(separator: "\n")) }
        parts.append("The user's draft so far:\n" + String(c.prefix.suffix(900)))
        let w = ChatTemplate.wrap(model: model, system: system, user: parts.joined(separator: "\n\n"), prefill: "GOAL:")
        return (w.prompt, w.stops)
    }

    /// Parses "GOAL: …" plus up to three numbered ideas; tolerant of bullets and stray text.
    static func parse(_ raw: String, draft: String) -> (goal: String, ideas: [String]) {
        var goal = ""
        var ideas: [String] = []
        let draftLow = draft.lowercased()
        for lineSub in raw.split(whereSeparator: { $0 == "\n" }) {
            var line = lineSub.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.lowercased().hasPrefix("goal:") { line = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces); if goal.isEmpty { goal = line }; continue }
            var body = line
            if let m = line.range(of: #"^(\d|[-•*])[.)]?\s+"#, options: .regularExpression) { body = String(line[m.upperBound...]) }
            else if goal.isEmpty { goal = line; continue } else { continue }
            body = body.trimmingCharacters(in: CharacterSet(charactersIn: "\"“” ").union(.whitespaces))
            if body.lowercased().hasPrefix("add:") { body = String(body.dropFirst(4)).trimmingCharacters(in: .whitespaces) }
            body = stripRestatement(body, of: draft)
            while let l = body.last, "…. ,;:-".contains(l), body.count > 8 { body.removeLast() }
            guard body.count >= 6, body.count <= 120, !draftLow.contains(body.lowercased()),
                  !ideas.contains(where: { $0.lowercased() == body.lowercased() }) else { continue }
            ideas.append(body)
            if ideas.count == 3 { break }
        }
        return (goal.trimmingCharacters(in: CharacterSet(charactersIn: "\"“” ")), ideas)
    }

    /// Small models like to start an idea by repeating the end of the draft; keep only what comes after it.
    static func stripRestatement(_ idea: String, of draft: String) -> String {
        let words = draft.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
        guard words.count >= 2 else { return idea }
        let low = idea.lowercased()
        for k in stride(from: min(12, words.count), through: 2, by: -1) {
            let tail = words.suffix(k).joined(separator: " ").lowercased()
            if low.hasPrefix(tail) {
                let rest = String(idea.dropFirst(tail.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-—"))
                return rest.isEmpty ? idea : rest
            }
        }
        return idea
    }

    private static let connectors: Set<String> = ["a","an","the","that","which","who","whose","where","when","while","and","or","but","so","because","if","of","to","for","with","in","on","at","by","from","as","than","then","is","are","was","were","be","about","into","my","your","our","their","its","this","these","those","not","also"]

    /// True when the text looks like a complete sentence missing its end mark (long enough, no trailing connective).
    static func endsUnpunctuatedSentence(_ trimmed: String) -> Bool {
        guard let last = trimmed.last, !".!?:;,-—…\n(\"“".contains(last) else { return false }
        let line = trimmed.split(separator: "\n", omittingEmptySubsequences: true).last.map(String.init) ?? trimmed
        let words = line.split(separator: " ").map(String.init)
        guard words.count >= 5, let w = words.last?.lowercased().trimmingCharacters(in: .punctuationCharacters) else { return false }
        return !connectors.contains(w)
    }

    /// What gets typed for an idea: a separating space when the draft doesn't already end in whitespace.
    static func insertion(_ idea: String, after prefix: String) -> String {
        var text = idea
        let trimmed = prefix.trimmingCharacters(in: .whitespaces)
        // A finished thought with no end mark ("…reads a large CSV file"): close it so the idea starts a new sentence.
        if prefix == trimmed, endsUnpunctuatedSentence(trimmed), let f = text.first, f.isUppercase { return ". " + text }
        // Mid-sentence: continue in lower case (keeping "I", acronyms and names like "iPhone").
        if let last = trimmed.last, !".!?\n".contains(last), let f = text.first, f.isUppercase {
            let second = text.dropFirst().first
            let keeps = text.hasPrefix("I ") || text.hasPrefix("I'") || text.hasPrefix("I’") || (second?.isUppercase ?? false)
            if !keeps { text = f.lowercased() + text.dropFirst() }
        }
        return (prefix.isEmpty || prefix.last!.isWhitespace) ? text : " " + text
    }
}

// MARK: - Context relevance

/// Keeps background context (other windows, clipboard) only where it shares real vocabulary with what is being written,
/// so unrelated text on screen can't steer a suggestion off topic.
enum Relevance {
    static let stop: Set<String> = ["that","this","with","have","from","they","will","would","could","should","about","there","their","what","when","where",
                                    "which","your","been","were","into","than","then","them","these","those","just","like","some","very","also","more","much",
                                    "only","over","such","here","does","dont","cant","its","for","and","the","you","are","was","can","not","but","has","had"]

    static func tokens(_ s: String) -> Set<String> {
        var out = Set<String>()
        for w in s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where w.count >= 4 && !stop.contains(String(w)) { out.insert(String(w)) }
        return out
    }

    /// Lines of `context` that overlap the tail of `draft`; window headers ("[App — Title]") are kept only for windows with a kept line.
    static func filter(_ context: String, draft: String, maxChars: Int = 400) -> String {
        let want = tokens(String(draft.suffix(400)))
        guard !want.isEmpty, !context.isEmpty else { return "" }
        var out: [String] = []
        var header: String?
        var headerUsed = false
        var used = 0
        for line in context.split(separator: "\n", omittingEmptySubsequences: true).map(String.init) {
            if line.hasPrefix("[") && line.hasSuffix("]") { header = line; headerUsed = false; continue }
            guard !tokens(line).isDisjoint(with: want) else { continue }
            if let h = header, !headerUsed { out.append(h); headerUsed = true; used += h.count }
            out.append(line)
            used += line.count
            if used >= maxChars { break }
        }
        return out.joined(separator: "\n")
    }
}
