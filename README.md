# Ghost Writer

Free, local, system-wide AI autocomplete for macOS. Type in any app and a grey
suggestion appears after your caret. **Tab** takes the next word, the **`** key takes the whole suggestion, **Esc** dismisses. Longer words are finished as you type them. Keep typing the suggested letters and the rest of the suggestion stays on screen. Nothing
leaves your Mac: completions come from a local Ollama model.

## Privacy

- Suggestions come from Ollama on `localhost`. If you point the Ollama URL at another computer, your text is sent there.
- What it learns from your writing is kept in `~/Library/Application Support/Ghosty/`, readable only by your account but **not encrypted**.
- Password fields are never read. Clipboard context is off until you turn it on.
- **Read the screen** is on by default but does nothing until you allow Screen Recording. It takes a picture of the screen when you start typing after a pause, scroll or switch apps, reads the text on this Mac, and throws the picture away. The text is kept in memory for two minutes. Turn it off under Context.
- "Use text from my other open windows" is on by default; turn it off under Context.

## Install

You need a Mac with macOS 14 or newer (Ollama requires it; Ghost Writer itself is built for macOS 13 and up) and about 2 GB of free space for the AI model.

1. **Install the AI.** Download [Ollama](https://ollama.com/download), open it once, then run this in Terminal:
   ```bash
   ollama pull qwen2.5:3b
   ```
2. **Download Ghost Writer.** Get the `.zip` from the [latest release](https://github.com/samuelsanchez175-oss/ghost-writer-app/releases/latest), unzip it, and drag **Ghost Writer** into your Applications folder.
3. **Open it the first time.** The app is not notarized by Apple, so macOS blocks the first launch. Try to open it once and close the warning. Then go to **System Settings > Privacy & Security**, scroll down, and click **Open Anyway**. You only do this once per version. [Apple explains the warning here](https://support.apple.com/en-us/102445).
4. **Give it permission.** Turn on Ghost Writer under **Privacy & Security > Accessibility**, and under **Input Monitoring** if macOS asks. Then quit and reopen the app.
5. **Start typing.** Look for the blue speech bubble in the menu bar. Type in any app, and press **Tab** to take the next word.

No suggestions? Check that Ollama is running and that step 1 finished. Without a model, Ghost Writer can't suggest sentences.

## Build it yourself

Needs the Xcode command line tools (`xcode-select --install`).

```bash
./build.sh
open "Ghost Writer.app"
```

1. Approve **Accessibility** when prompted (System Settings > Privacy & Security).
   Also add Ghost Writer under **Input Monitoring** if macOS asks. Relaunch afterwards.
2. Make sure Ollama is running with a model pulled (`ollama pull qwen2.5:3b`).
3. Look for the blue speech bubble in the menu bar; the number beside it is how many words you have accepted. Click it to pause, or choose "Disable in <app>" to turn Ghost Writer off for the app you were just using. Manage the list under "Disabled apps".

## Settings

Open the menu bar icon and choose Settings… for model, Ollama URL, delay, suggestion length, creativity, the tab hint, launch at login, and the disabled-app list.

## Settings (environment variables, override the window)

- `GHOSTY_MODEL` model name (default `qwen2.5:3b`)
- `GHOSTY_URL` Ollama URL (default `http://localhost:11434`)

Example: `GHOSTY_MODEL=qwen2.5:7b open --env GHOSTY_MODEL=qwen2.5:7b "Ghost Writer.app"`

## Known limits

- Ghost text needs the app to expose caret bounds through Accessibility. Native
  Cocoa fields (Notes, Mail, Messages, TextEdit) work well. Some Electron and
  web apps expose less; suggestions won't show there.
- Never completes in password fields.

## Features

- Retype a sentence that is on your screen and the rest of it is offered word for word. This is text matching, so it works without the model.
- Opens Ollama by itself (once per launch) when it isn't running.
- Inline completions, mid-line completions (text after the caret), Tab = next word, ` = whole (configurable), word completion, Esc dismisses.
- Autocorrect for the word you are typing, `:emoji` shortcodes, word alternatives (⌃⌥Space), synonyms for selected text.
- Writing instructions (global and per app / per site), screen-aware context (via Accessibility), optional clipboard awareness.
- Predictions follow your latest saved sentences. Under Personalization, choose a style (your own, casual, developer jargon, professional) and how readily to suggest.
- Learns your voice from accepted completions (stored locally), strength slider, encrypted folder sync between Macs.
- Settings window with model picker/downloader, tabs for General / Writing / Apps / Sync.

## Tests

`./test.sh` runs the engine self-test (needs Ollama running). `./build.sh --install` builds and installs to /Applications.

## Settings window (sidebar)

Setup (permission and model status) · General (login item, menu bar icon, floating accessory button, model, length presets, default on/off) · Context · Personalization (record writing, typing history viewer, personalize slider, custom instructions) · Emoji (emoticons, skin tone, gender, neutral variant) · Shortcuts (rebindable next-word / full / force-activate / per-app toggle / global toggle / alternatives; trailing space; trailing punctuation; Escape behaviour) · Battery (on-demand only, smaller model, shorter completions) · App Settings (per app and per site overrides, compatibility paste mode, per-app instructions) · Labs (alternatives, synonyms, encrypted folder sync) · Statistics (chart by day/week/month; words, completions, minutes saved) · About.

`"Ghost Writer" --snapshot <dir>` renders each settings page to PNG for visual checks.
