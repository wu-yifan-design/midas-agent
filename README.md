<p align="center">
  <img src="website/public/assets/app-icon-180.png" width="144" alt="Midas app icon: a marble hand touching a spark">
</p>

<h1 align="center">Midas</h1>

<p align="center">Hold a hotkey, point at any window, say what you want. It carries it out.</p>

<p align="center">
  <a href="https://github.com/wu-yifan-design/midas-agent/releases/latest"><strong>Download for macOS</strong></a><br>
  <sub>macOS 14 or later · the disk image is not notarized</sub>
</p>

```bash
brew tap wu-yifan-design/midas-agent https://github.com/wu-yifan-design/midas-agent
brew install --cask wu-yifan-design/midas-agent/midas
```

<p align="center"><sub>If Gatekeeper blocks it, open <strong>System Settings → Privacy & Security</strong> and choose <strong>Open Anyway</strong> (macOS may ask for an administrator password), or run <code>xattr -cr /Applications/Midas.app</code>.</sub></p>

<table>
  <tr>
    <td align="center" width="25%"><b>1 · Hold</b><br><code>⌃⌥Space</code><br><sub>A gold frame follows the cursor.</sub></td>
    <td align="center" width="25%"><b>2 · Point</b><br>the window<br><sub>Nothing else to open.</sub></td>
    <td align="center" width="25%"><b>3 · Say it</b><br>then let go<br><sub>Or press <code>⌃⌥T</code> and type.</sub></td>
    <td align="center" width="25%"><b>4 · It’s done</b><br>in that window<br><sub>Delete, send, and pay ask first.</sub></td>
  </tr>
</table>

The hand in the menu bar opens **Setup** the first time: Accessibility, the microphone, speech, and a model key.

## Shortcuts

| | |
| --- | --- |
| Point and talk | Hold `⌃⌥Space`, speak, release |
| Type instead | `⌃⌥T` |
| Answer a card | Click, `Return`, a number, or say it |
| Stop this command | `Esc`, or the stop button on the notch |
| Stop everything | Menu bar → **Stop Everything** |

Ask it to keep watching and it offers an auto-pilot on that window, for up to 30 minutes. Password fields are never filled.

## Providers

Paste a key in **Settings…**, or set the variable. Anthropic is the default. The default model is `claude-haiku-5-5`.

| Provider | Environment key |
| --- | --- |
| Anthropic | `ANTHROPIC_API_KEY` |
| OpenAI | `OPENAI_API_KEY` |
| Google Gemini | `GEMINI_API_KEY`, then `GOOGLE_API_KEY` |
| OpenRouter, DeepSeek, Kimi, Kimi (China), Zhipu GLM, MiniMax, Custom | `ANTHROPIC_API_KEY` |

## Build it yourself

```bash
./build.sh
open build/Midas.app
```

Needs Xcode or the command-line tools. `swift test` checks the provider wiring and does not launch the app.

Details, settings, signing, and the file map are in [docs/reference.md](docs/reference.md).
Contributing is in [CONTRIBUTING.md](CONTRIBUTING.md). Security reports go through [SECURITY.md](SECURITY.md).
Midas is [MIT](LICENSE). The bundled fonts are SIL Open Font License.
