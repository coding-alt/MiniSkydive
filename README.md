<div align="center">
  <a href="https://miniskydive.github.io"><img src="assets/banner.png" width="100%" alt="MiniSkydive — An Open-Source Exploration of OpenAI's Skydive" /></a>
  <p><strong>You Speak, I Act</strong> — An open-source Skydive-style desktop agent, 100% native Swift</p>

  <p>
    <a href="https://github.com/coding-alt/MiniSkydive/releases/latest"><img src="https://img.shields.io/badge/App-macOS%2014%2B%20(.dmg)-0ea5e9?style=flat-square&logo=apple&logoColor=white" alt="macOS App (.dmg)" /></a>
    <a href="#open-api-configuration-url-model--token"><img src="https://img.shields.io/badge/API-OpenAI--Compatible-334155?style=flat-square" alt="OpenAI-Compatible API" /></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache%202.0-475569?style=flat-square" alt="Apache-2.0 License" /></a>
  </p>

  <p>
    <strong>English</strong> &nbsp;|&nbsp; <a href="README.zh-CN.md">简体中文</a>
  </p>
</div>

<p align="center">
  [<a href="https://miniskydive.github.io">🌐 Project Homepage</a>] &nbsp;|&nbsp; [<a href="https://youtu.be/8TUHeB0NAtU">📽️ Demo Video (English)</a>] &nbsp;|&nbsp; [<a href="https://youtu.be/d3icdHYXgNI">📽️ 演示视频（中文）</a>]
</p>
<p align="center">
  <a href="https://youtu.be/8TUHeB0NAtU"><img src="assets/demo.gif" alt="MiniSkydive Live Demo" width="100%" /></a>
</p>

<br />

<p align="center">
  <img src="assets/framework.svg" alt="MiniSkydive Core Capabilities" width="100%" />
</p>

<br />

## Pure Native Swift Architecture

MiniSkydive has been fully migrated to a **100% native Swift macOS application**:

- **No Python dependency**: the complete agent runtime executes in-process; no Python interpreter, virtualenv, first-launch runtime bootstrap or `setup_runtime.sh` is required.
- **No backend process**: the app no longer launches a local server or listens on / connects to any HTTP or WebSocket port (the legacy `127.0.0.1:8790` backend is gone).
- **Fully localized Chinese UI**: menus, settings, status labels, notifications and script output are localized while keeping the Google Material Design 3 style.

All capabilities are implemented with native Swift frameworks:

| Capability | Native implementation |
| :--- | :--- |
| User interface | SwiftUI (Material Design 3 inspired, Chinese localized) |
| Screen capture & change detection | ScreenCaptureKit + native frame-diff estimator |
| Microphone capture | AVAudioEngine (24 kHz mono PCM, hardware AEC) |
| Default speech recognition | Apple native Speech Framework (`SFSpeechRecognizer`) |
| Optional online ASR | OpenAI-compatible transcription endpoint |
| Planning & reflection | In-process `SkyDiveRuntime` + streaming LLM client |
| Desktop actions | Native Quartz (CGEvent) / Accessibility |
| Screen ink & captions | Metal rendering + native overlay |
| History & memory | Local `HistoryStore` + shared KV-cache memory |
| Config persistence | UserDefaults + macOS Keychain |

## Features

- **Real-Time Streaming (Act Before You Finish)**: Listens to your voice and watches screen changes continuously — starting actions before you finish speaking, reacting automatically when the screen updates, and stopping immediately whenever you interrupt.
- **Fast Action & Deep Planning**: Fast mode executes GUI actions and voice replies immediately without thinking delay; planning mode checks whether the task actually succeeded, recalls past screens, and runs shell tools while new frames keep recording in the background.
- **Computer Memory**: *The boundary of memory is the boundary of your computer* — breaking app silos so anything accessible on your Mac (browsers, local files, docs, chats, terminals, and IDEs) can be remembered and recalled by time range.

<br />

## Open API Configuration (URL, Model & Token)

Bring **any OpenAI-compatible Vision LLM and ASR endpoint**. Configure your **API Base URL**, **Model**, and **API Token** directly in the app:

| Method | How to Configure |
| :--- | :--- |
| **macOS App UI** | Click the key icon on the floating bar (or **Settings → Model**) → enter the endpoint, model name, and API key → **Save** (takes effect instantly, no restart needed) |

> **Model Requirements:**
> - **Vision Reasoning LLM**: Must support **vision / image input** (`image_url` via OpenAI-compatible `/v1/chat/completions`).
> - **Speech Recognition (ASR)**: Uses **Apple native speech recognition (macOS Speech Framework / `SFSpeechRecognizer`)** by default, performing streaming Chinese transcription (partial + final results) inside the app with **no model downloads and no ASR API key**. You can switch to **online OpenAI-compatible ASR** anytime in the App UI (**Settings → Model → Speech Recognition** or the floating bar model drawer) and configure the endpoint, model, and an independent ASR key (e.g. `FunAudioLLM/SenseVoiceSmall` on [SiliconFlow](https://cloud.siliconflow.cn)).
> - Saved settings live in local `UserDefaults`, while API keys are stored in the **macOS Keychain** (`ai.miniskydive.app.credentials`), never in the repository.

<br />

## Quick Start

**Option 1 · macOS `.dmg` Installer (Apple Silicon, macOS 14+)**

Download [**`MiniSkydive-macOS-arm64.dmg`**](https://github.com/coding-alt/MiniSkydive/releases/latest/download/MiniSkydive-macOS-arm64.dmg) from [GitHub Releases](https://github.com/coding-alt/MiniSkydive/releases/latest), drag `MiniSkydive.app` into **Applications**, launch it, and you are ready to go (no runtime preparation).

**Option 2 · Build & Run from Source**

**Requirements:** macOS 14+ (Apple Silicon recommended), Xcode Command Line Tools (`xcode-select --install`), Swift 5.9+ (build-time only), and any OpenAI-compatible **vision-capable** LLM API.

```bash
git clone https://github.com/coding-alt/MiniSkydive.git
cd MiniSkydive

# 1. Build the native macOS app (pure Swift, no Python involved)
./install.sh

# 2. Launch MiniSkydive
./start_app.sh
```

On first launch, click the key icon on the floating bar (or open **Settings → Model**) and enter the endpoint, model name, and API key.

> On first launch, grant `MiniSkydive` **Microphone**, **Speech Recognition**, **Accessibility**, and **Screen Recording** permissions in *System Settings → Privacy & Security*. (If a downloaded `.dmg` build is blocked by Gatekeeper, right-click the app → **Open** once.)
>
> When rebuilding locally, run `./app/scripts/setup_dev_cert.sh` once to create a stable `Skydive-Agent Dev` signing certificate. `bundle.sh` then reuses it automatically, so macOS treats every rebuild as the same app and does not ask for permissions again. For public distribution, sign with your `Developer ID Application` certificate and notarize the DMG.

<br />

## Shortcuts & Commands

| Shortcut | Action | Command | Purpose |
| :--- | :--- | :--- | :--- |
| `Esc` | Clear screen ink and exit Draw mode, or stop the current task | `./start_app.sh` | Launch the menu bar app |
| `Esc × 2` | Pause / resume listening | `./start_app.sh doctor` | Check app signature, bundle and running status |
| `⌃Space` | Mute / unmute mic | `./start_app.sh stop` | Stop MiniSkydive |
| `⌥Space` | Toggle control panel | `./start_app.sh build` | Rebuild the native app |
| `⌥D` | Toggle drawing on screen | `./app/scripts/bundle.sh` | Build `MiniSkydive.app` |
| — | — | `./app/scripts/package_dmg.sh` | Package a `.dmg` and print its SHA-256 |
| — | — | `./app/scripts/setup_dev_cert.sh` | Create a stable local signing certificate (run once) |

Click the paintbrush on the floating bar (or press `⌥D`) to draw on screen with a Metal pen or marker, change colors, clear ink, or optionally route replies to the bottom caption bar. Explicit `caption` overlays always display in the bottom bar, while standard voice/reply cards keep the default floating bar UX.

Try “Circle this button on screen” for a temporary overlay, or “Draw a circle in Freeform” to draw inside the app. Say “clear ink” / “清除涂鸦” to remove the overlay.

<br />

## Acknowledgments

We gratefully acknowledge **SkyDive** for its pioneering work and inspiration in macOS computer-use interaction, native overlay design, and desktop agent architecture.

## License

This project is released under the [Apache-2.0 License](LICENSE).
