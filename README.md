<div align="center">

# OpenSkydive

**Talk to your Mac and watch it work. Or give any AI agent eyes and hands on macOS.**

An open-source take on OpenAI's Skydive: a voice computer-use app for macOS, and an MCP server that lets
Claude Code, Codex, Gemini CLI, Cursor and any other agent see and drive your Mac — fast.

[![CI](https://github.com/caoxing9/openskydive/actions/workflows/ci.yml/badge.svg)](https://github.com/caoxing9/openskydive/actions/workflows/ci.yml)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)
![Swift](https://img.shields.io/badge/Swift-native-F05138?logo=swift&logoColor=white)
![MCP](https://img.shields.io/badge/MCP-server-6E56CF)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

English · [简体中文](README.zh-CN.md)

<a href="https://caoxing9.github.io/openskydive/"><img src="docs/demo.png" width="760" alt="OpenSkydive messaging Boris in a chat app: the capsule, the status line, its own pointer — and your mouse untouched"></a>

**[Watch the live demo →](https://caoxing9.github.io/openskydive/)**

</div>

Press **⌃⌥Space**, say *"arrange my desktop icons into a heart"* or *"message Boris on Feishu: see you at 3"*,
and a pointer of its own glides across your screen doing it while the model talks back — your mouse stays where you left it. Press **Esc** and you have the screen back.

## Why OpenSkydive

- **Bring your own model.** Gemini Live or OpenAI Realtime with your own key, any OpenAI-compatible server (OpenRouter, DeepSeek, Anthropic…), your ChatGPT plan through Codex, or fully local with Ollama / LM Studio. No subscription lock-in, no cloud of ours — there is none.
- **Every agent, not one app.** The same engine is an MCP server: Claude Code, Codex, Gemini CLI, Cursor, Aries and any MCP client get `observe`, `act`, `click`, `type`… on your Mac.
- **Fast.** Reads the macOS Accessibility tree in tens of milliseconds and aims at names (`"Save"`, `button:Send`) instead of guessing pixels; runs many steps per round trip; waits for the UI to settle instead of sleeping.
- **It doesn't take your mouse or keyboard.** Its own arrow glides to each target; clicks press the control through Accessibility or go straight to the app's window; text is written into the field through Accessibility, or sent to that app alone, so you can keep typing elsewhere; desktop icons are placed by Finder. Password fields are never read. Only the Dock, the menu bar and open menus borrow the real pointer, for an instant.
- **You can watch it.** A status line under the capsule names each step (*"Opening Feishu"*, *"Typing “hi”"*), with Aries's magic circle turning while it thinks; every click ripples. Esc stops it at the next step.
- **It keeps quiet.** No announcing steps (the status line shows them), replies of one short sentence, and nothing at all to chatter in the room that wasn't meant for it.
- **Native and small.** One Swift binary, no Electron, no Python, no browser. MIT licensed.

|  | OpenSkydive | OpenAI Skydive | Screenshot-loop computer use |
| --- | --- | --- | --- |
| Open source | ✅ MIT | ❌ | varies |
| Models | Gemini Live, OpenAI Realtime, any OpenAI-compatible server, ChatGPT plan via Codex, local | OpenAI only | one vendor |
| Usable by other agents (MCP) | ✅ | ❌ | rarely |
| Targets | Accessibility names, then pixels | pixels + AX | pixels |
| Steps per model round trip | many (`act`) | one | one |
| Runs fully offline | ✅ (local model) | ❌ | ❌ |

## Quick start

Requires macOS 14+ and Xcode 26+ to build (fully local voice needs macOS 26).

```sh
git clone https://github.com/caoxing9/openskydive && cd openskydive
make install-app        # ~/Applications/OpenSkydive.app
open ~/Applications/OpenSkydive.app
```

The setup guide walks you through two permissions — a bar docks to System Settings with the app to drag into each list — and then asks for a model key (a free Gemini key works). Saving starts your first session.

<p align="center">
  <img src="docs/setup-permissions.png" width="380" alt="Setup: permissions">
  <img src="docs/setup-key.png" width="380" alt="Setup: model key">
</p>

### Things to say

- "Open Feishu, find Boris and send him 你好"
- "Arrange the desktop icons into a heart" · "Put the desktop back"
- "Open Safari and look up tomorrow's weather in Paris"

OpenSkydive replies in the language you speak (中文 and English are built in). It does what you ask without nagging, and asks first only before sending messages or email, paying, or deleting.

## Use it from your agent (MCP)

```sh
make install                                   # ~/.local/bin/openskydive
claude mcp add openskydive -- ~/.local/bin/openskydive
```

**Codex** (`~/.codex/config.toml`)

```toml
[mcp_servers.openskydive]
command = "/Users/you/.local/bin/openskydive"
```

**Gemini CLI** (`~/.gemini/settings.json`), **Cursor** (`~/.cursor/mcp.json`) and others

```json
{ "mcpServers": { "openskydive": { "command": "/Users/you/.local/bin/openskydive" } } }
```

macOS grants Accessibility and Screen Recording to the app that launches the server (your terminal, Claude, Codex, Cursor…): allow it once in System Settings → Privacy & Security. `openskydive doctor` shows what is missing.

### Tools

| Tool | What it does |
| --- | --- |
| `observe` | Front app, windows, and an outline of controls and text with ids and frames. Optional screenshot. |
| `act` | Runs `click`, `type`, `key`, `scroll`, `drag`, `open`, `wait`, `wait_for` in a row, settling between steps; stops at the first failure; returns the new outline. |
| `click` · `type` · `key` · `scroll` · `drag` | One action, with the real mouse and keyboard. |
| `open` | An app by the name you'd say (`飞书`, `Safari`), via its Dock icon or Spotlight; or a URL or file. |
| `arrange` | Drags desktop icons (or any targets) into a heart, circle, grid or row in one call — and `restore` puts them back. |
| `find` | Finds elements by text without a full observe. |
| `permissions` | Checks or requests Accessibility and Screen Recording. |

Targets: `"e12"` (an id from the latest observe), `"Save"` (visible text), `"button:Save"`, `"textfield:Search"`, or `"640,360"` in screenshot pixels. Coordinates are checked: they must be on screen and belong to the app last looked at.

```json
{
  "steps": [
    { "action": "open", "app": "Safari", "url": "https://duckduckgo.com" },
    { "action": "type", "target": "textfield:Search", "text": "weather paris", "submit": true },
    { "action": "wait_for", "text": "Paris" }
  ]
}
```

## How it works

```
 you ──voice──▶ Gemini Live / OpenAI Realtime / local model ──tool calls──┐
                         ▲ screen frames (on change, ≤1/s)               │
                         └────────────── OpenSkydive engine ◀────────────┘
 Claude Code · Codex · Cursor ──MCP (stdio)──▶ OpenSkydive engine
                                              ├─ Accessibility tree → outline with ids
                                              ├─ ScreenCaptureKit → screenshots, change detection
                                              └─ AX press · events to the app's window · keys
```

- **Accessibility first, pixels second.** `observe` turns the AX tree into a compact outline; models aim at ids and names. Screenshots cover canvases, images and apps that expose nothing.
- **Many steps per round trip.** `act` executes a plan locally and returns only the result.
- **Settle, don't sleep.** Between steps it waits for the AX state and a tiny screen fingerprint to stop changing — usually 100–200 ms.
- **Live audio.** Mic on its own engine with voice processing, the model's voice on another; sessions resume across server-side resets.

### Fully local

```sh
brew install ollama && brew services start ollama
ollama pull qwen3-vl:30b
```

Pick **Model → Local Model** in the menu bar. Apple's on-device speech recognition hears you, the local model decides, the system voice answers, and nothing leaves your Mac. **Set Local Server…** points at LM Studio, llama.cpp or mlx-lm instead.

### Any other model

**Model → OpenAI-Compatible Server** runs the same turn-based loop against any hosted OpenAI-compatible server: OpenRouter (`https://openrouter.ai/api/v1`), DeepSeek (`https://api.deepseek.com/v1`), Anthropic (`https://api.anthropic.com/v1`), vLLM and the like. Set its server, key and model id in the menu, or:

```sh
openskydive config set provider custom
openskydive config set endpoint.custom https://openrouter.ai/api/v1
openskydive config set model.custom anthropic/claude-sonnet-4.5
printf %s "$OPENROUTER_API_KEY" | openskydive config key custom
openskydive config models custom   # the ids the server offers
```

Hearing and the voice stay on your Mac; only the model's turns go to the server. A text-only model gets the control outline without screenshots.

### Your ChatGPT plan, through Codex

**Model → Codex (ChatGPT Account)** uses the Codex CLI you already signed in to (`codex login`, or the one inside the ChatGPT or Codex app): no API key. As [Freefall](https://github.com/walidboulanouar/freefall) does, OpenSkydive runs `codex app-server` locked down — empty working folder, read-only sandbox, no approvals, a thread that is not saved, and its shell, browser, web search, plugins and every MCP server off (it checks the running Codex reports none on) — so the only thing the model can do is call OpenSkydive's own tools. It never reads Codex's credentials. One thread lasts the session, so it remembers what you said. `openskydive config models codex` lists what your plan offers; `OPENSKYDIVE_CODEX_BIN` points at a Codex elsewhere.

Claude subscriptions are not offered: Anthropic's terms do not let other apps route requests through a Claude plan. Use an Anthropic API key under **OpenAI-Compatible Server** instead.

## Options

- `--no-overlay` / `OPENSKYDIVE_OVERLAY=0` — no click ripples.
- `OPENSKYDIVE_POINTER=real` — drive the real pointer instead of its own (as before).
- `OPENSKYDIVE_GLIDE=0` — jump instead of gliding the pointer (faster, less watchable).
- `OPENSKYDIVE_PREVIEW_REPLIES="a|b"` — show the capsule, status line and replies without a session, to look at the UI.
- `open openskydive://toggle` (or `start`, `stop`) — bring up or put away the capsule from another app or a script; Aries's sidebar button uses it.
- `OPENSKYDIVE_MAX_EDGE` — screenshot size (default 1280).
- `openskydive probe <gemini|openai|local|custom|codex> "text"` — one round with a provider, to check a key.
- `openskydive setup-preview <dir> [en|zh]` — renders the setup guide to PNGs.

## Roadmap

- Pause automatically when you touch the mouse or keyboard
- A signed, notarized download (no build needed)
- AppleScript actions for scriptable apps; a local grounding model for apps with no Accessibility tree
- Windows and Linux backends behind the same MCP tools

Ideas and pull requests are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md). If OpenSkydive is useful to you, a ⭐ helps others find it.

## License

[MIT](LICENSE). Not affiliated with OpenAI; "Skydive" is theirs.
