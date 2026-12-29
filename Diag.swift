import Foundation
enum Diag {
    static func write(_ line: String) {
        let url = Paths.dir.appendingPathComponent("status.txt")
        let stamp = ISO8601DateFormatter().string(from: Date())
        let text = "\(stamp) \(line)\n"
        // Keep the log small: past 200 KB, only the recent half stays.
        if let d = try? Data(contentsOf: url), d.count > 200_000 {
            try? Data(d.suffix(100_000)).write(to: url, options: .atomic)
        }
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { try? text.write(to: url, atomically: true, encoding: .utf8) }
    }
}

/// What Ghost Writer is doing right now, shown on the Settings → Test page.
enum Live {
    static var tapOK = false
    static var keys = 0
    static var lastKey = Date.distantPast
    static var lastApp = ""
    static var lastField = ""
    static var lastFieldAt = Date.distantPast
    static var lastSuggestion = ""
    static var lastSuggestionAt = Date.distantPast
    static var lastNote = ""
}
