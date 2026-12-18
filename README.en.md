<p align="center">
  <img src="assets/Weft-icon-1024.png" width="128" alt="Weft">
</p>

<h1 align="center">Weft</h1>

<p align="center">
  <b>However many windows you open, keep only the ones you need right now in front of you.</b><br>
  A scene-centric window workbench for macOS: per-display scenes, grid layouts, pinyin window search, and AI-assisted organizing.
</p>

<p align="center">
  <a href="README.md">中文</a> · English
</p>

<p align="center">
  <img src="assets/demo.gif" width="860" alt="Weft v1.0 demo">
  <br><sub>🎬 Full 1080p narrated walkthrough video: <a href="https://github.com/ahuili/weft/releases/latest">Releases</a></sub>
</p>

---

**Weft** is the thread that shuttles between the warp threads and weaves loose strands into cloth. Weft weaves a messy screen of windows into an orderly workspace.

> The UI is currently in Simplified Chinese. English localization is on the [roadmap](ROADMAP.md).

## Features

- 🎭 **Stage mode & native hide engine**: each display gets a layout and slots; inactive apps hide cleanly via macOS native app hiding (no off-screen corner shadows). Double-tap right `⌘` for layouts (`split` / `main-stack` / `triple` / `quad`), stack multiple windows per slot (`⌥` + scroll to fan through), or drag windows with live snap previews.
- 🎬 **Per-display scenes & instant switching**: switch scenes per monitor with `⌃← / ⌃→` or four-finger swipe, toggle back-and-forth with `⌃⌥Tab`, jump to scenes `1–9` or search windows by pinyin in the unified Command Hub (double-tap left `⌃`), and drag-reorder scenes per display in Scene Studio.
- 🛡 **Blueprint protection**: saved workspaces stay protected during ad-hoc splits or cross-display snaps; press `⌃⌥R` to restore a workspace blueprint in one keystroke, or `⌃⌥N` to spin off a focused window into its own workspace.
- ✨ **Native GPU ambient curtain & micro-effects**: pure CoreAnimation GPU layers (~0% idle CPU) with 13 themes including typing-reactive Cyber Pulse, Meteor Shower, Fireflies, Snow, Rain, Petals, Aura, and Aurora Stage—auto-adapted per scene or customized per workspace.
- 🪶 **Dynamic floating & popup surfacing**: keep Finder/Preview/Settings floating, press `⌃⌥F` to toggle dynamic temporary floating for any app, and press `⌃⌥↑` to surface small popups hidden behind main windows.
- 🌐 **Multi-profile browsers & resilient multi-display**: recognizes browser profiles (Chrome / Brave / Edge / Firefox / Vivaldi) and named window prefixes across reboots without cross-profile stealing; automatically rebinds displays after sleep/wake or monitor reconnect.
- 🔗 **Cross-display binding**: bind "Messages" on the laptop to "Coding" on the external display; switching either switches both.
- 🧠 **AI organize (optional)**: describe how you work and let an OpenAI-compatible or local Ollama model propose incremental scenes—all data stays on your Mac.

## Install

Requires macOS 14 (Sonoma) or later. Universal binary (Apple silicon + Intel).

```bash
# Homebrew (newer versions ask you to trust third-party taps once; skip if `brew trust` doesn't exist)
brew trust ahuili/tap
brew install --cask ahuili/tap/weft

# or the one-line installer
curl -fsSL https://raw.githubusercontent.com/ahuili/weft/main/scripts/install.sh | bash
```

Or download the DMG from [Releases](https://github.com/ahuili/weft/releases/latest). Weft is not notarized yet; if macOS refuses to open it, right-click the app → Open, or run `xattr -dr com.apple.quarantine /Applications/Weft.app`.

Build from source (Command Line Tools are enough):

```bash
git clone https://github.com/ahuili/weft.git && cd weft && ./scripts/build-app.sh --install
```

Weft needs **Accessibility** (required) and **Screen Recording** (thumbnails only) permissions.

## Privacy

Everything stays on your Mac (`~/Library/Application Support/Weft/`). AI features, if you configure them, send only app names and window titles to the model you choose (chat apps send app names only). No telemetry.

## License

[MIT](LICENSE)
