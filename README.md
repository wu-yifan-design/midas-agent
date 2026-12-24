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

**Hold `⌃⌥Space`** and point at a window. When the gold frame appears, speak and release to run.<br>
**Type instead** with `⌃⌥T`. **Stop** with `Esc`.

Midas asks before sending or deleting. For recurring tasks, approve **Auto-pilot** to watch the selected window for up to 30 minutes.

Local agents such as Claude Code or Codex can attach to one window through MCP. Turn on **Allow local agents** in the menu-bar menu, then point the client at `Midas --mcp`. The agent sees and acts on that window only, and risky actions still ask you first.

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

Needs Xcode or the command-line tools. `swift test` checks the provider wiring and the local-agent MCP tools, and does not launch the app.

</details>

[Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [MIT License](LICENSE) · [Font licenses](Resources/Brand/Fonts)
