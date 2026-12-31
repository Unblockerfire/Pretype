# Pretype Personal

This fork of [Pretype](https://github.com/nikiomori/Pretype) is a macOS menu-bar autocorrect app for Apple Silicon on macOS 26 or later.

## Install and use

1. Unzip **Pretype Personal.app**, move it to Applications and open it.
2. In the menu-bar menu, choose **Grant Accessibility…**. Enable Pretype Personal under Privacy & Security → Accessibility. macOS 27 calls this pane Device Control and Data Access.
3. Type in an editable text field. Space and supported punctuation trigger corrections. Aggressive is the default. Common contractions such as “I’m” and “you’re” take priority over general English dictionary suggestions. Acronyms, kept spellings, and established slang stay intact.
4. Press **Option+A** to proofread the selection or the paragraph around the caret. The shortcut is selectable in Settings. A brief notice shows progress, the result, or why the edit could not run. The menu’s Proofread action offers the same edit if the shortcut is unavailable. Choose **Off** if you use Option+A for a keyboard-layout character.
5. Press **Command+Z** immediately after an edit to restore the exact text. Undoing a single autocorrection also remembers the original spelling. You can add or remove words in **Dictionary & Apps**. The menu can remember a recently corrected word without editing the current field.

Autocomplete is off by default. When enabled, it offers a dictionary word at the caret and uses Tab to accept it.

## Inference

Local and cloud model use start off. The spell checker, common-typo repairs and basic proofreading are available without a model. A model can help with uncertain spellings or proofreading. Set the source and model independently for each task.

- **Local.** Settings shows supported models, a download-size estimate and an estimated working memory range. Click **Download**, then choose the downloaded model for either task. The smallest option is about 288 MB. Model files use Pretype's Hugging Face cache. Removing a model removes its weights from that shared cache. An idle local model is released after about a minute.
- **Cloud.** Enable the cloud switch explicitly, choose a provider, then enter a model ID for each task you want hosted. Enter the provider's API base URL, such as an OmniRoute OpenAI-compatible endpoint ending in `/v1`. API keys are stored in macOS Keychain. Remote endpoints use HTTPS. The client also accepts HTTP on loopback and declines redirects. Uncertain spelling calls wait for a pause and send the word, possible spellings and up to five preceding tokens. Proofreading sends only the passage. Disable cloud inference to stop new cloud requests.
- Model failures leave autocorrect available. Manual proofreading uses the local rules if the configured model is unavailable or proposes a change outside the proofreading guard.

## Field compatibility

The app skips macOS Secure Input, accessible secure fields, credential labels, password managers, terminals, and known code editors. It checks for common credentials in text before submitting an inference request. The OS and target app must expose security metadata for custom password fields. Avoid enabling cloud processing for apps that handle secrets in ordinary text boxes. A field with inadequate Accessibility support is skipped.

Correction requires a reliable text value, UTF-16 selection offsets and a writable selection. Native text fields and web editors expose these interfaces differently. Chromium block editors can expose separate text and selection offsets. Pretype checks and translates those offsets before selecting a paragraph. Browser compatibility varies with the site and control. Rich editors, remote desktops, terminal-like editors and custom canvases may be skipped. Proofreading supports a selection or paragraph up to 1,800 UTF-16 units. The automatic spelling dictionary is English. The default punctuation triggers are comma, period, semicolon, question mark and exclamation mark on a US-style keyboard. Period has a short delay to recognize continued domains. Some domains and code entered into ordinary prose fields can resemble misspellings, so exclude apps where that matters.

The app rechecks focus, text, selection and recent input before applying edits. It won't apply a late model result to text that changed while the request was in flight. The app's immediate undo is available until the next edit, click or focus change. Host undo integration varies.

## Upstream inspection

- `KeyTap` owns a filtering CGEvent tap. Upstream `SuggestionController` and `FocusTracker` use Accessibility to discover the field, track changes, and check geometry. `TextInjector` posts tagged Unicode events.
- Upstream `CorrectionController` shows a pill. Its auto-apply branch was gated on a typed trailing space, a caret rectangle, and `SpellChecker.isSure`. That function usually requires an observed preferred word and a narrow one-edit shape. The personal path checks typed boundaries without requiring caret geometry and ranks local dictionary suggestions using weighted keyboard edits.
- `ModelCatalog`, `ModelStorage`, `ModelResidency`, and `MLXEngine` handle Hugging Face snapshots, cache inspection, model loading, and MLX generation. The personal entry point uses explicit downloads and offline-only local model loading. It bypasses the upstream launch-time model upkeep.
- `APIProvider`, `APIClient` and `APIKeychain` supply hosted presets, OpenAI-compatible and Anthropic requests, and Keychain storage. The personal app uses these from a separate settings domain and Keychain account namespace.
- The fork reuses existing low-level input, spelling, overlay, model and HTTP code. The personal entry point starts only the lightweight menu, typing path and requested inference.

## Build locally

Use Xcode with the Metal Toolchain installed. Run `Scripts/make-app.sh` to build and sign `build/Pretype Personal.app`. For an incremental development bundle, set `PRETYPE_CONFIGURATION=Debug`. This is a local build, with no updater or notarization required by the build script.

The focused regression tests are in `Tests/PretypeTests/PersonalTests.swift`. Run them using the Pretype scheme with `-only-testing:PretypeTests/PersonalTests`. A native text-view fixture exercised the nine listed typo repairs, punctuation, repeated mistakes, single-correction undo and remembering a spelling, plus selected-text and paragraph proofreading. A later regression check exercised contractions, the reported “nwe” case, proofreading in a multiline Chromium composer, and an unsent ChatGPT browser draft with models off. The Codex desktop composer and live provider/model operation still need hands-on acceptance.
