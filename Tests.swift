import Foundation
import AppKit

// Self-test for the Ghost Writer engine. Build + run with ./test.sh
// Live checks talk to a real Ollama model (GHOSTY_MODEL, default qwen2.5:3b).

var passed = 0, failed = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    if ok { passed += 1; print("PASS  \(name)") }
    else { failed += 1; print("FAIL  \(name)  \(detail)") }
}

let model = ProcessInfo.processInfo.environment["GHOSTY_MODEL"] ?? "qwen2.5:3b"
let base = ProcessInfo.processInfo.environment["GHOSTY_URL"] ?? "http://localhost:11434"
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ghosty-test-\(UUID().uuidString)")
try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
_ = NSApplication.shared

// MARK: emoji
print("-- emoji")
check("token :smi", Emoji.token(in: "hello :smi") == "smi")
check("token at start", Emoji.token(in: ":fire") == "fire")
check("no token in 10:30", Emoji.token(in: "meet at 10:30") == nil)
check("no token for url", Emoji.token(in: "see http://") == nil)
check("no token for 1 char", Emoji.token(in: "hi :s") == nil)
check(":fire -> 🔥", Emoji.matches("fire").first?.emoji == "🔥")
check(":rock finds rocket", Emoji.matches("rock").first?.emoji == "🚀")
check(":smi has several", Emoji.matches("smi").count >= 2)
check(":zzzzz none", Emoji.matches("zzzzz").isEmpty)

// MARK: autocorrect
print("-- autocorrect")
let t1 = Typo.check(prefix: "I think teh ")
check("teh -> the", t1?.replacement == "the" && t1?.trailingSpace == true, "\(String(describing: t1))")
let t2 = Typo.check(prefix: "Please recieve")
check("recieve -> receive", t2?.replacement == "receive", "\(String(describing: t2))")
check("valid word untouched", Typo.check(prefix: "This is fine ") == nil)
check("partial valid word untouched", Typo.check(prefix: "I will go tomor") == nil)
check("capitalised name untouched", Typo.check(prefix: "Thanks Zxqvb ") == nil)
check("email untouched", Typo.check(prefix: "write to bob@exmple") == nil)
check("known vocabulary ignored", Typo.check(prefix: "ask the frobnitz ", ignore: ["frobnitz"]) == nil)
check("distance", Typo.distance("kitten", "sitting") == 3)

// MARK: prompt building
print("-- prompt")
var pc = PromptContext(prefix: "Hi Alex, thanks for the", suffix: "")
pc.instructions = "Always sound warm and brief."
pc.appInstructions = "This is Slack: be casual."
pc.clipboard = "Invoice 4821 attached"
pc.appName = "Mail"
pc.voiceExamples = ["Cheers, talk soon!"]
pc.vocabulary = ["Zephyr"]
let built = Prompt.build(pc, model: "qwen2.5:3b")
check("ChatML wrapper", built.prompt.hasPrefix("<|im_start|>system"))
check("the draft is the user's own open message", built.prompt.hasSuffix("<|im_start|>user\nHi Alex, thanks for the"))
check("prefill is last", built.prompt.hasSuffix("Hi Alex, thanks for the"))
check("global instructions included", built.prompt.contains("Always sound warm and brief."))
check("per-app instructions included", built.prompt.contains("This is Slack: be casual."))
check("clipboard included", built.prompt.contains("Invoice 4821 attached"))
check("voice example included", built.prompt.contains("Cheers, talk soon!"))
var gap = pc; gap.suffix = " today"
let gapBuilt = Prompt.build(gap, model: "qwen2.5:3b").prompt
check("filling a gap keeps the instructions format", gapBuilt.hasSuffix("<|im_start|>assistant\nHi Alex, thanks for the") && gapBuilt.contains("Zephyr"))
check("stops include newline and im_end", built.stops.contains("\n") && built.stops.contains("<|im_end|>"))
pc.recent = ["See you at five."]; pc.style = .developer
let styled = Prompt.build(pc, model: "qwen2.5:3b").prompt
func at(_ s: String) -> String.Index? { styled.range(of: s)?.lowerBound }
if let s = at(WritingStyle.developer.samples[0]), let r = at("See you at five."), let c = at("Invoice 4821 attached") {
    check("style samples, then own sentences, then what changes", s < r && r < c)
} else { check("style samples, then own sentences, then what changes", false, styled) }
check("own style adds nothing", WritingStyle.mine.samples.isEmpty && WritingStyle.mine.note.isEmpty)
var mid = PromptContext(prefix: "Let's meet at", suffix: " 3pm tomorrow")
check("suffix instruction present", Prompt.build(mid, model: "qwen2.5:3b").prompt.contains("3pm tomorrow"))
check("gemma template", Prompt.build(pc, model: "gemma3:4b").prompt.hasSuffix("<start_of_turn>user\nHi Alex, thanks for the"))
check("qwen3 disables thinking when it answers", Prompt.build(gap, model: "qwen3:8b").prompt.contains("</think>"))
check("unknown model plain", Prompt.build(pc, model: "foo:1b").prompt == "Hi Alex, thanks for the")

print("-- form field")
check("short labels kept", ScreenLines.labels(["Institution", "Please tell us about your previous employment history today", "North Yard", "Repair Shop"], skipping: "Institution") == "North Yard\nRepair Shop")
check("institution wants a fact", FieldFacts.wantsFact("Institution"))
check("file name is not a person's name", !FieldFacts.wantsFact("File name"))
check("search box is skipped", FieldFacts.isSearch("Address and search bar"))
check("blank institution field is worth a look", FieldFacts.shouldLook(typed: "", label: "Institution", singleLine: true, resumeSaved: false))
check("blank search field is not", !FieldFacts.shouldLook(typed: "", label: "Search", singleLine: true, resumeSaved: true))
check("one letter in a tall field does not look", !FieldFacts.shouldLook(typed: "H", label: "", singleLine: false, resumeSaved: true))
check("one letter in a one-line field with a résumé does", FieldFacts.shouldLook(typed: "H", label: "", singleLine: true, resumeSaved: true))
var form = PromptContext(prefix: "")
form.fieldLabel = "Institution"
form.nearby = "Repair Shop"
form.resume = "Mechanic at North Yard Garage, 2018 to 2022."
form.voiceExamples = ["Cheers, talk soon!"]
form.appName = "Google Chrome"
form.windowTitle = "Sample form"
let formPrompt = Prompt.build(form, model: "qwen2.5:3b").prompt
check("form prompt names the field", formPrompt.contains("labeled “Institution”"))
check("form prompt keeps the short line", formPrompt.contains("Repair Shop"))
check("form prompt includes the résumé", formPrompt.contains("North Yard"))
check("form prompt asks for the value", formPrompt.contains("only its value") && formPrompt.contains("only the value"))
check("form prompt skips saved sentences", !formPrompt.contains("Cheers, talk soon!"))
check("form value is the assistant reply", formPrompt.contains("<|im_start|>assistant\n"))
var mail = PromptContext(prefix: "Hi Alex, thanks for the update on the schedule and I wanted to add one more thing")
mail.fieldLabel = "Message body"
mail.screenText = "Please bring printed copies."
mail.resume = form.resume
check("a long message is the field", FieldFacts.kind(mail) == .field)
let mailPrompt = Prompt.build(mail, model: "qwen2.5:3b").prompt
check("a long message keeps the page and the field name", mailPrompt.contains("Message body") && mailPrompt.contains("printed copies") && mailPrompt.contains("what belongs in"))
check("a long message is not a one-word value", !mailPrompt.contains("only its value"))
check("a long message does not take the résumé", !mailPrompt.contains("North Yard"))
var comment = PromptContext(prefix: "")
comment.fieldLabel = "Comment"
comment.resume = form.resume
check("a comment box is filled as that field", FieldFacts.kind(comment) == .field)
check("a comment box does not take the résumé", !Prompt.build(comment, model: "qwen2.5:3b").prompt.contains("North Yard"))
var search = PromptContext(prefix: "jet")
search.fieldLabel = "Search"
search.nearby = "Certification status"
search.resume = form.resume
search.facts = "North Yard"
check("a search field is asked for its value", FieldFacts.kind(search) == .field)
let searchPrompt = Prompt.build(search, model: "qwen2.5:3b").prompt
check("a search field uses the page", searchPrompt.contains("Certification status") && searchPrompt.contains("what belongs in"))
check("a search field does not take the résumé", !searchPrompt.contains("Mechanic") && !searchPrompt.contains("North Yard"))
var beside = PromptContext(prefix: "See you tomorrow")
beside.screenText = "Gate B12"
beside.nearby = "Denver"
let besidePrompt = Prompt.build(beside, model: "qwen2.5:3b").prompt
check("the page around a sentence is kept", besidePrompt.contains("Gate B12") && besidePrompt.contains("Denver"))
var remembered = PromptContext(prefix: "")
remembered.fieldLabel = "Institution"
remembered.facts = "North Yard"
check("saved facts fill the field without a résumé", FieldFacts.filling(remembered))
let rememberedPrompt = Prompt.build(remembered, model: "qwen2.5:3b").prompt
check("form prompt includes the saved fact", rememberedPrompt.contains("North Yard") && rememberedPrompt.contains("only its value"))
var commentFacts = PromptContext(prefix: "")
commentFacts.fieldLabel = "Comment"
commentFacts.facts = "North Yard"
check("a comment box does not take saved facts", FieldFacts.kind(commentFacts) == .field && !Prompt.build(commentFacts, model: "qwen2.5:3b").prompt.contains("North Yard"))
check("a blank line with a saved fact is worth a look", FieldFacts.shouldLook(typed: "", label: "", singleLine: true, resumeSaved: false, factsSaved: true))
check("a blank line with nothing saved is not", !FieldFacts.shouldLook(typed: "", label: "", singleLine: true, resumeSaved: false))
check("british spelling note", Language.note(Locale(identifier: "en_GB")).contains("British"))
check("catalog lists the nine models", ModelCatalog.all.count == 9)
check("16 GB starts on Qwen 3 4B", ModelCatalog.recommended(memoryGB: 16) == "qwen3:4b-instruct")
check("8 GB starts on the light model", ModelCatalog.recommended(memoryGB: 8) == "gemma3:1b")
check("Qwen 3 8B fits 16 GB", ModelCatalog.fits(ModelCatalog.model(tag: "qwen3:8b")!, memoryGB: 16))
check("26B needs more than 16 GB", !ModelCatalog.fits(ModelCatalog.model(tag: "gemma4:26b")!, memoryGB: 16))
check("30B is not fetched on its own", !ModelCatalog.shouldFetch("qwen3:30b-instruct", memoryGB: 16))
check("a typed tag is fetched", ModelCatalog.shouldFetch("qwen2.5:7b", memoryGB: 16))
check("installed tag matches the :latest name", ModelCatalog.isInstalled(["qwen3:4b-instruct:latest"], tag: "qwen3:4b-instruct"))
check("a longer tag is a different model", !ModelCatalog.isInstalled(["qwen3:4b-instruct:latest"], tag: "qwen3:4b"))
check("the packaged server is the default", ModelHome.baseURL(env: [:], saved: nil) == "http://127.0.0.1:11435")
check("the old Ollama port uses the packaged server", ModelHome.baseURL(env: [:], saved: "http://localhost:11434") == "http://127.0.0.1:11435")
check("a server you set is kept", ModelHome.baseURL(env: [:], saved: "http://192.168.1.9:11434") == "http://192.168.1.9:11434")
check("GHOSTY_URL wins", ModelHome.baseURL(env: ["GHOSTY_URL": "http://localhost:11434"], saved: nil) == "http://localhost:11434")
mid.suffix = ""

// MARK: cleaning
print("-- clean")
check("first line only", Clean.completion(" great work\nsecond line", prefix: "That was") == " great work")
check("leading space dropped after space", Clean.completion(" great", prefix: "That was ") == "great")
check("suffix overlap trimmed", Clean.completion(" 3pm tomorrow", prefix: "Let's meet at", suffix: " 3pm tomorrow") == nil)
check("partial overlap trimmed", Clean.completion(" about 3pm tom", prefix: "meet at", suffix: " 3pm tomorrow") == " about")
check("empty is nil", Clean.completion("   ", prefix: "x") == nil)

// MARK: voice store
print("-- voice")
let vdir = tmp.appendingPathComponent("a"); try? FileManager.default.createDirectory(at: vdir, withIntermediateDirectories: true)
let store = VoiceStore(dir: vdir)
check("short text rejected", !store.record("ok thanks", app: "Mail"))
check("api-key-like rejected", !store.record("my key is sk_live_abcdefghijklmnopqrstuvwxyz123456 ok", app: "Mail"))
check("normal text recorded", store.record("Thanks for sending the Zephyr roadmap over, much appreciated.", app: "Mail"))
store.record("Please share the Zephyr roadmap before Thursday's planning call.", app: "Mail")
store.record("Lunch at the new ramen place sounds perfect to me.", app: "Messages")
check("persisted to disk", VoiceStore(dir: vdir).entries.count == 3)
let ex = store.examples(for: "Can you send me the roadmap", count: 1)
check("most similar example retrieved", ex.first?.contains("roadmap") == true, "\(ex)")
check("vocabulary finds Zephyr", store.vocabulary(limit: 5).contains("Zephyr"), "\(store.vocabulary(limit: 5))")
check("a word used once is not yet trusted", !store.knownWords.contains("roadmap"))
let attrs = try? FileManager.default.attributesOfItem(atPath: store.url.path)
check("file mode 0600", (attrs?[.posixPermissions] as? NSNumber)?.intValue == 0o600)
store.deleteAll()
check("delete all", store.entries.isEmpty && VoiceStore(dir: vdir).entries.isEmpty)

print("-- facts")
let fdir = tmp.appendingPathComponent("facts")
try? FileManager.default.createDirectory(at: fdir, withIntermediateDirectories: true)
let factStore = FactStore(dir: fdir)
check("one letter is not a fact", !factStore.record("E", label: "Institution", domain: "forms.example"))
check("a sentence is not a fact", !factStore.record("I worked at North Yard for five years and then I left.", label: "Institution", domain: "forms.example"))
check("a search is not a fact", !factStore.record("North Yard", label: "Search flights", domain: "forms.example"))
check("a token is not a fact", !factStore.record("token_example_abcdefghij", label: "Institution", domain: "forms.example"))
check("a short answer is saved", factStore.record("North Yard", label: "Institution", domain: "forms.example"))
factStore.record("Community College", label: "Institution", domain: "example.com", now: Date().addingTimeInterval(-100))
factStore.record("555-0100", label: "Phone", domain: "forms.example", now: Date().addingTimeInterval(-50))
let factLines = factStore.lines(domain: "forms.example", label: "Institution")
func factNamed(_ lines: [String], _ text: String) -> Int? { lines.firstIndex { $0 == text || $0.hasPrefix(text + " (") } }
check("same site comes first", factLines.first?.hasPrefix("North Yard") == true, "\(factLines)")
check("same label from another site follows", (factNamed(factLines, "Community College") ?? -1) > (factNamed(factLines, "North Yard") ?? 99))
factStore.record("north yard", label: "School", domain: "forms.example")
check("same answer is stored once", factStore.entries.filter { FactStore.normalize($0.text) == "north yard" && $0.domain == "forms.example" }.count == 1)
factStore.record("North Yard Garage", label: "Institution", domain: "forms.example")
check("a longer answer replaces its stub", !factStore.entries.contains { $0.domain == "forms.example" && FactStore.normalize($0.text) == "north yard" })
check("facts persisted", FactStore(dir: fdir).entries.contains { $0.text == "North Yard Garage" })
let factBytes = (try? Data(contentsOf: factStore.url)) ?? Data()
check("facts file is encrypted", !factBytes.isEmpty && factBytes.range(of: Data("North Yard Garage".utf8)) == nil)
let legacyDir = tmp.appendingPathComponent("legacy-facts")
try? FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
let legacyJSON = #"[{"text":"Springfield","label":"City","domain":"maps.example","date":"2023-11-14T22:13:20Z"}]"#
try? Data(legacyJSON.utf8).write(to: legacyDir.appendingPathComponent("facts.json"))
let legacy = FactStore(dir: legacyDir)
check("an older facts file still loads", legacy.entries.contains { $0.text == "Springfield" && $0.app.isEmpty && $0.window.isEmpty })
factStore.record("Springfield", label: "City", domain: "maps.example", app: "Chrome", window: "Address", nearby: "Illinois", now: Date())
let city = factStore.lines(domain: "maps.example", label: "City")
check("a saved answer keeps where it was typed", city.contains { $0.contains("Springfield") && $0.contains("Address") && $0.contains("Illinois") }, "\(city)")
let factMode = try? FileManager.default.attributesOfItem(atPath: factStore.url.path)
check("facts file mode 0600", (factMode?[.posixPermissions] as? NSNumber)?.intValue == 0o600)
check("trimmed to the cap", FactStore.trimmed(Array(repeating: FactEntry(text: "A", label: "", domain: "d", date: Date()), count: 5), max: 2).count == 2)
factStore.deleteAll()
check("facts delete", factStore.entries.isEmpty && FactStore(dir: fdir).entries.isEmpty)

// MARK: stats
print("-- stats")
let stats = Stats(dir: tmp)
stats.record(words: 7); stats.record(words: 3)
check("stats today", stats.today == 10 && Stats(dir: tmp).total == 10)

// MARK: sync
print("-- sync")
let dirA = tmp.appendingPathComponent("macA"), dirB = tmp.appendingPathComponent("macB"), shared = tmp.appendingPathComponent("icloud")
for d in [dirA, dirB, shared] { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
let a = VoiceStore(dir: dirA), b = VoiceStore(dir: dirB)
a.record("This sentence was written on the first Mac today.", app: "Notes")
b.record("And this other sentence came from the second Mac.", app: "Mail")
do {
    try Sync.syncNow(store: a, folder: shared, passphrase: "hunter2")
    let added = try Sync.syncNow(store: b, folder: shared, passphrase: "hunter2")
    check("B received A's entry", added == 1 && b.entries.count == 2)
    let back = try Sync.syncNow(store: a, folder: shared, passphrase: "hunter2")
    check("A received B's entry", back == 1 && a.entries.count == 2)
    let again = try Sync.syncNow(store: a, folder: shared, passphrase: "hunter2")
    check("idempotent", again == 0 && a.entries.count == 2)
    let raw = try Data(contentsOf: shared.appendingPathComponent("ghosty-voice.sync"))
    check("file is encrypted", !String(decoding: raw, as: UTF8.self).contains("first Mac"))
    let fa = FactStore(dir: dirA), fb = FactStore(dir: dirB)
    fa.record("North Yard", label: "Institution", domain: "forms.example", app: "Chrome", window: "Sample form", nearby: "Repair Shop")
    try Sync.syncNow(store: a, folder: shared, passphrase: "hunter2", facts: fa)
    try Sync.syncNow(store: b, folder: shared, passphrase: "hunter2", facts: fb)
    check("short answers sync with the window around them", fb.entries.contains { $0.text == "North Yard" && $0.window == "Sample form" && $0.nearby == "Repair Shop" })
    let factRaw = try Data(contentsOf: shared.appendingPathComponent("ghosty-facts.sync"))
    check("synced short answers are encrypted", factRaw.range(of: Data("North Yard".utf8)) == nil)
} catch { check("sync round trip", false, "\(error)") }
do { try Sync.syncNow(store: a, folder: shared, passphrase: "wrong"); check("wrong passphrase rejected", false) }
catch { check("wrong passphrase rejected", (error as? SyncError) == .badPassphrase, "\(error)") }

// MARK: alternatives parser
print("-- alternatives parser")
let parsed = Alternatives.parse(" glad\n2. happy\n3. \"pleased\"\n4) delighted\n5. thrilled\n6. extra", exclude: "happy")
check("parse + exclude + cap", parsed == ["glad", "pleased", "delighted", "thrilled", "extra"], "\(parsed)")

// MARK: live model
print("-- live model (\(model))")
func complete(_ c: PromptContext) -> String? {
    let p = Prompt.build(c, model: model)
    guard let raw = LLM.generateSync(model: model, baseURL: base, prompt: p.prompt, stops: p.stops, numPredict: 28) else { return nil }
    return Clean.completion(raw, prefix: c.prefix, suffix: c.suffix)
}
let plain = complete(PromptContext(prefix: "Thanks for getting back to me. I wanted to follow up on", language: Language.note()))
print("      plain      -> \(plain ?? "nil")")
check("plain completion returns text", plain != nil && !plain!.isEmpty)

var midCtx = PromptContext(prefix: "Let's meet at", suffix: " 3pm tomorrow to go over the budget.")
midCtx.language = Language.note()
let midOut = complete(midCtx)
print("      mid-line   -> \(midOut ?? "nil")")
check("mid-line completion returns text without repeating suffix", midOut == nil || !midOut!.contains("3pm tomorrow"))

var instr = PromptContext(prefix: "Dear team, ", language: Language.note())
instr.instructions = "Always end with an exclamation mark!!!"
let excl = complete(instr) ?? ""
print("      style rule -> \(excl)")
check("custom instructions steer output (exclamation rule)", excl.contains("!"))
var perApp = PromptContext(prefix: "Dear team, ", language: Language.note())
perApp.appInstructions = "Always end with an exclamation mark!!!"
let perAppOut = complete(perApp) ?? ""
print("      per-app    -> \(perAppOut)")
check("per-app instructions steer output", perAppOut.contains("!"))
var none = PromptContext(prefix: "Dear team, ", language: Language.note())
check("control without instructions has no exclamation", !(complete(none) ?? "").contains("!"))
var school = PromptContext(prefix: "", language: Language.note())
school.fieldLabel = "Institution"
school.resume = "Mechanic at North Yard Garage, 2018 to 2022."
let schoolOut = complete(school) ?? ""
print("      institution -> \(schoolOut)")
check("institution field uses the résumé", schoolOut.lowercased().contains("north yard") || schoolOut.lowercased().contains("garage"), schoolOut)
var savedFact = PromptContext(prefix: "", language: Language.note())
savedFact.fieldLabel = "Institution"
savedFact.facts = "North Yard"
let factOut = complete(savedFact) ?? ""
print("      saved fact -> \(factOut)")
check("institution field uses a saved fact", factOut.lowercased().contains("north yard"), factOut)
// MARK: shortcuts / length / punctuation
print("-- features")
let sc = Shortcut(keyCode: 50, mods: Shortcuts.ctrl)
check("shortcut display ⌃`", sc.display == "⌃`", sc.display)
check("shortcut matches", sc.matches(key: 50, flags: .maskControl))
check("shortcut rejects extra modifier", !sc.matches(key: 50, flags: [.maskControl, .maskShift]))
check("shortcut ignores caps lock", sc.matches(key: 50, flags: [.maskControl, .maskAlphaShift]))
check("default full key is `", Shortcuts.get("full") == Shortcut(keyCode: 50, mods: 0))
Shortcuts.set("toggleGlobal", Shortcut(keyCode: 40, mods: Shortcuts.ctrl | Shortcuts.opt))
check("shortcut round trips", Shortcuts.get("toggleGlobal")?.display == "⌃⌥K")
Shortcuts.set("toggleGlobal", nil)
check("shortcut can be cleared", Shortcuts.get("toggleGlobal") == nil)
Shortcuts.set("full", nil)
check("default shortcut can be cleared", Shortcuts.get("full") == nil)
Shortcuts.reset("full"); Shortcuts.reset("toggleGlobal")
check("reset restores default", Shortcuts.get("full") != nil)

check("word-only finishes the word", Length.finishWordOnly("ing the report", prefix: "I am writ") == "ing")
check("word-only silent after space", Length.finishWordOnly("the report", prefix: "I am ") == nil)
check("tokens grow with length", Length.word.tokens < Length.short.tokens && Length.short.tokens < Length.medium.tokens && Length.medium.tokens < Length.long.tokens)
check("battery shortens", Power.length(base: .long, onBattery: true, shorter: true) == .medium)
check("no shortening on AC", Power.length(base: .long, onBattery: false, shorter: true) == .long)

check("punct split", Punct.split("there,").trail == "," && Punct.split("there,").body == "there")
let pw = Punct.apply("there,", full: false, mode: .withFull)
check("word accept drops comma, keeps it suggested", pw.typed == "there" && pw.rest == ",")
let pf = Punct.apply("there.", full: true, mode: .withFull)
check("full accept keeps period", pf.typed == "there." && pf.rest == "")
let pn = Punct.apply("there.", full: true, mode: .never)
check("never mode strips even on full", pn.typed == "there" && pn.rest == ".")
let pa = Punct.apply("there,", full: false, mode: .always)
check("always mode keeps punctuation", pa.typed == "there," && pa.rest == "")
let po = Punct.apply(",", full: false, mode: .withFull)
check("lone punctuation is inserted on the next press", po.typed == "," && po.rest == "")
let fw = Punct.firstWord(" the quick fox", trailingSpace: false)
check("first word without space", fw.word == " the" && fw.rest == " quick fox", "\(fw)")
let fs = Punct.firstWord(" the quick fox", trailingSpace: true)
check("first word with trailing space", fs.word == " the " && fs.rest == "quick fox", "\(fs)")

check("emoticon :) found", Emoji.emoticon(in: "great job :)")?.emoji == "🙂")
check("emoticon <3 found", Emoji.emoticon(in: "love it <3")?.emoji == "❤️")
check("emoticon needs space before", Emoji.emoticon(in: "a:)") == nil)
check("emoticon :-D longest match", Emoji.emoticon(in: "ha :-D")?.emoji == "😄")
check("skin tone applied to 👍", Emoji.variants("👍", skin: 3, gender: 0, includeNeutral: false) == ["👍🏽"], "\(Emoji.variants("👍", skin: 3, gender: 0, includeNeutral: false))")
check("neutral variant added", Emoji.variants("👍", skin: 3, gender: 0, includeNeutral: true) == ["👍🏽", "👍"])
check("no skin tone on 🔥", Emoji.variants("🔥", skin: 4, gender: 0, includeNeutral: true) == ["🔥"])
check("heart keeps its variation selector", Emoji.variants("❤️", skin: 2, gender: 0, includeNeutral: false) == ["❤️"])
check("woman shrug", Emoji.variants("🤷", skin: 0, gender: 2, includeNeutral: false) == ["🤷‍♀️"], "\(Emoji.variants("🤷", skin: 0, gender: 2, includeNeutral: false))")

// per-app preferences
AppPrefs.all = [:]
check("Finder off by built-in default", !AppPrefs.completionsEnabled(app: "com.apple.finder", domain: nil, enabledByDefault: true, legacyDisabled: false))
AppPrefs.set("com.apple.finder", "enabled", .on)
check("user can override built-in off", AppPrefs.completionsEnabled(app: "com.apple.finder", domain: nil, enabledByDefault: true, legacyDisabled: false))
check("normal app on by default", AppPrefs.completionsEnabled(app: "com.apple.TextEdit", domain: nil, enabledByDefault: true, legacyDisabled: false))
check("off-by-default global turns normal app off", !AppPrefs.completionsEnabled(app: "com.apple.TextEdit", domain: nil, enabledByDefault: false, legacyDisabled: false))
AppPrefs.set("com.apple.TextEdit", "enabled", .on)
check("explicit on beats off-by-default", AppPrefs.completionsEnabled(app: "com.apple.TextEdit", domain: nil, enabledByDefault: false, legacyDisabled: false))
AppPrefs.set("domain:mail.example.com", "enabled", .off)
check("site rule beats app rule", !AppPrefs.completionsEnabled(app: "com.apple.TextEdit", domain: "mail.example.com", enabledByDefault: true, legacyDisabled: false))
check("legacy disabled list still honoured", !AppPrefs.completionsEnabled(app: "com.example.old", domain: nil, enabledByDefault: true, legacyDisabled: true))
check("Passwords never recorded", !AppPrefs.recording(app: "com.apple.Passwords", domain: nil, global: true))
check("1Password stays out", !AppPrefs.completionsEnabled(app: "com.1password.1password", domain: nil, enabledByDefault: true, legacyDisabled: false))
check("1Password 7 stays out", !AppPrefs.completionsEnabled(app: "com.agilebits.onepassword7", domain: nil, enabledByDefault: true, legacyDisabled: false))
check("Bitwarden stays out", !AppPrefs.completionsEnabled(app: "com.bitwarden.desktop", domain: nil, enabledByDefault: true, legacyDisabled: false))
check("1Password is not recorded", !AppPrefs.recording(app: "com.1password.1password", domain: nil, global: true))
check("Bitwarden is not recorded", !AppPrefs.recording(app: "com.bitwarden.desktop", domain: nil, global: true))
check("Terminal still completes", AppPrefs.completionsEnabled(app: "com.apple.Terminal", domain: nil, enabledByDefault: true, legacyDisabled: false))
check("Claude still completes", AppPrefs.completionsEnabled(app: "com.anthropic.claudefordesktop", domain: nil, enabledByDefault: true, legacyDisabled: false))
AppPrefs.set("com.1password.1password", "enabled", .on)
check("1Password can be turned back on", AppPrefs.completionsEnabled(app: "com.1password.1password", domain: nil, enabledByDefault: true, legacyDisabled: false))
check("subtitle reports off", AppPrefs.subtitle("com.apple.Preview", enabledByDefault: true, legacyDisabled: false).contains("off"))
AppPrefs.all = [:]

var cache = CompletionCache()
let cachedAt = Date(timeIntervalSince1970: 1_700_000_000)
let instField = CompletionCache.fieldKey("Institution")
let instPage = CompletionCache.pageKey(nearby: "North Yard\nRepair Shop", screen: "Certification form")
cache.store(model: "qwen3:4b-instruct", field: instField, page: instPage, draft: "", completion: "North Yard Garage", now: cachedAt)
check("cached institution fills a blank field", cache.rest(model: "qwen3:4b-instruct", field: instField, page: instPage, draft: "", now: cachedAt) == "North Yard Garage")
check("cached institution keeps the rest", cache.rest(model: "qwen3:4b-instruct", field: instField, page: instPage, draft: "North", now: cachedAt.addingTimeInterval(1)) == " Yard Garage")
check("a different word misses the cache", cache.rest(model: "qwen3:4b-instruct", field: instField, page: instPage, draft: "Penn", now: cachedAt.addingTimeInterval(1)) == nil)
check("a different page misses the cache", cache.rest(model: "qwen3:4b-instruct", field: instField, page: CompletionCache.pageKey(nearby: "Other School", screen: "Certification form"), draft: "", now: cachedAt.addingTimeInterval(1)) == nil)
check("a different model misses the cache", cache.rest(model: "gemma3:4b", field: instField, page: instPage, draft: "", now: cachedAt.addingTimeInterval(1)) == nil)
var expired = CompletionCache()
expired.store(model: "qwen3:4b-instruct", field: instField, page: instPage, draft: "", completion: "North Yard Garage", now: cachedAt)
check("an old completion misses the cache", expired.rest(model: "qwen3:4b-instruct", field: instField, page: instPage, draft: "", now: cachedAt.addingTimeInterval(8)) == nil)
var blank = CompletionCache()
blank.store(model: "qwen3:4b-instruct", field: instField, page: instPage, draft: "", completion: "   ", now: cachedAt)
check("an empty completion is not cached", blank.rest(model: "qwen3:4b-instruct", field: instField, page: instPage, draft: "", now: cachedAt) == nil)
check("labels are the page when they exist", CompletionCache.pageKey(nearby: "School", screen: "this changes as you type") == CompletionCache.pageKey(nearby: "School", screen: "typed more"))
let platterIcon = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in NSColor.systemBlue.setFill(); rect.fill(); return true }
let platter = MenuPlatter.image(icon: platterIcon, count: "232")
check("menu platter is wider than the icon", platter.size.width > platterIcon.size.width + 8)
check("menu platter matches the status button", platter.size.height == 24)
check("menu platter keeps its own colors", platter.isTemplate == false)
if let tiff = platter.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let raw = rep.bitmapData {
    let i = 12 * rep.bytesPerRow + 1 * (rep.bitsPerPixel / 8)
    check("menu platter fill is the dark capsule", raw[i] == 28 && raw[i + 1] == 33 && raw[i + 2] == 42 && raw[i + 3] == 255)
} else {
    check("menu platter fill is the dark capsule", false, "no bitmap")
}

// statistics
let sdir = tmp.appendingPathComponent("stats"); try? FileManager.default.createDirectory(at: sdir, withIntermediateDirectories: true)
let st = Stats(dir: sdir)
st.record(words: 5); st.record(words: 3)
check("stats words total", st.total == 8 && st.today == 8)
check("stats counts completions", st.totalCompletions == 2 && st.todayCompletions == 2)
check("stats persisted", Stats(dir: sdir).totalCompletions == 2)
let b30 = Stats.buckets(days: st.days, range: 30, group: .day)
check("30-day series has 30 buckets", b30.count == 30, "\(b30.count)")
check("series ends with today's words", b30.last?.value == 8)
check("series sums to total", b30.map { $0.value }.reduce(0, +) == 8)
check("weekly grouping merges days", Stats.buckets(days: st.days, range: 30, group: .week).count < 30)
check("monthly grouping sums", Stats.buckets(days: st.days, range: 90, group: .month).map { $0.value }.reduce(0, +) == 8)
st.reset()
check("stats reset", st.total == 0)

// typing history management
let vh = VoiceStore(dir: tmp.appendingPathComponent("vh").standardizedFileURL.deletingLastPathComponent().appendingPathComponent("vh-\(UUID().uuidString)"))
try? FileManager.default.createDirectory(at: vh.url.deletingLastPathComponent(), withIntermediateDirectories: true)
_ = vh.record("The quarterly report is ready for review tomorrow", app: "Mail")
_ = vh.record("Let me know if the schedule works for you", app: "Notes")
check("duplicate sentence not recorded twice", !vh.record("Let me know if the schedule works for you", app: "Notes"))
vh.delete(app: "Mail")
check("delete one app's history", vh.entries.count == 1 && vh.entries[0].app == "Notes")
vh.delete(ids: Set(vh.entries.map { $0.id }))
check("delete by id", vh.entries.isEmpty)

var ow = PromptContext(prefix: "Sounds good", language: Language.note())
ow.otherWindows = "[Messages — Alex]\nCan you send the Q3 numbers before Friday?"
check("other windows appear in the prompt", Prompt.user(ow).contains("other open windows") && Prompt.user(ow).contains("Q3 numbers"))
check("no other-windows block when empty", !Prompt.user(PromptContext(prefix: "Hi")).contains("other open windows"))

// goal ideas
check("claude.ai is a chat", Goal.isChat(app: "com.google.Chrome", domain: "claude.ai", windowTitle: ""))
check("subdomain of chatgpt is a chat", Goal.isChat(app: "com.google.Chrome", domain: "www.chatgpt.com", windowTitle: ""))
check("plain site is not a chat", !Goal.isChat(app: "com.google.Chrome", domain: "example.com", windowTitle: ""))
check("Claude app is a chat", Goal.isChat(app: "com.anthropic.claudefordesktop", domain: nil, windowTitle: ""))
check("terminal with claude title is a chat", Goal.isChat(app: "com.apple.Terminal", domain: nil, windowTitle: "~/proj — claude"))
check("plain terminal is not", !Goal.isChat(app: "com.apple.Terminal", domain: nil, windowTitle: "zsh"))
let gp = Goal.parse("<goal>\nbuild a tool\n1. I want it to run fully offline on my Mac.\n2) It should work in Chrome and Slack too.\n- Success means suggestions appear in under half a second.\n4. extra", draft: "Please help me build")
check("goal parsed", gp.goal == "build a tool" || gp.goal == "<goal>", gp.goal)
check("three ideas parsed", gp.ideas.count == 3, "\(gp.ideas)")
check("idea text clean", gp.ideas.first == "I want it to run fully offline on my Mac")
check("ideas repeating the draft dropped", Goal.parse("GOAL: x\n1. Please help me build a thing", draft: "Please help me build a thing").ideas.isEmpty)
check("insertion adds a space", Goal.insertion("add details.", after: "Hi") == " add details." && Goal.insertion("add details.", after: "Hi ") == "add details.")
check("mid-sentence idea is lower-cased", Goal.insertion("Focus on speed.", after: "a Mac app that") == " focus on speed.")
check("after a finished sentence the case is kept", Goal.insertion("Focus on speed.", after: "Build it.") == " Focus on speed.")
do {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ghosty-known-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let v = VoiceStore(dir: dir)
    for t in ["I will see you all tommorow morning at the office", "Please ask Zorbleton about the budget for next quarter", "Zorbleton said yes to the plan we sent last week", "Zorbleton will join us today for the planning session", "Remember to meet tommorow at noon in the lobby please"] { _ = v.record(t, app: "t") }
    check("a typo you typed is not trusted", !v.knownWords.contains("tommorow"))
    check("a name you use repeatedly is trusted", v.knownWords.contains("zorbleton"))
}
do {
    let ctxText = "[Finder — Projects]\nTulip photos sorted for the spring newsletter.\n[Mail — Inbox]\nThe quarterly budget review moved to Thursday afternoon."
    let rel = Relevance.filter(ctxText, draft: "Thank you for your email. I wanted to follow up on the budget")
    check("related line kept", rel.contains("budget review"), rel)
    check("unrelated line dropped", !rel.contains("Tulip") && !rel.contains("Finder"), rel)
    check("nothing related gives empty context", Relevance.filter(ctxText, draft: "See you at lunch tomorrow").isEmpty)
}
do {
    let hits = Typo.scan(prefix: "I will recieve the package tommorow ")
    check("scan finds an earlier typo", hits.contains { $0.fix.word == "recieve" && $0.fix.replacement == "receive" && $0.range == NSRange(location: 7, length: 7) }, "\(hits.map { $0.fix.word })")
    check("scan skips the word just finished", !hits.contains { $0.fix.word == "tommorow" })
    check("scan leaves a clean sentence alone", Typo.scan(prefix: "I will receive the package tomorrow morning ").isEmpty)
}
check("unpunctuated finished sentence gets a period", Goal.insertion("I'm running it locally.", after: "My Python script keeps crashing when it reads a large CSV file") == ". I'm running it locally.")
check("trailing connective gets no period", Goal.insertion("Focus on speed.", after: "I am building a Mac app that") == " focus on speed.")
check("short or punctuated drafts get no period", Goal.insertion("Add details.", after: "Hi there") == " add details." && Goal.insertion("Add details.", after: "This is already a full sentence.") == " Add details.")
check("I and acronyms keep their case", Goal.insertion("I need it offline.", after: "an app that") == " I need it offline." && Goal.insertion("API calls stay local.", after: "an app where") == " API calls stay local.")
check("restated draft is stripped", Goal.stripRestatement("I want to build an app that tracks clicks", of: "I want to build an app that") == "tracks clicks")
check("unrelated idea untouched", Goal.stripRestatement("It must work offline.", of: "I want to build an app that") == "It must work offline.")
Goal.parse("", draft: "x").ideas.isEmpty ? check("empty output yields no ideas", true) : check("empty output yields no ideas", false)
let gprompt = Goal.prompt({ var c = PromptContext(prefix: "I want to build an app that"); c.screenText = "Claude: what platform?"; return c }(), model: model)
check("goal prompt carries draft, screen text and GOAL prefill", gprompt.prompt.contains("I want to build an app that") && gprompt.prompt.contains("what platform?") && gprompt.prompt.hasSuffix("GOAL:"))
let graw = LLM.generateSync(model: model, baseURL: base, prompt: gprompt.prompt, stops: gprompt.stops, numPredict: 150) ?? ""
let gres = Goal.parse(graw, draft: "I want to build an app that")
print("      goal live  -> \(gres.goal) | \(gres.ideas)")
let cl = Goal.prompt({ var c = PromptContext(prefix: "I need help writing a cover letter for a marketing manager job at a small startup."); c.language = Language.note(); return c }(), model: model)
let clr = Goal.parse(LLM.generateSync(model: model, baseURL: base, prompt: cl.prompt, stops: cl.stops, numPredict: 150) ?? "", draft: "I need help writing a cover letter for a marketing manager job at a small startup.")
print("      cover letter -> \(clr.goal) | \(clr.ideas)")
check("live model produced a goal and ideas", !gres.goal.isEmpty && gres.ideas.count >= 2, graw)

// Known limit: a 3B model anchored by an English prefix will not switch language on request.

var clip = PromptContext(prefix: "The invoice number is", language: Language.note())
clip.clipboard = "Invoice #48213 due 2027-01-05, total $912.40"
let clipOut = complete(clip) ?? ""
print("      clipboard  -> \(clipOut)")
check("clipboard context used", clipOut.contains("48213"))

var voice = PromptContext(prefix: "Ping me when it's ready", language: Language.note())
voice.voiceExamples = ["Ping me when it's ready, no rush at all!!", "Shoot me a ping once it's done, no stress!!"]
let voiceOut = complete(voice)
print("      voice      -> \(voiceOut ?? "nil")")
check("voice-conditioned completion returns text", voiceOut != nil)

for (word, syn) in [("happy", true), ("good", false)] {
    let p = Alternatives.prompt(word: word, before: "I was very ", after: " with the result.", synonyms: syn, model: model)
    let raw = LLM.generateSync(model: model, baseURL: base, prompt: p.prompt, stops: p.stops, numPredict: 60) ?? ""
    let opts = Alternatives.parse(raw, exclude: word)
    print("      \(syn ? "synonyms" : "alternatives") for \(word) -> \(opts)")
    check("\(syn ? "synonyms" : "alternatives") returns >= 3 options", opts.count >= 3, "\(opts)")
}

// MARK: finishing the word being typed
func finish(_ p: String, _ counts: [String: Int] = [:]) -> String? { WordCompletion.find(prefix: p, counts: counts)?.remainder }
check("finishes a long word", finish("the numbers are accur") == "ate", "\(finish("the numbers are accur") ?? "nil")")
check("finishes opportunity", finish("Thanks for the opport") == "unity")
check("keeps all caps", finish("this is ACCUR") == "ATE")
check("waits for three letters", finish("it is ac") == nil)
check("leaves a finished word alone", finish("see you at work") == nil)
check("leaves a common word alone", finish("this is the") == nil)
check("ignores addresses", finish("mail me@exam") == nil)
check("caret inside a word", WordCompletion.find(prefix: "the accur", suffix: "ate", counts: [:]) == nil)
check("your own words rank first", finish("I opened Ghos", ["ghosty": 4]) == "ty")
let accurFix = WordCompletion.find(prefix: "are accur", counts: [:])!
check("rejects a garbled model ending", accurFix.accept(model: "atly formatted.") == nil)
check("continues after a name it doesn't know", WordCompletion.find(prefix: "I spoke to Kowalski", counts: [:])?.accept(model: " yesterday") == " yesterday")
check("still refuses to skip an unfinished word", accurFix.accept(model: " numbers") == nil)
check("keeps a good model ending", accurFix.accept(model: "ate and complete") == "ate and complete")

// MARK: showing a suggestion while the model is still writing
var reader = StreamReader()
let wire = Data("{\"response\":\" caf\u{e9}\",\"done\":false}\n{\"response\":\" open\",\"done\":true}\n".utf8)
for byte in wire { reader.feed(Data([byte])) }
check("stream survives any split, even inside a letter", reader.text == " caf\u{e9} open" && reader.done, reader.text)

func sure(_ least: Double, _ words: [(String, Double?)]) -> StreamReader {
    var r = StreamReader(least: least)
    for (i, w) in words.enumerated() {
        var o: [String: Any] = ["response": w.0, "done": i == words.count - 1]
        if let p = w.1 { o["logprobs"] = [["token": w.0, "logprob": log(p)]] }
        r.feed(try! JSONSerialization.data(withJSONObject: o) + Data("\n".utf8))
    }
    return r
}
let guess: [(String, Double?)] = [(" send", 0.9), (" you", 0.8), (" the", 0.1), (" file", 0.9)]
check("ends before a word it is unsure of", sure(0.5, guess).text == " send you" && sure(0.5, guess).unsure, sure(0.5, guess).text)
check("keeps every word when asked to", sure(0, guess).text == " send you the file")
check("an unsure first word shows nothing", sure(0.5, [(" the", 0.1), (" file", 0.9)]).text == "")
check("a word in pieces is judged as one", sure(0.5, [(" un", 0.7), ("sure", 0.6), (" of", 0.9)]).text == "")
check("the last word is judged too", sure(0.5, [(" send", 0.9), (" it", 0.1)]).text == " send")
check("an older Ollama without probabilities still suggests", sure(0.5, [(" send", nil), (" it", nil)]).text == " send it")

let mineSaid = ["Please look for the blue bubble with a number", "Lunch was great"]
check("a copied phrase is cut and named", Copying.cut(" have the blue bubble with it", draft: "I", shown: mineSaid).text == " have " && Copying.cut(" have the blue bubble with it", draft: "I", shown: mineSaid).sources == [mineSaid[0]])
check("three words in common are fine", Copying.cut(" the blue bubble is", draft: "I like", shown: mineSaid).text == " the blue bubble is")
check("a sentence begun again may be finished", Copying.cut(" the blue bubble with a number", draft: "Now look for", shown: mineSaid).text == " the blue bubble with a number")
check("a copy that is just starting is held back", Copying.cut(" have the blue", draft: "I", shown: mineSaid, growing: true) == (" have ", []))
check("a copy that begins mid-word is caught", Copying.cut("ue bubble with a number", draft: "it was bl", shown: mineSaid).text == "")
var cp = LiveSuggestion(prefix: "I"); cp.shown = mineSaid
cp.update(raw: " look for the blue bub", finished: false)
check("copies never flash up", cp.remaining == "")
cp.update(raw: " look for the blue bubble", finished: true)
check("a pure copy leaves nothing but its source", cp.remaining == "" && cp.copied == [mineSaid[0]])
pc.leaveOut = ["See you at five."]
check("copied sentences can be left out", !Prompt.build(pc, model: "qwen2.5:3b").prompt.contains("See you at five."))

var ls = LiveSuggestion(prefix: "Thanks for")
ls.update(raw: " your", finished: false)
check("waits for a whole word", ls.remaining == "")
ls.update(raw: " your he", finished: false)
check("shows whole words only", ls.remaining == " your", ls.remaining)
ls.take(shown: " your", rest: "", typed: " your")
check("nothing left after taking it all", ls.remaining == "")
ls.update(raw: " your help today", finished: true)
check("new words follow the taken ones", ls.remaining == " help today", ls.remaining)
check("field check follows what was typed", ls.matches(field: "Hi. Thanks for your") && !ls.matches(field: "Thanks for"))

var sp = LiveSuggestion(prefix: "Thanks for")
sp.update(raw: " your he", finished: false)
sp.take(shown: " your", rest: "", typed: " your ")
sp.update(raw: " your help", finished: true)
check("no double space after an added one", sp.remaining == "help", sp.remaining)

var df = LiveSuggestion(prefix: "are accur", word: WordCompletion.find(prefix: "are accur", counts: [:]))
df.update(raw: "atly made ", finished: false)
check("garbled ending is rejected mid-stream", df.rejected)
var tk = LiveSuggestion(prefix: "I will")
tk.take(shown: " call", rest: "", typed: " call")
tk.update(raw: " send it", finished: true)
check("a different direction offers nothing", tk.remaining == "")
var nl = LiveSuggestion(prefix: "Best")
nl.update(raw: " regards\nSam", finished: false)
check("a line break ends the suggestion", nl.remaining == " regards", nl.remaining)

// Same prompt both ways: how long until the first words can be shown.
let sPrompt = Prompt.build(PromptContext(prefix: "Thanks for getting back to me so quickly. I wanted to", language: Language.note()), model: model)
_ = LLM.generateSync(model: model, baseURL: base, prompt: sPrompt.prompt, stops: sPrompt.stops, numPredict: 22)
var firsts: [Double] = [], fulls: [Double] = []
for _ in 0..<5 {
    let t0 = Date(), sem = DispatchSemaphore(value: 0)
    var l = LiveSuggestion(prefix: "Thanks for getting back to me so quickly. I wanted to"), first: Double?
    _ = LLM.stream(model: model, baseURL: base, prompt: sPrompt.prompt, stops: sPrompt.stops, numPredict: 22, temperature: 0, timeout: 60) { raw, fin in
        l.update(raw: raw, finished: fin)
        if first == nil, !l.remaining.isEmpty { first = Date().timeIntervalSince(t0) * 1000 }
        if fin { fulls.append(Date().timeIntervalSince(t0) * 1000); sem.signal() }
    }
    _ = sem.wait(timeout: .now() + 60)
    if let f = first { firsts.append(f) }
}
print("      first words after \(firsts.map { Int($0) }) ms, whole suggestion after \(fulls.map { Int($0) }) ms")
check("words appear before the suggestion is finished", firsts.count == 5 && fulls.count == 5 && firsts.sorted()[2] < fulls.sorted()[2])

// MARK: old context expires
let freshDir = tmp.appendingPathComponent("fresh")
try! FileManager.default.createDirectory(at: freshDir, withIntermediateDirectories: true)
let fresh = VoiceStore(dir: freshDir)
func saved(_ t: String, daysAgo: Double) -> VoiceEntry { VoiceEntry(id: UUID(), date: Date().addingTimeInterval(-daysAgo * 86400), app: "x", text: t) }
_ = fresh.merge([saved("The invoice for Zanzibar needs review", daysAgo: 20), saved("Please review the quarterly invoice today", daysAgo: 1),
                 saved("Lunch on the patio sounds lovely", daysAgo: 0)])
let ex7 = fresh.examples(for: "Can you review the invoice", count: 5)
check("only recent, related sentences are shown", ex7 == ["Please review the quarterly invoice today"], "\(ex7)")
check("a longer memory brings older ones back", fresh.examples(for: "Can you review the invoice", count: 5, maxAgeDays: 60).count == 2)

check("latest sentences come oldest first and skip old ones", fresh.latest(5, before: "") == ["Please review the quarterly invoice today", "Lunch on the patio sounds lovely"], "\(fresh.latest(5, before: ""))")
check("a sentence already in the draft is left out", fresh.latest(5, before: "Lunch on the patio sounds lovely. And").count == 1)

// MARK: menu bar counter
check("small counts are exact", WordCount.short(0) == "0" && WordCount.short(9999) == "9999")
check("large counts are shortened", WordCount.short(12_345) == "12k" && WordCount.short(1_250_000) == "1.2M")

// MARK: busy Mac and health
var load = LoadGate()
check("calm Mac is not busy", !load.update(load: 4, cores: 10))
load.answered(after: 0.1); load.answered(after: 0.2)
check("a loaded Mac still suggests while the model is quick", !load.update(load: 700, cores: 10))
load.answered(after: 6)
check("one slow answer is not enough", !load.update(load: 700, cores: 10))
load.answered(after: 6)
check("loaded with a slow model is busy", load.update(load: 700, cores: 10))
check("a calm Mac is never busy", !load.update(load: 9, cores: 10))
check("the model gets another try", !load.update(load: 700, cores: 10, at: Date().addingTimeInterval(60)))
func health(permitted: Bool = true, busy: Bool = false, reachable: Bool = true, missing: String? = nil, unreadable: String? = nil) -> Health {
    Health.of(enabled: true, permitted: permitted, busy: busy, modelReachable: reachable, missingModel: missing, unreadableApp: unreadable)
}
check("healthy reads as ready", health() == .ready)
check("permission comes before everything", health(permitted: false, busy: true, reachable: false) == .noPermission)
check("busy explains a slow model", health(busy: true, reachable: false) == .busy)
check("missing model is named", health(missing: "m:1").message.contains("m:1"))
check("unreadable box keeps the normal icon", health(unreadable: "Chrome").symbol == health().symbol)

check("a busy Mac keeps the bubble", health(busy: true).showsMascot && !health(permitted: false).showsMascot)

// MARK: where the suggestion goes
let box = CGRect(x: 100, y: 100, width: 400, height: 200)
let at = CGRect(x: 200, y: 120, width: 8, height: 16)
check("draws after the caret when there is room", Placement.fitsInline(caret: at, field: box, width: 80, estimated: false))
check("goes below when it would run past the field", !Placement.fitsInline(caret: at, field: box, width: 320, estimated: false))
check("goes below when the caret is a guess", !Placement.fitsInline(caret: at, field: box, width: 80, estimated: true))
check("goes below when the app reports a whole line", !Placement.fitsInline(caret: CGRect(x: 100, y: 120, width: 300, height: 16), field: box, width: 40, estimated: false))
check("goes below when the caret is outside the field", !Placement.fitsInline(caret: CGRect(x: 900, y: 120, width: 8, height: 16), field: box, width: 40, estimated: false))

// MARK: text read from the screen
let seenLines = ["Inbox", "Can you send the report by Friday?", "Can you send the report by Friday?", "I will send the report"]
let cleaned = ScreenLines.clean(seenLines, draft: "I will send the report")
check("screen text keeps sentences, drops the draft and repeats", cleaned == "Can you send the report by Friday?", cleaned)
check("screen text keeps the lines nearest the caret", ScreenLines.clean(["one two three far", "four five six near"], draft: "", maxChars: 20) == "four five six near")

// MARK: retyping something on screen
let page = ["Inbox", "The quarterly budget review moved to Thursday, because Priya's team needs more time. Please bring printed copies.",
            "of the people in the room", "of the money in the bank"]
func copy(_ d: String, _ b: [String] = page, _ n: Int = 12) -> String? { ScreenCopy.continuation(of: d, in: b, maxWords: n) }
check("retyping goes on with the words on screen", copy("The quarterly ") == "budget review moved to Thursday, because Priya's team needs more time.", "\(copy("The quarterly ") ?? "nil")")
check("a half-typed word is finished from the screen", copy("notes: the quarterly bud") == "get review moved to Thursday, because Priya's team needs more time.")
check("a finished word without a space goes on", copy("quarterly budget review", page, 2) == " moved to" || copy("quarterly budget review", page, 2) == " moved", "\(copy("quarterly budget review", page, 2) ?? "nil")")
check("case and quote style don't matter", copy("BECAUSE PRIYA’S team ") == "needs more time.")
check("typed punctuation is not repeated", copy("moved to Thursday, ")?.hasPrefix("because Priya's") == true)
check("a left-out comma is skipped", copy("moved to Thursday ")?.hasPrefix("because Priya's") == true)
check("stops at the end of the sentence", copy("needs more ") == "time.")
check("goes on into the next sentence once there", copy("needs more time. ") == "Please bring printed copies.")
check("common words alone are not a match", copy("of the ") == nil && copy("in the ") == nil)
check("two ways to go on means no guess", copy("I spoke of the ", ["one of the people", "I spoke of the money", "I spoke of the people"]) == nil)
check("unrelated text gets nothing", copy("Dear Sam, thanks for ") == nil && copy("") == nil)
check("a new line starts afresh", copy("The quarterly budget\n") == nil)
check("the end of the text offers nothing", copy("bring printed copies. ") == nil)
check("length setting limits it", copy("The quarterly ", page, 3) == "budget review moved")
func ln(_ t: String, _ x: CGFloat, _ y: CGFloat) -> SeenLine { SeenLine(text: t, rect: CGRect(x: x, y: y, width: 300, height: 16)) }
let twoColumns = [ln("The quarterly budget", 10, 100), ln("Unrelated sidebar text", 500, 101), ln("review moved to Thursday", 10, 120), ln("Far below", 10, 300)]
check("wrapped lines join, columns stay apart", SeenText.paragraphs(twoColumns) == ["The quarterly budget review moved to Thursday", "Unrelated sidebar text", "Far below"], "\(SeenText.paragraphs(twoColumns))")
check("the draft's own box is left out", SeenText.outside(CGRect(x: 0, y: 90, width: 400, height: 60), twoColumns).map { $0.text } == ["Unrelated sidebar text", "Far below"])
var look = LookTiming()
let t0 = Date()
check("looks when typing starts", look.key(at: t0))
check("not again on the next keys", !look.key(at: t0 + 1) && !look.key(at: t0 + 5))
check("looks after a pause", look.key(at: t0 + 16))
look.screenMoved()
check("looks after scrolling or switching", look.key(at: t0 + 19) && !look.key(at: t0 + 20))
check("looks now and then during long typing", !look.key(at: t0 + 28) && !look.key(at: t0 + 36) && look.key(at: t0 + 40))
let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
let formField = CGRect(x: 500, y: 400, width: 220, height: 28)
let formCaret = CGRect(x: 510, y: 404, width: 2, height: 16)
let crop = SeenText.neighborhood(caret: formCaret, field: formField, limit: display)
check("the crop covers the field", crop.contains(CGPoint(x: formField.midX, y: formField.midY)))
check("the crop starts above the field", crop.minY < formField.minY)
check("the crop is a slice of the display", crop.width < display.width && crop.height < display.height && display.intersection(crop) == crop)
let local = SeenText.localCrop(CGRect(x: 2000, y: 80, width: 300, height: 180), display: CGRect(x: 1920, y: 0, width: 1440, height: 900))
check("crop origin is the display's top-left", local == CGRect(x: 80, y: 80, width: 300, height: 180))
check("a sliver is not a crop", SeenText.neighborhood(caret: .zero, field: CGRect(x: 0, y: 0, width: 10, height: 10), limit: CGRect(x: 0, y: 0, width: 30, height: 30)).isNull)
check("the crop is tall enough to cover the label above the field", formField.minY - crop.minY > 300)
check("a short suggestion is typed", !Insertion.usesPaste("North Yard"))
check("a long suggestion is pasted", Insertion.usesPaste(String(repeating: "a", count: 41)) && Insertion.usesPaste("line one\nline two"))

// The same questions with and without the screen's text: the answers are only on the screen.
let facts = "Can you confirm the plumber is coming on Wednesday at 3pm?\nThe invoice total for the Riverside project is $4,250.\nThe flight to Denver departs from gate B12."
for (draft, want) in [("Yes, the plumber is coming on", "wednesday"), ("The invoice total for the project is", "4,250"), ("Our flight to Denver leaves from gate", "b12")] {
    var pc = PromptContext(prefix: draft); pc.language = Language.note()
    pc.screenText = Relevance.filter(facts, draft: draft, maxChars: 500)
    let p = Prompt.build(pc, model: model)
    let raw = LLM.generateSync(model: model, baseURL: base, prompt: p.prompt, stops: p.stops, numPredict: 12) ?? ""
    check("the model uses the screen: \(want)", raw.lowercased().contains(want), raw)
}

// MARK: which keys the tap holds back
func tapKey(next: Bool = false, escape: Bool = false, digit: Int? = nil, chars: String? = nil, global: Bool = false) -> KeyGate.Key {
    var k = KeyGate.Key(); k.next = next; k.escape = escape; k.digit = digit; k.chars = chars; k.global = global; return k
}
let gate = KeyGate()
func armGate(suggestion: Bool = true, expected: String = "", choices: Int = 0, marks: Bool = false, tabBlocked: Bool = false) {
    gate.arm(suggestion: suggestion, expected: expected, choices: choices, marks: marks, tabBlocked: tabBlocked, seen: gate.sequence)
}
check("nothing on screen holds nothing", !gate.take(tapKey(next: true), isTab: true) && !gate.take(tapKey(digit: 0, chars: "1"), isTab: false))
armGate(expected: "ate")
check("accept key held while suggesting", gate.take(tapKey(next: true), isTab: true))
armGate(expected: "ate")
check("typing along keeps the suggestion", !gate.take(tapKey(chars: "a"), isTab: false) && gate.take(tapKey(next: true), isTab: true))
armGate(expected: "ate")
check("typing something else drops it", !gate.take(tapKey(chars: "x"), isTab: false) && !gate.take(tapKey(next: true), isTab: true))
armGate(tabBlocked: true)
check("tab left alone where switched off", !gate.take(tapKey(next: true), isTab: true))
armGate(suggestion: false, choices: 3)
check("digit picks from a list", gate.take(tapKey(digit: 1, chars: "2"), isTab: false))
armGate(suggestion: false, choices: 3)
check("digit beyond the list is typed", !gate.take(tapKey(digit: 7, chars: "8"), isTab: false))
let before = gate.sequence
_ = gate.take(tapKey(chars: "q"), isTab: false)
gate.arm(suggestion: true, expected: "", choices: 0, marks: false, tabBlocked: false, seen: before)
check("stale screen state does not hold keys", !gate.take(tapKey(next: true), isTab: true))

print("\n\(passed) passed, \(failed) failed")
try? FileManager.default.removeItem(at: tmp)
exit(failed == 0 ? 0 : 1)
