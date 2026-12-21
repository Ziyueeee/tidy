# Tidy

Native macOS 14+ menu-bar writing assistant. SwiftUI settings, AppKit panels, Carbon hotkeys, Accessibility text editing, URLSession and the login Keychain. No external dependencies. Built on Apple silicon with Swift 6.1.2 and the macOS 15.5 SDK.

## Run

Build from source on macOS with Xcode Command Line Tools installed.

```sh
./build.sh test
open Tidy.app
```

Quit the previous instance before rebuilding. The script signs locally with an ad hoc identity. A rebuild or moving the app may require removing and adding Tidy again under Accessibility. Set SIGN_IDENTITY to a local signing identity for a stable signature. This build is for local use and has not been notarized.

1. Open Tidy in the menu bar → Settings → General → Open System Settings. Enable Tidy in Privacy & Security → Accessibility. Relaunch if needed.
2. In Models, enter an API key in the secure field and choose the provider's exact model ID. Test Connection sends a small inference request. Click Save before leaving the page. Use an HTTPS base URL such as https://api.openai.com/v1. For a running local Ollama server add a model with http://localhost:11434/v1 and an installed model ID. The app appends /chat/completions. Changing the base URL clears the draft key and requires a new key if the server uses one.
3. In Actions, edit the prompt directly, select the model, choose a shortcut and try the Playground. Actions save automatically. General selects the first action in the menu and edits its own shortcut and output mode. Click the pencil or Record shortcut in General or Actions, then press the combination. Esc cancels. Delete clears the shortcut. Use Command, Control or Option with a key, or a function key. Tidy suspends its global actions while recording in the settings window. Shortcuts use physical US keyboard positions. The default is ⌘⇧E. Change it if it overlaps an app command. Exclusive Carbon registration detects global registrations, but cannot enumerate every app-specific command.
4. Select text in the editor and trigger the action. Escape during processing or preview cancels when available. The panel also has Cancel. Preview can copy results manually. Undo is available in the completion panel and menu. Tidy never sends Return or submits a message. In Slack, Tidy uses the native Edit → Paste command on a verified text area. Other editors use AXSelectedText.

## Optional writing context

Open Settings → Memory → Connect. Tidy registers a native client and uses the system browser for a read-only OAuth grant with PKCE and offline refresh. Auth tokens are kept in the login Keychain. Disconnect removes local credentials and turns off Personal Style and Memory. Revoke access separately in HipoHipo if needed.

All three switches are off by default. In Memory, enable Personal style and click **更新个人风格** to refresh. This is the only way to run the style query. The default action’s model receives the default prompt and multiple deduplicated style samples in one bounded request (estimated input data up to 4,096 tokens including evidence up to 900, output limit 200). Tidy asks for stable habits missing from that prompt and caches only a compact summary in local preferences. A failed or empty update keeps the previous summary. Disable Personal style to stop using it. Disconnect or reset clears it. Action prompts always take precedence.

Memory uses local cues such as names, project vocabulary and prior decisions. It sends at most the first 240 characters of the draft to HipoHipo document and personal memory search, independently of the style switch. Routine greetings use the prompt alone. Other messages can reuse cached style without a search. Tidy deduplicates results and ranks shared terms and source order. Local heuristics can miss synonyms or misclassify names. Estimated extra context including saved style and reference formatting is capped at 300–500 tokens for ordinary messages and 600–800 for complex topics. Actual tokenizer counts vary by model. There is no model call to classify drafts.

Screen Context works independently of HipoHipo. At action time, Tidy looks for text around the verified selection, then visible static text immediately above the editor. With screen recording permission, a single-window crop can be recognized using local Vision OCR if neither yields useful text. This is a best-effort spatial heuristic. Nearby text may include other people's messages or sensitive content. Disable it before working with private material. No screenshot is saved or sent. Nearby text goes only to the action model and is excluded from HipoHipo queries. No screen reading in Playground, connection tests or the Slack sample check.

Up to five nearby fragments share an estimated 180-token allowance within the combined budget. Short questions can receive up to 230 estimated extra tokens including reference instructions. Simple acknowledgments skip context. Memory shows the estimated extra cost and full input and output counts if reported by the model. The estimates exclude the base prompt and selected draft.

The configured action model receives selected context, including when a local model is selected. Searches may consume Recall. Tidy never writes memories or requests Slack history from an API. General → Check Slack uses your default action. Models → Test Connection does not use memory.

If search fails, writing can continue with partial context or the prompt alone. Check Memory for the latest status. The app does not persist retrieved snippets. The model is instructed to use them only for tone, terminology and understanding the draft. Review sensitive messages before sending.

## Safety and limits

The model receives the prompt, selected text and any enabled context described above. Provider usage may cost money. The local safety check compares process, accessibility element, window title when exposed, UTF-16 range, selection and full editor value. A failed check or unavailable write falls back to preview. If the editor exposes no readable selection, Tidy shows a hint. Secure fields marked by the host are excluded. The app relies on accurate Accessibility metadata. The check and AX write are separate system calls. Tidy checks the editor value after a write, allowing up to two seconds of scheduled delays for Electron updates. After dispatch, an unconfirmed edit shows a six-second Check the draft notice with Copy Result. It never reopens the comparison or repeats the write. The check verifies local text, not server-side draft persistence. General shows the last status in memory.

Slack edits temporarily put the result on the general clipboard with a transient marker. Clipboard managers may still see it. Tidy snapshots readable types up to 8 MB, rejects marked concealed or transient data, and restores the snapshot after 450 ms only if the change count is unchanged. Clipboard access is not atomic. Copy in preview intentionally replaces clipboard contents. Undo uses the last in-memory snapshot, including editor contents. It requires the exact replacement selection or a verified caret immediately after it, and otherwise offers the original for copying. Quit to discard that snapshot. No history is saved. Privacy → Reset removes configured models, actions and their keys. Model keys are stored in Keychain. Non-secret settings are in UserDefaults.

To test single-line Slack replacement in an unsent self-DM draft, use General → Check Slack. The check activates Slack and requires the entire selected draft to equal the displayed sample. It shares the normal pipeline after invocation. Slack uses Electron and may expose incomplete or read-only Accessibility attributes. Tidy requests manual accessibility in Slack. The Slack menu lookup supports English and Chinese. Unsupported editors, unverified selections or unsupported clipboard contents can trigger preview instead. Rich formatting, mentions and browser editors are best effort. Writing history is not included.

## Verification

Use `./Tests/run.sh` in a logged-in macOS session to run the pipeline checks and isolated pasteboard tests without replacing the app or disturbing its current Accessibility approval. The pasteboard tests use a private named board.

`./build.sh test` runs deterministic request, validation, cancellation and stale-target checks. The following optional integration test uses a real AppKit text view and a loopback HTTP fixture. It does not edit another app. Start the server in one terminal and stop with Control-C after testing.

```sh
python3 Tests/loopback.py
```

In a second terminal from this directory, after building Tidy, run

```sh
swiftc -module-cache-path .build/cache Sources/Core.swift Sources/Mac.swift Tests/Native.swift -o .build/Native
.build/Native --auto
```

Omit --auto to trigger with Control-Option-9. Add --check-conflict when Tidy is running with the default shortcut. The native test performs 20 automated multiline replacements and restores, measuring time including loopback. It uses NSTextView accessibility methods directly. This does not measure a real provider or cross-process editing.

For a manual check without cloud access, use the loopback server above. Add a model using http://127.0.0.1:18367/v1 and model ID tidy-test, with no key. Create an action with prompt `Test translation`, bind it to that model and assign an unused shortcut. First test in Playground. The fixture accepts the exact two-line input below and returns a fixed two-line result.

```text
这个 CTA
how this works?
```

Try Preview first in a fresh Notes note and an empty unsent Slack self-DM draft. Select just the sample. Verify the destination, paragraphs, surrounding text and clipboard after Replace and Undo. Repeat in Instant mode. Test switching channels, changing the selection, typing before completion, pressing Escape and double-triggering with a slow provider. Confirm no stale write or send.

## License

[MIT](LICENSE)
