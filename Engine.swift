import Foundation
import AppKit
import CryptoKit

// Ghost Writer engine: everything that doesn't need a window or the Accessibility API,
// so it can be unit-tested from the command line (see Tests.swift).

// MARK: - Preferences

let defaults = UserDefaults.standard

func setting(_ key: String, _ fallback: String) -> String {
    ProcessInfo.processInfo.environment[key] ?? defaults.string(forKey: key) ?? fallback
}
func dbl(_ key: String, _ fallback: Double) -> Double { defaults.object(forKey: key) as? Double ?? fallback }
func flag(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }

enum Paths {
    static let dir: URL = {
        let fm = FileManager.default
        let base: URL
        if let h = ProcessInfo.processInfo.environment["GHOSTY_HOME"] {
            base = URL(fileURLWithPath: h)
        } else {
            base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Ghosty")
        }
        try? fm.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return base
    }()
}

// MARK: - Prompt building

struct PromptContext {
    var prefix = ""
    var suffix = ""            // text after the caret on the same line (mid-line completion)
    var appName = ""
    var windowTitle = ""
    var screenText = ""        // text visible elsewhere in the window
    var otherWindows = ""      // text from other visible windows and apps
    var clipboard = ""
    var instructions = ""      // global writing instructions
    var appInstructions = ""   // per-app / per-site instructions
    var voiceExamples: [String] = []
    var vocabulary: [String] = []
    var recent: [String] = []  // the user's latest sentences, oldest first
    var style = WritingStyle.mine
    var leaveOut: [String] = []  // example sentences the model copied last time
    var language = ""

    /// The sentences the model gets as the user's earlier messages.
    var examples: [String] { (style.samples + voiceExamples + recent).filter { !leaveOut.contains($0) } }
}

enum Language {
    static func note(_ locale: Locale = .current) -> String {
        let id = locale.identifier
        var s = "Write in the same language as the user's text."
        if id.hasPrefix("en_GB") || id.hasPrefix("en_AU") || id.hasPrefix("en_NZ") || id.hasPrefix("en_IE") {
            s += " Use British English spelling."
        } else if id.hasPrefix("en") {
            s += " Use American English spelling."
        }
        return s
    }
}

enum ChatTemplate {
    /// Wraps a system + user message in the model family's chat format and leaves the assistant turn
    /// open, pre-filled with the user's text, so the model simply continues it.
    static func wrap(model: String, system: String, user: String, prefill: String) -> (prompt: String, stops: [String]) {
        let m = model.lowercased()
        if m.contains("qwen") {
            var p = "<|im_start|>system\n\(system)<|im_end|>\n<|im_start|>user\n\(user)<|im_end|>\n<|im_start|>assistant\n"
            if m.contains("qwen3") { p += "<think>\n\n</think>\n\n" }
            return (p + prefill, ["<|im_end|>"])
        }
        if m.contains("gemma") {
            return ("<start_of_turn>user\n\(system)\n\n\(user)<end_of_turn>\n<start_of_turn>model\n\(prefill)", ["<end_of_turn>"])
        }
        if m.contains("llama") {
            return ("<|begin_of_text|><|start_header_id|>system<|end_header_id|>\n\n\(system)<|eot_id|><|start_header_id|>user<|end_header_id|>\n\n\(user)<|eot_id|><|start_header_id|>assistant<|end_header_id|>\n\n\(prefill)", ["<|eot_id|>"])
        }
        if m.contains("mistral") {
            return ("<s>[INST] \(system)\n\n\(user) [/INST]\(prefill)", ["</s>"])
        }
        return (prefill, [])  // unknown family: plain continuation, no extra context
    }

    /// Lays `turns` out as messages the user has sent, with their draft as the next one, still open. Left to answer, these
    /// models write like an assistant; asked to go on with the user's own message, they write like the user.
    /// nil for families whose format isn't known here.
    static func userTurn(model: String, system: String, turns: [String], context: String, draft: String) -> (prompt: String, stops: [String])? {
        let m = model.lowercased()
        let open: (String) -> String, close: String, system_: String
        if m.contains("qwen") {
            open = { "<|im_start|>\($0)\n" }; close = "<|im_end|>"; system_ = "system"
        } else if m.contains("gemma") {
            open = { "<start_of_turn>\($0)\n" }; close = "<end_of_turn>"; system_ = "user"   // Gemma has no system role
        } else { return nil }
        var p = open(system_) + system + close + "\n"
        for t in turns { p += open("user") + t + close + "\n" }
        // After the past messages, so those stay the same from one key to the next and Ollama can reuse them.
        if !context.isEmpty { p += open(system_) + context + close + "\n" }
        return (p + open("user") + draft, [close])
    }
}

enum Prompt {
    static func system(_ c: PromptContext) -> String {
        var s = "You are an inline autocomplete engine. The user is typing; continue their text exactly where it stops. "
            + "Output only the continuation: no quotes, no explanation, and never repeat text that is already written. "
            + "Keep it to one short line. Match the user's tone and wording."
        if !c.language.isEmpty { s += " " + c.language }
        let ins = c.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ins.isEmpty { s += "\nIMPORTANT RULE from the user: " + ins }
        let app = c.appInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !app.isEmpty { s += "\nIMPORTANT RULE for this app or site: " + app }
        return s
    }

    /// Where the user is writing and what else is on their screen.
    private static func background(_ c: PromptContext) -> [String] {
        var parts: [String] = []
        var where_ = ""
        if !c.appName.isEmpty { where_ = "The user is writing in \(c.appName)" }
        if !c.windowTitle.isEmpty { where_ += (where_.isEmpty ? "Window: " : ", window “") + c.windowTitle + (where_.isEmpty ? "" : "”") }
        if !where_.isEmpty { parts.append(where_ + ".") }
        if !c.screenText.isEmpty { parts.append("Other text visible on screen (context only):\n" + c.screenText) }
        if !c.otherWindows.isEmpty { parts.append("Text in the user's other open windows (background context only; use it to understand what they are working on, never copy it):\n" + c.otherWindows) }
        if !c.clipboard.isEmpty { parts.append("Clipboard contents (may be relevant):\n" + c.clipboard) }
        return parts
    }

    static func user(_ c: PromptContext) -> String {
        var parts = background(c)
        if !c.vocabulary.isEmpty { parts.append("Names and terms the user uses: " + c.vocabulary.joined(separator: ", ")) }
        if !c.voiceExamples.isEmpty {
            parts.append("Examples of how the user writes:\n" + c.voiceExamples.map { "- " + $0 }.joined(separator: "\n"))
        }
        if !c.suffix.isEmpty {
            parts.append("The line continues after the cursor with: “\(c.suffix)”. Your continuation must lead naturally into it and must not repeat it.")
        }
        let ins = c.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let app = c.appInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let reqs = [ins, app].filter { !$0.isEmpty }.joined(separator: " ")
        // Small models obey instructions placed in the final user line far more reliably than ones buried in the system prompt.
        parts.append(reqs.isEmpty ? "Continue the text the user is writing now."
                                  : "Continue the text the user is writing now. Requirements for the continuation: \(reqs)")
        return parts.joined(separator: "\n\n")
    }

    /// The draft as the next message from the person whose earlier messages are shown.
    private static func ownMessage(_ c: PromptContext, model: String, draft: String) -> (prompt: String, stops: [String])? {
        var rules = "These are messages typed by one person. They write the way they talk: match their words, tone and spelling. "
            + "Each message carries straight on from its first words to a natural end."
        if !c.style.note.isEmpty { rules += " " + c.style.note }
        if !c.language.isEmpty { rules += " " + c.language }
        let ins = [c.instructions, c.appInstructions].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var now = background(c)
        if !ins.isEmpty { now.append("Requirements for the next message: " + ins.joined(separator: " ")) }
        return ChatTemplate.userTurn(model: model, system: rules, turns: c.examples,
                                     context: now.joined(separator: "\n\n"), draft: draft)
    }

    static func build(_ c: PromptContext, model: String) -> (prompt: String, stops: [String]) {
        // A trailing space in the prefill makes small models stop immediately; Clean re-adds the spacing.
        var prefill = c.prefix
        while prefill.hasSuffix(" ") { prefill.removeLast() }
        // Filling a gap needs the instructions about what follows, so only text at the end of a line goes in the user's own turn.
        if c.suffix.isEmpty, let own = ownMessage(c, model: model, draft: prefill) { return (own.prompt, own.stops + ["\n"]) }
        let w = ChatTemplate.wrap(model: model, system: system(c), user: user(c), prefill: prefill)
        return (w.prompt, w.stops + ["\n"])
    }
}

enum Clean {
    /// Turns raw model output into the text to show, or nil when there is nothing useful.
    static func completion(_ raw: String, prefix: String, suffix: String = "") -> String? {
        var s = String(raw.prefix(while: { $0 != "\n" }))
        if prefix.isEmpty || prefix.hasSuffix(" ") || prefix.hasSuffix("\n") {
            while s.hasPrefix(" ") { s.removeFirst() }
        }
        // Drop any tail that merely repeats the start of the text after the caret.
        let suf = String(suffix.prefix(while: { $0 != "\n" }))
        if !suf.isEmpty {
            var k = min(s.count, suf.count)
            while k >= 2 {
                if s.hasSuffix(String(suf.prefix(k))) { s.removeLast(k); break }
                k -= 1
            }
        }
        while s.hasSuffix(" ") && suf.isEmpty { s.removeLast() }
        return s.trimmingCharacters(in: .whitespaces).isEmpty ? nil : s
    }
}

// MARK: - Emoji

enum Emoji {
    static let table: [(name: String, emoji: String)] = {
        let raw = "smile 😄|grin 😁|laugh 😆|joy 😂|rofl 🤣|wink 😉|blush 😊|smiley 😃|slightly_smiling 🙂|upside_down 🙃|heart_eyes 😍|kiss 😘|sunglasses 😎|cool 😎|thinking 🤔|neutral 😐|unamused 😒|sweat_smile 😅|cry 😢|sob 😭|angry 😠|rage 😡|scream 😱|sleepy 😴|sick 🤒|mask 😷|nerd 🤓|party 🥳|pray 🙏|thumbsup 👍|thumbs_up 👍|thumbsdown 👎|clap 👏|wave 👋|ok_hand 👌|muscle 💪|point_up ☝️|raised_hands 🙌|handshake 🤝|eyes 👀|brain 🧠|heart ❤️|broken_heart 💔|fire 🔥|star ⭐|sparkles ✨|zap ⚡|boom 💥|100 💯|check ✅|x ❌|warning ⚠️|question ❓|exclamation ❗|tada 🎉|gift 🎁|cake 🎂|balloon 🎈|rocket 🚀|airplane ✈️|car 🚗|bike 🚲|house 🏠|office 🏢|sun ☀️|moon 🌙|cloud ☁️|rain 🌧️|snowflake ❄️|rainbow 🌈|umbrella ☂️|tree 🌳|flower 🌸|rose 🌹|dog 🐶|cat 🐱|mouse 🐭|rabbit 🐰|bear 🐻|panda 🐼|monkey 🐵|unicorn 🦄|bug 🐛|bee 🐝|butterfly 🦋|fish 🐟|whale 🐳|pizza 🍕|burger 🍔|fries 🍟|taco 🌮|coffee ☕|tea 🍵|beer 🍺|wine 🍷|cocktail 🍸|apple 🍎|banana 🍌|cherry 🍒|strawberry 🍓|avocado 🥑|cookie 🍪|icecream 🍦|popcorn 🍿|soccer ⚽|basketball 🏀|football 🏈|tennis 🎾|trophy 🏆|medal 🏅|game 🎮|music 🎵|guitar 🎸|microphone 🎤|headphones 🎧|camera 📷|phone 📱|computer 💻|keyboard ⌨️|bulb 💡|book 📖|books 📚|pencil ✏️|memo 📝|calendar 📅|clock ⏰|hourglass ⌛|email 📧|envelope ✉️|package 📦|lock 🔒|key 🔑|bell 🔔|mag 🔍|link 🔗|pin 📌|paperclip 📎|scissors ✂️|hammer 🔨|wrench 🔧|gear ⚙️|bomb 💣|money 💰|dollar 💵|chart 📈|bank 🏦|globe 🌍|flag 🏁|crown 👑|gem 💎|ghost 👻|skull 💀|alien 👽|robot 🤖|poop 💩|see_no_evil 🙈|shrug 🤷|facepalm 🤦|sweat 💦|zzz 💤|hug 🤗|relieved 😌|pleading 🥺|smirk 😏|grimace 😬|wow 😮|hushed 😯|confused 😕|worried 😟|innocent 😇|devil 😈|new 🆕|free 🆓|sos 🆘|up ⬆️|down ⬇️|left ⬅️|right ➡️|plus ➕|minus ➖|infinity ♾️|recycle ♻️|peace ☮️|spiral 🌀|dizzy 💫|sunrise 🌅|mountain ⛰️|beach 🏖️|tent ⛺|heart_hands 🫶|saluting 🫡|melting 🫠|green_heart 💚|blue_heart 💙|purple_heart 💜|yellow_heart 💛|orange_heart 🧡|black_heart 🖤|white_heart 🤍|sparkling_heart 💖"
        return raw.split(separator: "|").compactMap { item in
            let p = item.split(separator: " ", maxSplits: 1)
            return p.count == 2 ? (String(p[0]), String(p[1])) : nil
        }
    }()

    /// The shortcode being typed at the end of `prefix` (":smi" -> "smi"), or nil.
    static func token(in prefix: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9]):([a-z0-9_+\\-]{2,})$") else { return nil }
        let ns = prefix as NSString
        guard let m = re.firstMatch(in: prefix, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    static func matches(_ query: String, limit: Int = 5) -> [(name: String, emoji: String)] {
        let q = query.lowercased()
        let starts = table.filter { $0.name.hasPrefix(q) }
        let contains = table.filter { !$0.name.hasPrefix(q) && $0.name.contains(q) }
        return Array((starts + contains).prefix(limit))
    }
}

// MARK: - Autocorrect

struct TypoFix: Equatable {
    let word: String
    let replacement: String
    let trailingSpace: Bool
}

enum Typo {
    /// Typos the system spell checker tends to let through (it treats some as valid informal words).
    static let common: [String: String] = [
        "teh": "the", "adn": "and", "taht": "that", "waht": "what", "wich": "which", "thier": "their",
        "becuase": "because", "beacuse": "because", "definately": "definitely", "seperate": "separate",
        "occured": "occurred", "recieve": "receive", "untill": "until", "alot": "a lot", "wierd": "weird",
        "freind": "friend", "thnx": "thanks", "tommorow": "tomorrow", "tomorow": "tomorrow", "acheive": "achieve",
        "accomodate": "accommodate", "adress": "address", "begining": "beginning", "calender": "calendar",
        "enviroment": "environment", "goverment": "government", "immediatly": "immediately", "neccessary": "necessary",
        "occassion": "occasion", "potatos": "potatoes", "realy": "really", "sucess": "success", "thru": "through",
        "yuo": "you", "youre": "you're", "dont": "don't", "cant": "can't", "wont": "won't", "didnt": "didn't",
        "doesnt": "doesn't", "isnt": "isn't", "im": "I'm", "ive": "I've",
    ]

    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }

    /// Misspellings in finished words earlier in the text (the word being typed, or just finished, is left to `check`).
    static func scan(prefix: String, ignore: Set<String> = [], limit: Int = 8) -> [(range: NSRange, fix: TypoFix)] {
        let ns = prefix as NSString
        let startAt = max(0, ns.length - 400)
        guard ns.length > 4, let re = try? NSRegularExpression(pattern: "[A-Za-z][A-Za-z']{2,}") else { return [] }
        var out: [(NSRange, TypoFix)] = []
        re.enumerateMatches(in: prefix, range: NSRange(location: startAt, length: ns.length - startAt)) { m, _, stop in
            guard let m else { return }
            let end = m.range.location + m.range.length
            if end + 1 >= ns.length { return }                          // still being typed, or just finished
            if startAt > 0 && m.range.location == startAt { return }    // cut off by the window
            if let fix = check(prefix: ns.substring(to: end) + " ", ignore: ignore), fix.word == ns.substring(with: m.range) {
                out.append((m.range, fix))
                if out.count >= limit { stop.pointee = true }
            }
        }
        return out
    }

    /// A correction for the word being typed (or just finished with a space), or nil.
    static func check(prefix: String, ignore: Set<String> = []) -> TypoFix? {
        guard let re = try? NSRegularExpression(pattern: "([A-Za-z][A-Za-z']{2,})( ?)$") else { return nil }
        let ns = prefix as NSString
        guard let m = re.firstMatch(in: prefix, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let word = ns.substring(with: m.range(at: 1))
        let space = m.range(at: 2).length > 0
        let start = m.range(at: 1).location
        if start > 0, let sc = Unicode.Scalar(ns.character(at: start - 1)) {
            if CharacterSet.alphanumerics.contains(sc) || "@/._#-:\\".unicodeScalars.contains(sc) { return nil }
        }
        if word.first!.isUppercase || ignore.contains(word.lowercased()) { return nil }

        if let fix = common[word.lowercased()], word.count >= 3 { return TypoFix(word: word, replacement: fix, trailingSpace: space) }

        let checker = NSSpellChecker.shared
        let tag = NSSpellChecker.uniqueSpellDocumentTag()
        let full = NSRange(location: 0, length: (word as NSString).length)
        let r = checker.checkSpelling(of: word, startingAt: 0, language: nil, wrap: false, inSpellDocumentWithTag: tag, wordCount: nil)
        if r.location == NSNotFound { return nil }
        // Still typing a valid longer word? Don't call it a typo yet.
        if !space, let c = checker.completions(forPartialWordRange: full, in: word, language: nil, inSpellDocumentWithTag: tag), !c.isEmpty { return nil }
        guard let guesses = checker.guesses(forWordRange: full, in: word, language: nil, inSpellDocumentWithTag: tag) else { return nil }
        let low = word.lowercased()
        for g in guesses where !g.contains(" ") && g.lowercased() != low {
            if distance(low, g.lowercased()) <= 2 { return TypoFix(word: word, replacement: g, trailingSpace: space) }
        }
        return nil
    }
}

// MARK: - Busy Mac and health

/// Whether the Mac is too busy for the model. Load alone says little: the model runs on the graphics chip and can answer
/// in a tenth of a second at a load of 150. So the Mac only counts as busy when it is loaded and the model's last two
/// answers were slow. That is forgotten after a while, so the model gets another try.
struct LoadGate {
    static let slow = 2.5              // seconds until the first words
    static let retryAfter = 30.0
    private var delays: [Double] = []
    private var lastSlow = Date.distantPast

    mutating func answered(after seconds: Double, at now: Date = Date()) {
        delays = Array((delays + [seconds]).suffix(2))
        if seconds > Self.slow { lastSlow = now }
    }
    mutating func update(load: Double, cores: Int, at now: Date = Date()) -> Bool {
        load > Double(max(1, cores)) * 2 && delays.count == 2 && delays.allSatisfy { $0 > Self.slow }
            && now.timeIntervalSince(lastSlow) < Self.retryAfter
    }
    static var currentLoad: Double {
        var l = [0.0]
        return getloadavg(&l, 1) == 1 ? l[0] : 0
    }
}

/// Why suggestions may not be appearing, most serious first.
enum Health: Equatable {
    case off
    case noPermission
    case busy
    case modelDown
    case modelMissing(String)
    case unreadable(String)
    case ready

    static func of(enabled: Bool, permitted: Bool, busy: Bool, modelReachable: Bool, missingModel: String?, unreadableApp: String?) -> Health {
        if !enabled { return .off }
        if !permitted { return .noPermission }
        if busy { return .busy }
        if !modelReachable { return .modelDown }
        if let m = missingModel { return .modelMissing(m) }
        if let a = unreadableApp { return .unreadable(a) }
        return .ready
    }

    var message: String {
        switch self {
        case .off: return "Off"
        case .noPermission: return "Needs Accessibility and Input Monitoring permission"
        case .busy: return "Mac is busy: only finishing words for now"
        case .modelDown: return "Ollama isn't answering"
        case .modelMissing(let m): return "Model \(m) isn't installed"
        case .unreadable(let a): return "Couldn't read the text box in \(a)"
        case .ready: return "Ready"
        }
    }

    /// Whether the menu bar keeps the speech bubble. Being busy is normal enough that the menu's text is notice enough.
    var showsMascot: Bool {
        switch self {
        case .ready, .unreadable, .busy: return true
        case .off, .noPermission, .modelDown, .modelMissing: return false
        }
    }

    /// Menu bar symbol. An unreadable box is normal in many places, so it only changes the menu's text.
    var symbol: String {
        switch self {
        case .off: return "moon.zzz"
        case .noPermission, .modelDown, .modelMissing: return "exclamationmark.triangle"
        case .busy, .unreadable, .ready: return "text.cursor"
        }
    }
}

// MARK: - Where the suggestion goes

enum Placement {
    /// Whether text of `width` can be drawn right after the caret without covering anything. All in screen coordinates
    /// with a top-left origin. Apps sometimes report a whole line or nothing at all as the caret, and then it can't.
    static func fitsInline(caret: CGRect, field: CGRect?, width: CGFloat, estimated: Bool) -> Bool {
        if estimated || caret.height < 8 || caret.height > 60 || caret.width > caret.height * 2.5 { return false }
        guard let f = field else { return true }
        return f.insetBy(dx: -4, dy: -4).contains(CGPoint(x: caret.maxX, y: caret.midY)) && caret.maxX + width <= f.maxX + 4
    }
}

// MARK: - Text read from the screen

enum ScreenLines {
    private static func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// Keeps sentence-like lines that are not the draft itself; when there is too much, the ones nearest the caret win.
    static func clean(_ lines: [String], draft: String, maxChars: Int = 600) -> String {
        let mine = plain(draft)
        var seen = Set<String>()
        var kept: [String] = []
        var used = 0
        for line in lines.reversed() {
            let t = line.trimmingCharacters(in: .whitespaces)
            let p = plain(t)
            if t.split(separator: " ").count < 3 || mine.contains(p) || !seen.insert(p).inserted { continue }
            if used + t.count > maxChars { break }
            used += t.count
            kept.append(t)
        }
        return kept.reversed().joined(separator: "\n")
    }
}

// MARK: - Deciding which keys to hold back

/// The key tap runs on its own thread and must never wait for the rest of the app: anything slow there delays the
/// user's typing. It decides from this small snapshot alone whether to hold a key back; everything else happens later.
final class KeyGate {
    struct Key {
        var global = false, next = false, full = false, escape = false
        var digit: Int? = nil
        var modified = false       // command, control or option is down
        var chars: String? = nil
    }
    private let lock = NSLock()
    private var suggestion = false, marks = false, tabBlocked = false
    private var expected = ""
    private var choices = 0
    private var typed = 0          // keys seen by the tap

    var sequence: Int { lock.lock(); defer { lock.unlock() }; return typed }

    /// Called with what is on screen. Ignored when keys have arrived that the app has not looked at yet (`seen`).
    func arm(suggestion: Bool, expected: String, choices: Int, marks: Bool, tabBlocked: Bool, seen: Int) {
        lock.lock(); defer { lock.unlock() }
        guard seen == typed else { return }
        self.suggestion = suggestion; self.expected = expected; self.choices = choices
        self.marks = marks; self.tabBlocked = tabBlocked
    }

    /// Returns whether anything was on screen.
    @discardableResult
    func disarm() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let had = suggestion || marks || choices > 0
        clear()
        return had
    }
    private func clear() { suggestion = false; marks = false; choices = 0; expected = "" }

    /// True to hold the key back from the app.
    func take(_ k: Key, isTab: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        typed += 1
        if k.global { return true }
        if choices > 0 {
            if !k.modified, let d = k.digit, d < choices { return true }
            if k.escape { return true }
            clear()
            return false
        }
        let allowed = !(isTab && tabBlocked)
        if k.next, allowed, suggestion || marks { return true }
        if suggestion, k.escape || (k.full && allowed) { return true }
        // Typing what is suggested keeps the rest of the suggestion on screen.
        if suggestion, !k.modified, let c = k.chars, !c.isEmpty, expected.hasPrefix(c) { expected.removeFirst(c.count); return false }
        clear()
        return false
    }
}

// MARK: - Finishing the word being typed

/// The dictionary half of completion: instant, and the check on the model, which often garbles a half-typed word.
struct WordCompletion {
    let fragment: String
    let candidates: [String]   // best first, lowercased
    let isComplete: Bool       // the fragment is already a word (the spell checker alone accepts stubs like "opport")

    /// What to type to finish the word with the best candidate, or nil.
    var remainder: String? {
        guard let best = candidates.first else { return nil }
        return cased(String(best.dropFirst(fragment.count)))
    }

    private func cased(_ s: String) -> String { fragment == fragment.uppercased() ? s.uppercased() : s }

    static func isWord(_ w: String) -> Bool {
        NSSpellChecker.shared.checkSpelling(of: w.lowercased(), startingAt: 0, language: nil, wrap: false,
                                            inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
    }

    /// The unfinished word at the caret (3 letters or more), or nil.
    static func fragment(prefix: String, suffix: String = "") -> String? {
        if let c = suffix.first, c.isLetter { return nil }   // caret is inside a word
        let tail = String(prefix.reversed().prefix(while: { $0.isLetter }).reversed())
        guard tail.count >= 3, tail.count <= 30 else { return nil }
        if let before = prefix.dropLast(tail.count).last, before.isNumber || "@/._#:\\'’".contains(before) { return nil }
        return tail
    }

    /// `counts` is how often the user has written each word (lowercased).
    static func find(prefix: String, suffix: String = "", counts: [String: Int]) -> WordCompletion? {
        guard let frag = fragment(prefix: prefix, suffix: suffix) else { return nil }
        let low = frag.lowercased()
        let dictionary = (NSSpellChecker.shared.completions(forPartialWordRange: NSRange(location: 0, length: low.utf16.count),
                                                            in: low, language: nil, inSpellDocumentWithTag: 0) ?? [])
            .map { $0.lowercased() }
        let mine = counts.filter { $0.value >= 3 && $0.key.hasPrefix(low) && Typo.common[$0.key] == nil }.keys.sorted()
        var seen = Set<String>()
        var list = (mine + dictionary).filter {
            $0.hasPrefix(low) && $0.count >= low.count + 2 && $0.allSatisfy { $0.isLetter } && seen.insert($0).inserted
        }
        // Stable order: words you use most come first, the dictionary's order breaks ties.
        list = list.enumerated().sorted { a, b in
            let x = counts[a.element] ?? 0, y = counts[b.element] ?? 0
            return x == y ? a.offset < b.offset : x > y
        }.map { $0.element }
        // A fragment that is already a real word ("the", "work") is only extended toward a word you actually use.
        let complete = dictionary.contains(low)
        if complete { list = list.filter { (counts[$0] ?? 0) >= 3 && (counts[$0] ?? 0) > (counts[low] ?? 0) } }
        return WordCompletion(fragment: frag, candidates: Array(list.prefix(20)), isComplete: complete)
    }

    /// The model's continuation if its way of finishing the word is believable, otherwise nil.
    func accept(model text: String) -> String? {
        let head = String(text.prefix(while: { $0.isLetter }))
        // No known ending means a name or another language's word, so the model may treat it as finished.
        if head.isEmpty { return (isComplete || candidates.isEmpty) && !text.isEmpty ? text : nil }
        let word = (fragment + head).lowercased()
        guard candidates.contains(word) || (candidates.isEmpty && Self.isWord(word)) else { return nil }
        return cased(head) + String(text.dropFirst(head.count))
    }
}

// MARK: - Learning from your voice

struct VoiceEntry: Codable, Equatable {
    let id: UUID
    let date: Date
    let app: String
    let text: String
}

final class VoiceStore {
    private(set) var entries: [VoiceEntry] = []
    let url: URL
    static let maxEntries = 3000

    init(dir: URL) {
        url = dir.appendingPathComponent("voice.json")
        if let d = try? Data(contentsOf: url) {
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            entries = (try? dec.decode([VoiceEntry].self, from: d)) ?? []
        }
    }

    /// Text that looks like a secret (long unbroken tokens) or is too short to teach anything is ignored.
    static func isRecordable(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count < 20 { return false }
        for w in t.split(separator: " ") where w.count >= 24 && !w.contains("/") && !w.contains(".") {
            if w.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) { return false }
        }
        return true
    }

    @discardableResult
    func record(_ text: String, app: String) -> Bool {
        guard Self.isRecordable(text) else { return false }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if entries.suffix(200).contains(where: { $0.text == clean }) { return false }
        entries.append(VoiceEntry(id: UUID(), date: Date(), app: app, text: text.trimmingCharacters(in: .whitespacesAndNewlines)))
        trim()
        save()
        return true
    }

    func merge(_ other: [VoiceEntry]) -> Int {
        let known = Set(entries.map { $0.id })
        let fresh = other.filter { !known.contains($0.id) }
        entries.append(contentsOf: fresh)
        entries.sort { $0.date < $1.date }
        trim()
        save()
        return fresh.count
    }

    func deleteAll() { entries = []; save() }
    func delete(ids: Set<UUID>) { entries.removeAll { ids.contains($0.id) }; save() }
    func delete(app: String) { entries.removeAll { $0.app == app }; save() }

    private func trim() { if entries.count > Self.maxEntries { entries.removeFirst(entries.count - Self.maxEntries) } }

    func save() {
        countsCache = nil
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        guard let d = try? enc.encode(entries) else { return }
        try? d.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func words(_ s: String) -> [String] {
        s.lowercased().split(whereSeparator: { !($0.isLetter || $0 == "'") }).map(String.init).filter { $0.count > 2 }
    }

    /// Saved sentences from the last `maxAgeDays` days that share real words with what is being written, newest winning
    /// ties. Nothing unrelated is added to fill the space: a small model copies whatever it is shown.
    func examples(for context: String, count: Int, maxAgeDays: Double = 7, now: Date = Date()) -> [String] {
        guard count > 0, !entries.isEmpty else { return [] }
        let want = Relevance.tokens(String(context.suffix(240)))
        let scored = recent(maxAgeDays, now).compactMap { e -> (Double, Date, String)? in
            let overlap = Relevance.tokens(e.text).intersection(want).count
            if overlap == 0 { return nil }
            let age = max(0, now.timeIntervalSince(e.date) / 86400)
            return (Double(overlap) / (1 + age / 2), e.date, e.text)
        }
        return scored.sorted { ($0.0, $0.1) > ($1.0, $1.1) }.prefix(count).map { String($0.2.prefix(160)) }
    }

    /// The latest sentences, oldest first, whatever they are about: they carry the user's way of writing.
    func latest(_ count: Int, before draft: String, maxAgeDays: Double = 7, now: Date = Date()) -> [String] {
        guard count > 0 else { return [] }
        // A sentence already in the draft would only be repeated.
        return recent(maxAgeDays, now).filter { !draft.contains($0.text.dropLast()) }.suffix(count)
            .map { String($0.text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(240)) }
    }

    private func recent(_ maxAgeDays: Double, _ now: Date) -> [VoiceEntry] {
        entries.filter { now.timeIntervalSince($0.date) <= maxAgeDays * 86400 }
    }

    /// Distinctive words the user keeps writing: mid-sentence capitalised names, and long words used repeatedly.
    func vocabulary(limit: Int, maxAgeDays: Double = 30, now: Date = Date()) -> [String] {
        guard limit > 0 else { return [] }
        var freq: [String: Int] = [:]
        for e in recent(maxAgeDays, now) {
            let tokens = e.text.split(whereSeparator: { !($0.isLetter || $0 == "'" || $0.isNumber) }).map(String.init)
            for (i, t) in tokens.enumerated() where t.count > 2 {
                let capitalised = t.first!.isUppercase && i > 0
                let long = t.count >= 8
                if capitalised || long { freq[t, default: 0] += 1 }
            }
        }
        return freq.filter { $0.value >= 2 }.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(limit).map { $0.key }
    }

    private var countsCache: [String: Int]?
    var wordCounts: [String: Int] {
        if let c = countsCache { return c }
        var counts: [String: Int] = [:]
        for e in entries { for w in Self.words(e.text) { counts[w, default: 0] += 1 } }
        countsCache = counts
        return counts
    }

    var knownWords: Set<String> {
        // A word only counts as yours (name, jargon) once you've written it more than once, and never when it is a
        // known typo. Otherwise a misspelling you typed one time would stop being flagged forever.
        return Set(wordCounts.filter { $0.value >= 3 && Typo.common[$0.key] == nil }.keys)
    }
}

// MARK: - Statistics

/// The menu bar counter: exact up to four digits, then shortened so it stays narrow.
enum WordCount {
    static func short(_ n: Int) -> String {
        if n < 10_000 { return String(n) }
        if n < 1_000_000 { return "\(n / 1000)k" }
        return String(format: "%.1fM", Double(n / 100_000) / 10)
    }
}

final class Stats {
    let url: URL
    let acceptsURL: URL
    private(set) var days: [String: Int] = [:]
    private(set) var accepts: [String: Int] = [:]
    init(dir: URL) {
        url = dir.appendingPathComponent("stats.json")
        acceptsURL = dir.appendingPathComponent("stats-completions.json")
        if let d = try? Data(contentsOf: url), let m = try? JSONDecoder().decode([String: Int].self, from: d) { days = m }
        if let d = try? Data(contentsOf: acceptsURL), let m = try? JSONDecoder().decode([String: Int].self, from: d) { accepts = m }
    }
    static func key(_ d: Date = Date()) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: d)
    }
    func record(words: Int) {
        guard words > 0 else { return }
        days[Self.key(), default: 0] += words
        accepts[Self.key(), default: 0] += 1
        if let d = try? JSONEncoder().encode(days) { try? d.write(to: url, options: .atomic) }
        if let d = try? JSONEncoder().encode(accepts) { try? d.write(to: acceptsURL, options: .atomic) }
    }
    var today: Int { days[Self.key()] ?? 0 }
    var total: Int { days.values.reduce(0, +) }
    var todayCompletions: Int { accepts[Self.key()] ?? 0 }
    var totalCompletions: Int { accepts.values.reduce(0, +) }
    func reset() { days = [:]; accepts = [:]; try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: acceptsURL) }
}

// MARK: - Sync between Macs (shared folder, encrypted)

enum Keychain {
    static func set(_ value: String, account: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: "local.ghosty", kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
    static func get(account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "local.ghosty",
                                kSecAttrAccount as String: account, kSecReturnData as String: true]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

enum SyncError: Error { case badPassphrase, corrupt }

enum Sync {
    static func key(_ passphrase: String) -> SymmetricKey {
        SymmetricKey(data: SHA256.hash(data: Data(("ghosty-sync-v1:" + passphrase).utf8)))
    }

    /// Merges this Mac's history with the encrypted file in `folder`, then writes the merged result back.
    /// Returns how many entries were new to this Mac.
    @discardableResult
    static func syncNow(store: VoiceStore, folder: URL, passphrase: String) throws -> Int {
        let file = folder.appendingPathComponent("ghosty-voice.sync")
        let k = key(passphrase)
        var added = 0
        if let blob = try? Data(contentsOf: file) {
            guard let box = try? AES.GCM.SealedBox(combined: blob) else { throw SyncError.corrupt }
            guard let plain = try? AES.GCM.open(box, using: k) else { throw SyncError.badPassphrase }
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            guard let remote = try? dec.decode([VoiceEntry].self, from: plain) else { throw SyncError.corrupt }
            added = store.merge(remote)
        }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let sealed = try AES.GCM.seal(try enc.encode(store.entries), using: k)
        try sealed.combined!.write(to: file, options: .atomic)
        return added
    }
}

// MARK: - Word alternatives and synonyms

enum Alternatives {
    static func prompt(word: String, before: String, after: String, synonyms: Bool, model: String) -> (prompt: String, stops: [String]) {
        let ask = synonyms ? "synonyms" : "alternative words or short phrases"
        let system = "You suggest replacement words for a writer. Reply with exactly five numbered lines, best first, no explanations."
        let user = "Give five \(ask) that could replace “\(word)” in this sentence and still fit it grammatically.\n\n"
            + "Sentence: \(before)[\(word)]\(after)"
        let w = ChatTemplate.wrap(model: model, system: system, user: user, prefill: "1.")
        return (w.prompt, w.stops)
    }

    /// Parses "1. foo\n2. bar" style output (the leading "1." is part of the prefill) into clean unique options.
    static func parse(_ raw: String, exclude: String) -> [String] {
        let text = "1." + raw
        var out: [String] = []
        for line in text.split(whereSeparator: { $0 == "\n" || $0 == "," }) {
            var s = String(line).trimmingCharacters(in: .whitespaces)
            while let f = s.first, f.isNumber || f == "." || f == ")" || f == "-" || f == "•" || f == " " { s.removeFirst() }
            s = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'* ")).trimmingCharacters(in: .whitespaces)
            if s.isEmpty || s.count > 40 || s.lowercased() == exclude.lowercased() { continue }
            if out.contains(where: { $0.lowercased() == s.lowercased() }) { continue }
            out.append(s)
            if out.count == 5 { break }
        }
        return out
    }
}

// MARK: - Clipboard

enum Clipboard {
    static func read(limit: Int = 600) -> String {
        let pb = NSPasteboard.general
        let types = (pb.types ?? []).map { $0.rawValue }
        if types.contains("org.nspasteboard.ConcealedType") || types.contains("org.nspasteboard.TransientType") { return "" }
        guard let s = pb.string(forType: .string) else { return "" }
        return String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
    }
}

// MARK: - Showing a suggestion while it is still being written

/// Ends a suggestion at the first word the model is unsure of. A wrong guess costs more attention than a missing one.
struct SureWords {
    let least: Double              // how likely each word has to be, 0 to 1; 0 keeps everything
    private var kept = ""
    private var word = ""          // still being written
    private var logprob = 0.0
    private(set) var stopped = false
    var text: String { kept + word }

    init(least: Double) { self.least = least }

    /// `logprob` is nil when Ollama is too old to report it; those words are always kept.
    mutating func add(_ piece: String, logprob p: Double?) {
        if stopped { return }
        if piece.first?.isWhitespace == true, !word.allSatisfy({ $0.isWhitespace }) { finishWord() }
        if stopped { return }
        word += piece
        logprob += p ?? 0
    }

    /// Keeps the word just written, or drops it and ends the suggestion when it was too unlikely.
    mutating func finishWord() {
        if exp(logprob) < least { stopped = true } else { kept += word }
        word = ""
        logprob = 0
    }
}

/// Reads Ollama's streaming reply: one JSON object per line, cut at arbitrary points by the network.
struct StreamReader {
    private var buffer = Data()
    private var words: SureWords
    private(set) var done = false
    var text: String { words.text }
    var unsure: Bool { words.stopped }   // ended early because the next word was a guess

    init(least: Double = 0) { words = SureWords(least: least) }

    mutating func feed(_ data: Data) {
        buffer.append(data)
        while !unsure, let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer = Data(buffer[buffer.index(after: nl)...])
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            let p = (obj["logprobs"] as? [[String: Any]])?.reduce(0.0) { $0 + ($1["logprob"] as? Double ?? 0) }
            words.add(obj["response"] as? String ?? "", logprob: p)
            if obj["done"] as? Bool == true { words.finishWord(); done = true }
        }
    }
}

/// Small models tend to hand back whole phrases from the sentences they are shown.
enum Copying {
    static let run = 4   // this many words in a row is a copied phrase, not a coincidence

    private static func words(_ s: String) -> [(text: String, range: Range<String.Index>)] {
        s.split(whereSeparator: { $0.isWhitespace }).compactMap { w in
            let t = w.lowercased().filter { $0.isLetter || $0.isNumber }
            return t.isEmpty ? nil : (t, w.startIndex..<w.endIndex)
        }
    }

    /// Cuts `text`, the continuation of `draft`, where it starts copying one of `shown`, and says which ones it copied.
    /// A sentence the user has begun again themselves may be finished. With `growing`, a copy that has only just started
    /// (two or three words at the end) is held back too, without naming a source, so it never flashes up.
    static func cut(_ text: String, draft: String, shown: [String], growing: Bool = false) -> (text: String, sources: [String]) {
        guard !shown.isEmpty else { return (text, []) }
        let tail = String(draft.suffix(200)), whole = tail + text
        let all = words(whole), start = whole.index(whole.startIndex, offsetBy: tail.count)
        guard let first = all.firstIndex(where: { $0.range.upperBound > start }) else { return (text, []) }
        let has = { (w: [String], phrase: [String]) in
            w.count >= phrase.count && (0...(w.count - phrase.count)).contains { Array(w[$0..<$0 + phrase.count]) == phrase }
        }
        var sources = shown.map { ($0, words($0).map { $0.text }) }
        if first >= 2 { let begun = all[(first - 2)...first].map { $0.text }; sources.removeAll { has($0.1, begun) } }
        for i in first..<all.count {
            let left = all.count - i
            if left < (growing ? 2 : run) { break }
            let phrase = all[i..<min(i + run, all.count)].map { $0.text }
            let from = sources.filter { has($0.1, phrase) }
            if from.isEmpty { continue }
            return (String(whole[start..<max(start, all[i].range.lowerBound)]), left < run ? [] : from.map { $0.0 })
        }
        return (text, [])
    }
}

/// One suggestion as it grows, and how much of it the user has already taken by accepting or typing it.
struct LiveSuggestion {
    let prefix: String           // the text before the caret when the model was asked
    var suffix = ""
    var word: WordCompletion?    // checks how the model finishes a half-typed word
    var wordOnly = false
    var shown: [String] = []     // sentences the model was given as examples, which it must not hand back
    private(set) var copied: [String] = []   // the ones it did hand back
    private(set) var text = ""
    private(set) var taken = ""  // the part of `text` already used
    private(set) var typed = ""  // what reached the field (accepting can add or drop spaces and punctuation)
    private(set) var finished = false
    private(set) var rejected = false

    init(prefix: String, suffix: String = "", word: WordCompletion? = nil, wordOnly: Bool = false) {
        self.prefix = prefix; self.suffix = suffix; self.word = word; self.wordOnly = wordOnly
    }

    /// `raw` is everything the model has written so far. Until it finishes, only whole words count.
    mutating func update(raw: String, finished: Bool) {
        self.finished = finished
        let line = raw.prefix(while: { $0 != "\n" })
        let complete = finished || line.count < raw.count
        var usable = String(line)
        if !complete {
            guard let cut = usable.lastIndex(of: " ") else { return }
            usable = String(usable[..<cut])
        }
        // While streaming, text that repeats what follows the caret may still be a coincidence; the final pass trims it.
        guard var t = Clean.completion(usable, prefix: prefix, suffix: complete ? suffix : "") else {
            if complete { text = "" }
            return
        }
        let own = Copying.cut(t, draft: prefix, shown: shown, growing: !complete)
        copied = own.sources
        t = own.text
        while t.hasSuffix(" "), suffix.isEmpty { t.removeLast() }
        if t.isEmpty {
            if complete { text = "" }
            return
        }
        if let w = word {
            guard let checked = w.accept(model: t) else { rejected = true; text = ""; return }
            t = checked
        }
        if wordOnly {
            guard let w = Length.finishWordOnly(t, prefix: prefix) else { rejected = true; text = ""; return }
            t = w
        }
        text = t
    }

    /// The user took `shown` minus `rest`; `typed` is what was put in the field.
    mutating func take(shown: String, rest: String, typed: String) {
        taken += shown.dropLast(rest.count)
        self.typed += typed
    }

    /// What is left to suggest. Empty when the model went a different way than the text already taken.
    var remaining: String {
        guard text.hasPrefix(taken) else { return "" }
        var rest = String(text.dropFirst(taken.count))
        if typed.hasSuffix(" ") { while rest.hasPrefix(" ") { rest.removeFirst() } }
        return rest
    }

    /// Whether the field still reads as it should; false when the app hasn't caught up or the user is elsewhere.
    func matches(field: String) -> Bool { field.hasSuffix(String((prefix + typed).suffix(100))) }
}

// MARK: - Local model (Ollama)

private final class StreamDelegate: NSObject, URLSessionDataDelegate {
    var reader: StreamReader
    let onText: (String, Bool) -> Void
    init(least: Double, onText: @escaping (String, Bool) -> Void) { reader = StreamReader(least: least); self.onText = onText }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let before = reader.text
        reader.feed(data)
        if reader.unsure {   // nothing after this point would be shown, so let the model rest
            onText(reader.text, true)
            dataTask.cancel()
        } else if !reader.done, reader.text != before { onText(reader.text, false) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // A failed reply still ends the suggestion; a cancelled one was replaced or dismissed.
        if (error as? URLError)?.code != .cancelled { onText(reader.text, true) }
    }
}

enum LLM {
    private static func request(model: String, baseURL: String, prompt: String, stops: [String], numPredict: Int,
                                temperature: Double, timeout: TimeInterval, stream: Bool) -> URLRequest? {
        guard let url = URL(string: baseURL + "/api/generate") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": model, "prompt": prompt, "raw": true, "stream": stream, "keep_alive": "30m", "logprobs": stream,
            "options": ["num_predict": numPredict, "temperature": temperature, "top_p": 0.9, "stop": stops],
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return req
    }

    /// Calls `onText` on a background queue with everything written so far, and once more with `true` at the end.
    /// Stops at the first word less likely than `least`.
    static func stream(model: String, baseURL: String, prompt: String, stops: [String], numPredict: Int, temperature: Double,
                       least: Double = 0, timeout: TimeInterval = 8, onText: @escaping (String, Bool) -> Void) -> URLSessionDataTask? {
        guard let req = request(model: model, baseURL: baseURL, prompt: prompt, stops: stops, numPredict: numPredict,
                                temperature: temperature, timeout: timeout, stream: true) else { return nil }
        let session = URLSession(configuration: .ephemeral, delegate: StreamDelegate(least: least, onText: onText), delegateQueue: nil)
        let t = session.dataTask(with: req)
        t.resume()
        session.finishTasksAndInvalidate()
        return t
    }

    @discardableResult
    static func generate(model: String, baseURL: String, prompt: String, stops: [String], numPredict: Int,
                         temperature: Double, timeout: TimeInterval = 8,
                         completion: @escaping (String?) -> Void) -> URLSessionDataTask? {
        guard let req = request(model: model, baseURL: baseURL, prompt: prompt, stops: stops, numPredict: numPredict,
                                temperature: temperature, timeout: timeout, stream: false) else { completion(nil); return nil }
        let t = URLSession.shared.dataTask(with: req) { data, _, err in
            guard err == nil, let data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let text = obj["response"] as? String else { completion(nil); return }
            completion(text)
        }
        t.resume()
        return t
    }

    /// Blocking variant for tests.
    static func generateSync(model: String, baseURL: String, prompt: String, stops: [String], numPredict: Int = 30,
                             temperature: Double = 0, timeout: TimeInterval = 90) -> String? {
        let sem = DispatchSemaphore(value: 0)
        var result: String?
        generate(model: model, baseURL: baseURL, prompt: prompt, stops: stops, numPredict: numPredict,
                 temperature: temperature, timeout: timeout) { result = $0; sem.signal() }
        _ = sem.wait(timeout: .now() + timeout + 5)
        return result
    }

    static func pull(model: String, baseURL: String, completion: @escaping (Bool) -> Void) {
        guard let url = URL(string: baseURL + "/api/pull") else { completion(false); return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 3600
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["name": model, "stream": false])
        URLSession.shared.dataTask(with: req) { data, _, err in
            let status = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })?["status"] as? String
            completion(err == nil && status == "success")
        }.resume()
    }
}
