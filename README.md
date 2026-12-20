<p align="center">
  <img src="website/public/assets/app-icon-180.png" width="80" alt="">
</p>

<h1 align="center">Midas</h1>

<p align="center"><strong>A lightweight window agent for macOS.</strong><br>
Point at a window. Say what you want. Midas clicks and types for you.</p>

<p align="center">
  <a href="https://github.com/wu-yifan-design/midas-agent/releases/latest"><strong>Download for macOS 14+</strong></a> ·
  <a href="#install">Homebrew</a> ·
  <a href="docs/reference.md">Guide</a>
</p>

![“Watch this build. If it fails, tell me why.” Midas Auto-pilot watches GitHub Actions in the gold-framed window while you keep coding in the other.](docs/window.svg)

Point at a window. **Hold `⌃⌥Space`** to talk, release to run. **Esc** stops the command.<br>
**Tap** the same shortcut to type in the 0.2 source build. `⌃⌥T` also works on 0.1.1.

Midas asks before sending or deleting by default. **Auto-pilot** can watch a window for up to 30 minutes.

**[New in 0.2](docs/reference.md#use)** · Try “Notify me when ‘Build failed’ appears” for a local alert without an API key. Look for the dot on the menu bar.

## Install

[Download the DMG](https://github.com/wu-yifan-design/midas-agent/releases/latest) and drag Midas to Applications. The app is ad-hoc signed and not notarized. If blocked, choose **System Settings → Privacy & Security → Open Anyway**.

<details>
<summary>Install with Homebrew</summary>

```bash
brew tap wu-yifan-design/midas-agent https://github.com/wu-yifan-design/midas-agent
brew install --cask wu-yifan-design/midas-agent/midas
```

</details>

Open Midas from the menu bar, grant the requested permissions, and add your API key. Choose Anthropic, OpenAI, Gemini, or [another provider](docs/reference.md#settings).

Your provider receives window text and sometimes a screenshot. [Privacy and local logs](SECURITY.md#what-to-expect)

<details>
<summary>Build from source</summary>

```bash
./build.sh
open build/Midas.app
```

Needs Xcode or the command-line tools. `swift test` checks the provider wiring and does not launch the app.

</details>

[Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [MIT License](LICENSE) · [Font licenses](Resources/Brand/Fonts)
