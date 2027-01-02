import Foundation

/// Finishes a sentence the user is retyping from the screen, word for word. Plain text matching: it needs no model, so
/// it answers at once and keeps working when Ollama is off or the Mac is overloaded.
enum ScreenCopy {
    private struct Word { let key: String; let range: Range<String.Index> }

    private static func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "'" || c == "’" }

    private static func words(_ s: String) -> [Word] {
        var out: [Word] = []
        var i = s.startIndex
        while i < s.endIndex {
            guard isWordCharacter(s[i]) else { i = s.index(after: i); continue }
            var j = i
            while j < s.endIndex, isWordCharacter(s[j]) { j = s.index(after: j) }
            out.append(Word(key: s[i..<j].lowercased().replacingOccurrences(of: "’", with: "'"), range: i..<j))
            i = j
        }
        return out
    }

    /// Enough of a match to be retyping and not coincidence: three words, or fewer when one of them is distinctive.
    private static func isConvincing(_ matched: [String], partialLetters: Int) -> Bool {
        let distinctive = matched.contains { $0.count >= 4 && !Relevance.stop.contains($0) }
        return matched.count >= 3 || (matched.count == 2 && distinctive) || (matched.count == 1 && distinctive && partialLetters >= 3)
    }

    /// What comes next in `blocks` (paragraphs seen on screen) after the words at the end of `draft`, up to the end of
    /// that sentence. Nil when nothing matches or the screen offers different ways to go on.
    static func continuation(of draft: String, in blocks: [String], maxWords: Int = 12) -> String? {
        let tail = String(draft.suffix(300))
        let typed = Array(words(tail).suffix(12))
        guard let last = typed.last else { return nil }
        let gap = String(tail[last.range.upperBound...])   // what was typed after the last word
        if gap.contains("\n") { return nil }
        let partial = gap.isEmpty

        var best = (score: 0, options: [String: String]())
        for block in blocks {
            let seen = words(block)
            for (j, w) in seen.enumerated() where partial ? w.key.hasPrefix(last.key) : w.key == last.key {
                var matched = partial ? [] : [last.key]
                var a = typed.count - 2, b = j - 1
                while a >= 0, b >= 0, typed[a].key == seen[b].key { matched.append(seen[b].key); a -= 1; b -= 1 }
                let letters = partial ? last.key.count : 0
                guard isConvincing(matched, partialLetters: letters) else { continue }
                let score = matched.count
                if score < best.score { continue }
                let from = partial ? block.index(w.range.lowerBound, offsetBy: last.key.count) : w.range.upperBound
                guard let text = rest(of: block, from: from, gap: gap, maxWords: maxWords) else { continue }
                if score > best.score { best = (score, [:]) }
                let next = words(text).first?.key ?? ""
                if text.count > best.options[next]?.count ?? 0 { best.options[next] = text }
            }
        }
        return best.options.count == 1 ? best.options.first!.value : nil
    }

    private static func rest(of block: String, from start: String.Index, gap: String, maxWords: Int) -> String? {
        var s = block[start...]
        if !gap.isEmpty {
            // Skip the punctuation and spaces already typed; the user may also have left some out.
            for c in gap { if s.first == c { s.removeFirst() } }
            if gap.last == " " { s = s.drop { !isWordCharacter($0) && !"([\"“$#@".contains($0) } }
        }
        var out = "", count = 0, inWord = false
        for c in s {
            if c.isWhitespace {
                if let p = out.last, ".!?".contains(p) { break }
                if count >= maxWords { break }
                if out.last != " " { out.append(" ") }
                inWord = false
                continue
            }
            if isWordCharacter(c), !inWord { count += 1; inWord = true }
            out.append(c)
        }
        while out.last == " " { out.removeLast() }
        return out.contains(where: isWordCharacter) ? out : nil
    }

    /// `Length` decides how much is offered, as it does for the model.
    static func maxWords(_ length: Length) -> Int {
        switch length { case .word: return 1; case .short: return 3; case .medium, .long: return 12 }
    }
}

/// A line of text and where it was seen (points, top-left origin).
struct SeenLine { let text: String; let rect: CGRect }

enum SeenText {
    /// Joins wrapped lines into paragraphs: the next line starts at about the same left edge, just below, in the same size.
    static func paragraphs(_ lines: [SeenLine]) -> [String] {
        var groups: [(last: CGRect, text: String)] = []
        for l in lines.sorted(by: { $0.rect.minY < $1.rect.minY }) {
            let h = l.rect.height
            if let i = groups.lastIndex(where: { g in
                abs(g.last.minX - l.rect.minX) < h * 1.5 && l.rect.minY - g.last.maxY < h * 0.9 && l.rect.minY > g.last.midY
                    && h / max(1, g.last.height) > 0.7 && h / max(1, g.last.height) < 1.4
            }) {
                groups[i] = (l.rect, groups[i].text + " " + l.text)
            } else {
                groups.append((l.rect, l.text))
            }
        }
        return groups.map { $0.text }
    }

    /// Lines outside the box being typed in, so the draft is never offered back.
    static func outside(_ field: CGRect?, _ lines: [SeenLine]) -> [SeenLine] {
        guard let f = field?.insetBy(dx: -4, dy: -4) else { return lines }
        return lines.filter { !f.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }
    }

    /// The lines above the caret in the field's column, for the model.
    static func above(caret: CGRect, field: CGRect?, _ lines: [SeenLine]) -> [String] {
        lines.filter { l in
            guard l.rect.maxY <= caret.minY + 2, l.rect.maxY > caret.minY - 600 else { return false }
            guard let f = field, f.width > 100 else { return true }
            return l.rect.midX > f.minX - 80 && l.rect.midX < f.maxX + 80
        }.sorted { $0.rect.minY < $1.rect.minY }.map { $0.text }
    }

    /// A tight box around the field, taller above it, where a label sits. Null when the box would be a sliver.
    static func neighborhood(caret: CGRect, field: CGRect?, limit: CGRect) -> CGRect {
        let box = (field?.isEmpty == false) ? field! : caret
        var r = CGRect(x: box.minX - 280, y: box.minY - 520, width: max(420, box.width + 360), height: box.height + 640)
        if r.width > 980 { r.size.width = 980 }
        if r.height > 820 { r.size.height = 820 }
        r = r.intersection(limit)
        guard r.width >= 80, r.height >= 48 else { return .null }
        return r
    }

    /// `crop` in display-global points, as a source rectangle from that display's top-left.
    static func localCrop(_ crop: CGRect, display: CGRect) -> CGRect {
        CGRect(x: crop.minX - display.minX, y: crop.minY - display.minY, width: crop.width, height: crop.height)
    }
}

/// When to look at the screen again. Reading is tied to what the user does, never to a timer.
struct LookTiming {
    static let pause: TimeInterval = 10      // typing again after this long: they were probably reading something
    static let whileTyping: TimeInterval = 20
    private var lastKey = Date.distantPast
    private var lastLook = Date.distantPast
    private var moved = true                 // scrolled, clicked or changed app since the last look

    mutating func screenMoved() { moved = true }

    /// Call for every typed key; true when a fresh look is due.
    mutating func key(at now: Date = Date()) -> Bool {
        let resumed = now.timeIntervalSince(lastKey) >= Self.pause
        lastKey = now
        let age = now.timeIntervalSince(lastLook)
        guard (resumed || moved) && age > 2 || age >= Self.whileTyping else { return false }
        lastLook = now
        moved = false
        return true
    }
}
