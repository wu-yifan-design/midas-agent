# Midas

A macOS menu-bar app. Hold a hotkey, point at any window, say what you want; Midas reads that
window's accessibility tree, hands it to the model as a toolset, and carries the command out.
README.md is the user-facing description. This file is what you need to work on the code.

## Build and run

```bash
./build.sh              # swift build -c release, wraps it in build/Midas.app, signs, makes a DMG
open build/Midas.app
```

- `swift test` covers provider presets, pasted-key cleanup, per-provider key lookup, model-id
  matching, the OpenAI and Gemini request translation, and the local-agent MCP tools. Those tests
  live on `MidasCore` and do not need the app bundle. **A clean `./build.sh` is still the check
  that the app itself compiles**, then run the app and try the relevant rows of `eval/commands.md`.
- `swift build` alone is enough to check that the code compiles. The app must be run from the
  bundle (`build/Midas.app`): microphone and speech permissions need its Info.plist.
- `build.sh` signs with a self-signed "Midas Local Signing" certificate from the login keychain so
  that macOS permission grants survive rebuilds. If it falls back to ad-hoc signing, Accessibility
  is lost on every build; `tccutil reset All com.midas.prototype` clears stale grants.
- `python3 eval/summarize.py` summarizes `~/Library/Logs/Midas/activity.jsonl` (outcomes, timings).
- `python3 tools/make_icon.py [touch|serif|bust|brand|…]` regenerates the app icon (needs Pillow,
  numpy). `touch`, the default, is the marble hand touching the spark; `serif` is the wordmark's M
  with its spark; `bust` is the crowned head. They are cut from `Resources/Brand/hand.png` and
  `tools/assets` (the wordmark rasterised, and the site's engraving).
- `build.sh` copies `Resources/Brand` into the bundle; `Brand.image` loads it from there at run time.
  `Resources/Brand/Fonts` holds Cormorant Upright and Inter with their OFL licence texts (from the
  Google Fonts repository); `Brand.serif` and `Brand.sans` register and use them, and fall back to
  system fonts if they are missing.

## Current state: read this first

Everything up to and including the app icon was built and run on the maintainer's Mac and worked.
The code written after that was written without a Swift toolchain. It now compiles (`./build.sh`
is clean), but nothing here records it being run. **Treat its behaviour as unverified.**

Not known to have been run, newest first:

-4. **Local-agent MCP** (`WindowMCP.swift`, `WindowRuntime.swift`, `MCPServer.swift`): other
   tools on this Mac can attach to one window after **Allow local agents**. Risky actions still
   ask. The socket, confirmation card and one-actor rule have not been tried with a real client.

-3. **OpenAI and Google Gemini, spoken directly** (`Sources/MidasCore/ModelWire.swift`,
   `Sources/MidasCore/Providers.swift`, `Agent.swift`): Anthropic stays on Messages. OpenAI is
   `POST /v1/chat/completions` at `api.openai.com`. Gemini is native `generateContent` under
   `generativelanguage.googleapis.com/v1beta` (not the OpenAI-compatible `/openai` path). Tool
   calls, tool results, and screenshot images are translated both ways. `swift test` (17 tests)
   passed on Linux with Swift 6.0.3. The Mac app target was not compiled here: this machine has
   no macOS SDK, and the package leaves that target out off macOS. The app has not been run with
   a real OpenAI or Gemini key.

-2. **Provider setup corrections** (`Providers.swift`, `SettingsWindow.swift`, `Config.swift`,
   `Agent.swift`): a fetched OpenRouter id replaces the `openrouter/auto` hint; the Settings status
   wraps; a pasted key drops surrounding quotes and a leading `Bearer`; OpenRouter's key is probed
   at `GET /api/v1/key` because its model list is public; each provider has its own Keychain item,
   and the old shared item still loads for the provider it belonged to. Not compiled in the
   environment that wrote it.

-1. **The open-source cut**: the company gateway, `~/.netrc` lookup and `css` sign-in were removed
   (`GatewayLogin.swift` is gone; `Agent.checkConnection` and `ConnectionHealth` replace the gateway
   check; Setup's connection row and Settings were reworded). It compiles; the Setup row and a command
   with no key, a wrong key and a good key have not been tried.

0. **The notch's row, panel and gold finish** (`Notch.swift`, and `AgentHooks.action`): the command
   stays on the left and the status sits on the right; the hover panel has a log line with a step
   count; the stop button grows a label when the panel is open; a finished command turns the notch
   to gold (`Gold.plate`). Every state was rendered in a scratch harness (the notch alone, over a
   light and a dark backdrop) and looked right. Not checked: the same in the running app, the
   panel opening under a real pointer, and the status fading across.
1. **The window notch, the auto-pilot frame, the lock-in wave, and three tool-loop guards**:
   `Notch.swift` (replaced `WindowBadge.swift` and the overlay's text pill), `AutopilotFrame.swift`,
   `Wave.swift`; in `Agent.converse` a failed action skips the rest of its turn; in
   `Accessibility.swift`, `focusProblem` (no keys or clicks unless the target app is in front) and
   `staleness` (no click or set_value on an element whose role or label changed since the model saw it).
2. **Auto-pilot, the stop button, and the new speech engine**:
   `Autopilot.swift`, `ModernSpeech.swift`, and large changes to `Agent.swift`
   (`converse`, `watch`, `wake`), `Speech.swift`, `AppDelegate.swift`, `Accessibility.swift`
   (`attach`, `ensureFocus`, `returnFocus`, `signature`, `vocabulary`).
3. **The prompt layer and per-window conversations**: `PromptPanel.swift`, `Safety.Risk` and
   "always allow" grants in `Safety.swift`, `present` / `askPermission` / `askQuestion` and the
   `conversations` list in `AppDelegate.swift`, the `ask_user` tool in `Agent.swift`.

Things to verify by running, because they rest on assumptions:

- `ModernSpeech.swift` uses SpeechAnalyzer with SpeechTranscriber when `SpeechTranscriber.isAvailable`,
  otherwise DictationTranscriber (macOS 26+). It reserves the locale with `AssetInventory` before
  asking for the model. Unknown: whether `AnalysisContext.contextualStrings` actually biases the
  transcriber, and whether one analyzer per utterance is fast enough.
- `focusProblem` compares `NSWorkspace.frontmostApplication` with the target's pid. Check it does
  not refuse in apps whose windows belong to a helper process.
- `WaveView` draws only in the dithered band behind the front and is transparent elsewhere. Check
  the picture lines up with the live window (colour and position) and that the wave is not late.
- `WindowNotch` and `AutopilotFrame` keep an auto-pilot's notch and frame just above its window with
  `panel.order(.above, relativeTo: windowID)` on another app's window. Check it hides behind
  covering windows and follows the window.
- Auto-pilot "borrow focus": `AXController.ensureFocus` / `returnFocus` should give focus back to
  the app the user was in after typing.
- A synthetic bare Esc is sent with `postToPid` so it does not trigger Midas's own Esc hotkey.

## Toolchain facts learned the hard way

The maintainer builds with a Swift 6.x compiler in `-swift-version 5` mode against a macOS 27 SDK,
on macOS 26.

- Top-level code in `main.swift` is **not** main-actor isolated here. The entry point is the
  `@main enum MidasApp` in `App.swift`; do not reintroduce `main.swift`.
- Inside an async context, a call that has both sync and async overloads resolves to the async one
  (this bit `NSAnimationContext.runAnimationGroup`). Keep such calls in synchronous helpers.
- `CGWindowListCreateImage` is unavailable in current SDKs; screenshots use ScreenCaptureKit
  (`Capture.swift`), which is why the minimum is macOS 14.
- `AnalyzerInputConverter` is macOS 27+. `ModernSpeech.swift` converts audio with `AVAudioConverter`
  so it runs on macOS 26.
- Closures that an SDK may mark `@Sendable` must not mutate a captured `var`; use a small reference
  box (see `BufferConverter.Flag`).
- In nested `Task {}` closures, re-capture `[weak self]` rather than using the outer weak capture.
- AppKit moves a borderless panel at the normal window level down to clear the menu bar. Panels
  drawn around other apps' windows use `OverlayPanel`, which turns that off.
- `order(.above, relativeTo:)` puts a panel directly above that window, so two panels ordered on the
  same window end up in reverse order. An auto-pilot's notch is ordered on its frame's panel instead.
- Do not fold the notch on `mouseExited`: enter and exit arrive in bursts while the panel resizes
  under the pointer. Only the pointer's position closes it (`WindowNotch.checkHover`).
- Chromium-based views (Electron apps, the Codex window in ChatGPT) have no accessibility tree until
  an assistive client asks, take 2 to 4 seconds to build one, and can drop it again. A window that reads
  as a title bar and nothing else is "hollow": `AXController.collect` waits for the tree, and
  `signature` returns nil for it so an auto-pilot is not woken to look at nothing. Setting
  `AXManualAccessibility` reports failure on some of these apps even though the tree then appears, so
  the return value says nothing.
- `open -n build/Midas.app --args --diagnose-outline <app name> <file> [cold]` reports how an app's
  window reads to Midas (counts and controls, no window text), with Midas's own Accessibility
  permission. `cold` first switches the app's tree off and times the first read.
- An `MTKView` created at zero size inside a panel created at zero size keeps drawing after both are
  resized, but nothing reaches the screen. Give both a real starting size (see `AutopilotFrame.init`).
- `CGWindowListCreateImage` is gone from the SDK headers but still present at run time, and needs
  no Screen Recording permission for the process's own windows. Loading it with `dlsym` in a
  scratch harness is how to check what an overlay panel really shows.

## Launch site

`website/` is a static site (no server code); its README describes the files. It reuses the app's
gold ramp and wave shader, so a change to `Gold.swift` or `Wave.swift` should be carried
over to `website/web/glsl.js`. `website/public/app.js` is built from `website/web/`
(`npm run bundle`) and committed.

## Architecture

| File | Role |
| --- | --- |
| `App.swift` | `@main` entry point |
| `AppDelegate.swift` | Menu bar, hotkeys, the idle → listening → working state machine, the prompt layer, settings dialog, wiring |
| `HotKey.swift` | Global hotkeys with key-down and key-up (Carbon) |
| `Accessibility.swift` | `WindowPicker` (window under cursor), `AXController` (outline with stable ids, change detection, all actions, menus, focus borrowing) |
| `Agent.swift` | The tool loop (`run`, `converse`), auto-pilot loop (`watch`, `wake`), tool definitions, system prompt, HTTP, `ConnectionHealth` (what a check of the API found) |
| `Safety.swift` | Which tool calls need the user's OK, "always allow" grants, excluded apps |
| `LocalCommands.swift` | Window commands that run without a model call |
| `Capture.swift` | Window screenshots for the vision fallback |
| `Speech.swift` / `ModernSpeech.swift` | Push-to-talk facade; classic recognizer and the macOS 26+ on-device engines |
| `Overlay.swift` | Gold frame around the target window (click-through); hosts the wave. `OverlayPanel`, the panel class all overlays use |
| `Brand.swift` | The brand outside the gold: ink and marble colours, the serif for headings, the spark, and the art in `Resources/Brand` (wordmark, pixel "Agent", hand) |
| `Gold.swift` | The metallic gold palette: named tones, the gradient ramp, and the same ramp as shader code |
| `Wave.swift` | Metal view and shader for the dithered golden wave sent out from the notch when a command is locked in |
| `PromptPanel.swift` | Card for permission requests and the model's questions |
| `Notch.swift` | `WindowNotch`: black notch hanging from a window's top edge. One row (the command on the left, the status on the right, the stop button), a panel under the pointer (the request in full, the current action and step count), and gold when a command is done |
| `AutopilotFrame.swift` | Shader-drawn gold line and pulsing fine-dither glow around a window on auto-pilot |
| `Autopilot.swift` | `AutopilotManager`: sessions, notches and frames, acting lock |
| `SetupWindow.swift` | First-run permission checklist. Its Model row opens Settings |
| `SettingsWindow.swift` | Hotkey, speech, excluded apps, local agents, and the model connection (provider, key, fetched model list) |
| `Sources/MidasCore/` | Provider presets, pasted-key cleanup, per-provider key selection, model-list parsing, and the OpenAI and Gemini translation (`ModelWire`) |
| `ActivityLog.swift` | Local JSONL log of every command |
| `Diagnose.swift` | Developer aid run in place of the app: the outline report behind `--diagnose-outline` |
| `Config.swift` | Settings, limits, base URL, provider id, key lookup (environment, Keychain) |
| `WindowRuntime.swift` | One attached window for a local agent: list, attach, observe, act |
| `MCPServer.swift` | User-only Unix socket, and the `Midas --mcp` stdio bridge |
| `Sources/MidasCore/WindowMCP.swift` | MCP tools, argument checks, and Content-Length framing |

How a command flows: hotkey down → `beginListening` (speech starts, gold frame follows the cursor)
→ hotkey up → `execute` → local command if `LocalCommand.match` hits, else `Agent.run` on a
background thread → tool calls go through `Safety.risk` → `AXController.execute` → the outline
diff goes back to the model → the closing sentence shows in the notch.

## Conventions

- No third-party dependencies. AppKit only, no SwiftUI. Swift 5 language mode. (The two bundled brand fonts are
  assets, not code.)
- UI classes are `@MainActor`. Accessibility work and the agent loop run off the main thread;
  they reach the UI through `@Sendable` hooks (`AgentHooks`, `WatchControl`) that hop to the main actor.
- Coordinates from Accessibility, CGWindowList and CGEvent are global with a **top-left** origin.
  AppKit windows use bottom-left. Conversions use `CGDisplayBounds(CGMainDisplayID()).height`.
- Windows are laid out with manual frames, not Auto Layout.
- Comments explain why, not what. Keep them when editing.

## Rules that must keep holding

These are product safety decisions, not implementation details. Do not weaken them without the
maintainers asking.

- Risky actions are gated in code (`Safety.risk`), not just by the prompt. A declined action is
  reported to the model and never retried.
- "Always allow" is never offered for anything involving money.
- Password fields are never read, filled or typed into. Excluded apps are refused outright.
- Menu items are matched by exact title, and the safety check uses the item's real title.
- An auto-pilot starts only after the user agrees, stops at its time and model-call limits, and its
  prompts take clicks only (no global keys, since the user may be typing elsewhere).
- Only one thing drives the Mac at a time: `AutopilotManager.beginActing` and the foreground
  command's wait on `isActing` enforce it. An auto-pilot owns its `Agent`; it is removed from
  `conversations` when it starts so two threads never share one. A local agent waits on the same
  rule, and a command the user gives still comes first.
- Local-agent tools stay on one attached window. There is no desktop-wide screenshot or click.
  Risky actions from a local agent always ask, even if spoken-command confirmation is off.
- Text and images from a window are untrusted content. The system prompt says so; keep it.

## Model access

- Requests go to `Config.baseURL`. Anthropic (the default), OpenRouter, DeepSeek, Kimi, Zhipu,
  MiniMax, and Custom speak the Anthropic Messages format at `/v1/messages` (a LiteLLM proxy is a
  Custom address). OpenAI is Chat Completions at `{root}/v1/chat/completions` on `api.openai.com`.
  Google Gemini is `POST {root}/models/{model}:generateContent` on
  `generativelanguage.googleapis.com/v1beta`, with `x-goog-api-key`. The loop stays
  Anthropic-shaped; `ModelWire` translates tools, tool results, and screenshot images for OpenAI
  and Gemini, and sends a Gemini thought signature back unchanged. The key comes from that
  provider's environment variable, then the Keychain item for the saved provider
  (`api-key.<provider id>`). OpenAI reads `OPENAI_API_KEY`. Gemini reads `GEMINI_API_KEY`, then
  `GOOGLE_API_KEY`. Anthropic and the Anthropic-compatible presets, including Custom, read
  `ANTHROPIC_API_KEY`. Requests decide the provider with `Providers.api(forBase:)`. Settings uses
  the provider selected in the form. A Gemini `generateContent` HTTP 400 whose body looks like a
  rejected key is reported the same way as HTTP 401.
  The older single item `anthropic-api-key` still loads, and only for the provider it was saved
  with. A pasted key is trimmed, unquoted, and stripped of a leading `Bearer`. The model id that
  is sent is the one the provider's list returns; OpenRouter's Anthropic list uses ids such as
  `anthropic/openrouter/auto[1m]`, and its key is checked at `GET /api/v1/key` because that list
  answers without a valid key. Gemini ids are stored without the `models/` prefix. Default model:
  `claude-haiku-5-5`. `MIDAS_BASE_URL` and `MIDAS_MODEL` still override the saved provider and model.
- An auto-pilot's actions are logged after each check that acted (outcome `check`), as well as in
  full when it ends, so a quit mid-run does not lose them.
- Never commit keys or anything from `~/Library/Logs/Midas`. The activity log contains what users
  said and typed.

## Not built yet

- Streaming responses (each step waits for the model's full reply).
- A free-form hotkey recorder (five presets only).
- Change detection for canvas apps in auto-pilot (it only sees the accessibility outline).
- Notarized releases: Developer ID signing needs a certificate (`MIDAS_SIGN_ID`, see README).
