# Ghost Writer

Free, local, system-wide AI autocomplete for macOS. Type in any app and a grey
suggestion appears after your caret. **Tab** takes the next word, the **`** key takes the whole suggestion, **Esc** dismisses. Longer words are finished as you type them. Keep typing the suggested letters and the rest of the suggestion stays on screen. Nothing
leaves your Mac: completions come from a model Ghost Writer runs on this Mac.

## Privacy

- Suggestions come from Ghost Writer's own model server on this Mac. If you point the model server at another computer, your text is sent there.
- Sentences it learns stay in `~/Library/Application Support/Ghosty/voice.json`, readable only by your account. Short answers from form fields are encrypted in `facts.json`.
- Password fields are never read. Clipboard context is off until you turn it on.
- **Read the screen** is on by default but does nothing until you allow Screen Recording. It reads the text around the field when it is about to suggest, and takes a wider picture when you start typing after a pause, scroll or switch apps. Pictures are thrown away. The text is kept in memory for two minutes. Turn it off under Context.
- "Use text from my other open windows" is on by default; turn it off under Context.

## Install

A Mac with macOS 14 or newer, and about 3 GB free. The download is the app. The first launch fetches the model.

1. Download the zip from the [latest release](https://github.com/samuelsanchez175-oss/ghost-writer-app/releases/latest), unzip it, and drag **Ghost Writer** into your Applications folder.
2. The app is not notarized by Apple, so macOS blocks the first launch. Open it once and close the warning. Then go to **System Settings > Privacy & Security**, scroll down, and click **Open Anyway**. You only do this once per version. [Apple explains the warning here](https://support.apple.com/en-us/102445).
3. Turn on Ghost Writer under **Privacy & Security > Accessibility**, and under **Input Monitoring** if macOS asks. Quit and reopen the app.
4. The first launch downloads Qwen 3 4B (about 2.5 GB) into Ghost Writer's own folder. The model runner is already inside the app. Pick another model in Settings.
5. Look for the blue speech bubble in the menu bar. Type in any app, and press **Tab** to take the next word.

No suggestions yet? Give the model download a minute, then open Ghost Writer again. Settings shows whether the model is ready.

## Run

```bash
./build.sh
open "Ghost Writer.app"
```

1. Approve **Accessibility** when prompted (System Settings > Privacy & Security).
   Also add Ghost Writer under **Input Monitoring** if macOS asks. Relaunch afterwards.
2. The first launch downloads Qwen 3 4B (about 2.5 GB) into Ghost Writer's own folder. Pick another model in Settings. Gemma 4 26B and Qwen 3 30B need more memory than a 16 GB Mac has.
3. Look for the blue speech bubble in the menu bar; the number beside it is how many words you have accepted. Click it to pause, or choose "Disable in <app>" to turn Ghost Writer off for the app you were just using. Manage the list under "Disabled apps".

## Settings

Open the menu bar icon and choose Settings… for the model, delay, suggestion length, creativity, the tab hint, launch at login, and the disabled-app list.

## Settings (environment variables, override the window)

- `GHOSTY_MODEL` model tag (default `qwen3:4b-instruct` on a Mac with 16 GB or more, `gemma3:1b` otherwise)
- `GHOSTY_URL` model server (default `http://127.0.0.1:11435`, which Ghost Writer starts itself)

Example: `GHOSTY_MODEL=qwen3:8b open --env GHOSTY_MODEL=qwen3:8b "Ghost Writer.app"`

## Known limits

- Ghost text needs the app to expose caret bounds through Accessibility. Native
  Cocoa fields (Notes, Mail, Messages, TextEdit) work well. Some Electron and
  web apps expose less; suggestions won't show there.
- Never completes in password fields.

## Features

- Retype a sentence that is on your screen and the rest of it is offered word for word. This is text matching, so it works without the model.
- Runs its own model server, and downloads the model you pick. The list matches the models Cotypist offers, including the three largest.
- The last completion is reused for 8 seconds when you are still in the same field and the short text beside it has not changed.
- 1Password and Bitwarden stay off until you turn them on. Terminal and chat apps stay on.
- Inline completions, mid-line completions (text after the caret), Tab = next word, ` = whole (configurable), word completion, Esc dismisses.
- Autocorrect for the word you are typing, `:emoji` shortcodes, word alternatives (⌃⌥Space), synonyms for selected text.
- Writing instructions (global and per app / per site), screen-aware context (via Accessibility), optional clipboard awareness.
- Paste a résumé under Context. In a short field labeled Institution, School, Employer, or a similar fact, Ghost Writer uses the field's name and the short text beside the box, and suggests the matching line from the résumé.
- A short answer you finish in a field is saved with the app, the window, and the text beside it, and offered the next time a field asks for the same kind of fact. The focused field, including a long message, is filled from its name and the text around the caret. That read finishes before the suggestion is shown.
- Predictions follow your latest saved sentences. Under Personalization, choose a style (your own, casual, developer jargon, professional) and how readily to suggest.
- Learns your voice from accepted completions (stored locally), strength slider, encrypted folder sync between Macs.
- Settings window with model picker/downloader, tabs for General / Writing / Apps / Sync.

## Tests

`./test.sh` runs the engine self-test (live checks need a model server on `GHOSTY_URL`, default `http://localhost:11434`). `./build.sh --install` builds and installs to /Applications. The build copies the model runner out of Ollama.app when that app is on the Mac.

## Settings window (sidebar)

Setup (permission and model status) · General (login item, menu bar icon, floating accessory button, model, length presets, default on/off) · Context · Personalization (record writing, typing history viewer, personalize slider, custom instructions) · Emoji (emoticons, skin tone, gender, neutral variant) · Shortcuts (rebindable next-word / full / force-activate / per-app toggle / global toggle / alternatives; trailing space; trailing punctuation; Escape behaviour) · Battery (on-demand only, smaller model, shorter completions) · App Settings (per app and per site overrides, compatibility paste mode, per-app instructions) · Labs (alternatives, synonyms, encrypted folder sync) · Statistics (chart by day/week/month; words, completions, minutes saved) · About.

`"Ghost Writer" --snapshot <dir>` renders each settings page to PNG for visual checks.
