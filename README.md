# openskydive

**Let any AI agent see and drive your Mac — fast.**

openskydive is an open-source [MCP](https://modelcontextprotocol.io) server that gives Claude Code, Codex, Gemini CLI, Cursor or any MCP client eyes and hands on macOS. Inspired by OpenAI's Skydive, but model-agnostic: it uses the agent and subscription you already have.

Two ways in, one engine:

- **OpenSkydive.app** — a menu bar app for live sessions: press **⌃⌥Space**, talk, and a model watches your screen and drives it while it talks back. Fully local (no key, nothing leaves your Mac), or Gemini Live / OpenAI Realtime for speed. Closest to Skydive.
- **MCP server** — the same eyes and hands for Claude Code, Codex, Gemini CLI, Cursor and other agents, using the subscription you already have.

## Live sessions (OpenSkydive.app)

```sh
make install-app        # builds ~/Applications/OpenSkydive.app
open ~/Applications/OpenSkydive.app
```

1. Allow OpenSkydive under **Accessibility** and **Screen Recording** (System Settings → Privacy & Security), then reopen it. It asks for the microphone on the first session.
2. Menu bar icon → **Model**: **Local Model** (no key — see below), Gemini Live (default `gemini-4-live`) or OpenAI Realtime (default `gpt-realtime-2.1`); **Set API Key…** (kept in your keychain; `GEMINI_API_KEY` / `OPENAI_API_KEY` also work).
3. Press **⌃⌥Space** and say what you want. A panel shows what it heard, said and did; you can type there too. **Esc** stops an action; ⌃⌥Space ends the session.

How it works: the mic streams to the model with echo cancellation (so it can be interrupted mid-sentence), screen frames go up when the screen changes (at most one a second, and right after every action), and the model's function calls run on the engine below — Accessibility-first targets, batched `act` steps, settle-on-change. Live sessions are billed by the provider to your key.

`openskydive probe <local|gemini|openai> "hello"` runs one text-only round to check a key or server and the connection.

### Fully local

No API key and nothing leaves your Mac: Apple's on-device speech recognition hears you (macOS 26+; the language pack downloads once), a local vision model behind any OpenAI-compatible server decides, and the system voice answers. It is turn-based — pause and it acts — and each turn carries the control outline as text, so even small models aim at names rather than pixels.

```sh
brew install ollama && brew services start ollama
ollama pull qwen3-vl:30b      # ~20 GB; a 3B-active MoE vision model with tool calling
```

Then pick **Model → Local Model**. **Set Local Server…** points at LM Studio (`http://localhost:1234/v1`), llama.cpp or mlx-lm instead; **Set Model Id…** picks another model (smaller: `qwen3-vl:8b`); **Speech Language** switches between 中文 and English.

Note: `make app` signs with your Developer ID or Apple Development certificate when you have one, so permissions survive rebuilds. Without one it is ad-hoc signed and macOS asks again after each rebuild (`SIGN="…"` picks an identity).

## Why it is fast

Classic computer use is a slow loop: screenshot → upload → model thinks → one click → repeat. Most of the time goes to round trips and re-reading pixels. openskydive cuts both:

- **Accessibility first, pixels second.** `observe` returns the front app's controls as a compact outline with ids and frames, read straight from the macOS Accessibility tree in tens of milliseconds. The model aims at `e12`, `"Save"` or `"button:Save"` instead of guessing coordinates. Screenshots are there when the outline is not enough (canvas, images, games).
- **Many steps per round trip.** `act` runs a whole sequence (open, click, type, wait for, …) in one call, locally, and returns only the result. The model plans; openskydive executes.
- **No fixed sleeps.** Between steps it waits until the UI actually settles (AX state and a tiny screen fingerprint stop changing), usually 100–200 ms.
- **Direct presses.** Buttons, links and menu items are pressed through Accessibility — no mouse travel, and your cursor stays where it is.
- **Fast typing.** Unicode keystrokes for short text, clipboard paste (restored afterwards) for long text.

## You stay in control

- A purple border shows which display the agent is driving, and its own cursor and ripples show each click.
- **Press Esc** at any time: the action underway stops, and the agent is told you took over.
- Everything runs locally. No server, no telemetry, nothing leaves your Mac except what your agent sends to its own model.

## Install

Requires macOS 14+ (live local sessions: macOS 26+) and Xcode 26+ to build.

```sh
git clone https://github.com/caoxing9/openskydive
cd openskydive
make install            # builds a release binary into ~/.local/bin/openskydive
openskydive doctor      # checks permissions and shows what it can see
```

### Permissions

macOS grants **Accessibility** (required) and **Screen Recording** (for screenshots) to the app that launches the server — your terminal, Claude, Codex, Cursor, Aries… Allow that app in System Settings → Privacy & Security, then restart it. The `permissions` tool (or `openskydive doctor`) tells you what is missing.

## Use it with your agent

**Claude Code**

```sh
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

Then just ask: *"Open Safari, search for the weather in Paris and tell me tomorrow's high."*

## Tools

| Tool | What it does |
| --- | --- |
| `observe` | Front app, windows, and an outline of controls and text with ids and frames. Optional screenshot. |
| `act` | Runs `click`, `type`, `key`, `scroll`, `drag`, `open`, `wait`, `wait_for` steps in a row, settling between them; stops at the first failure; returns the new outline. |
| `click` | By id, text, `role:text` or `x,y`. Right/double clicks and modifiers. |
| `type` | Into a target (focusing it first) or the focused control; `replace`, `submit`. |
| `key` | `cmd+t`, `return`, `cmd+shift+4`; several separated by spaces. |
| `scroll` / `drag` | At or between targets. |
| `open` | An app (name or bundle id), a URL or a file. |
| `find` | Find elements by text without a full observe. |
| `permissions` | Check or request Accessibility and Screen Recording. |

Targets: `"e12"` (id from the latest observe), `"Save"` (visible text), `"button:Save"`, `"textfield:Search"`, or `"640,360"` in screenshot pixels. All coordinates are screenshot pixels of the display holding the focused window (scaled to at most 1280 px on the long edge; set `OPENSKYDIVE_MAX_EDGE` to change it).

Example `act` call:

```json
{
  "steps": [
    { "action": "open", "app": "Safari", "url": "https://duckduckgo.com" },
    { "action": "type", "target": "searchfield:Search", "text": "weather paris", "submit": true },
    { "action": "wait_for", "text": "Paris" }
  ]
}
```

## Options

- `--no-overlay` or `OPENSKYDIVE_OVERLAY=0` — no border or agent cursor.
- `OPENSKYDIVE_MAX_EDGE` — screenshot size (default 1280).

## Roadmap

- Local vision model (MLX) to ground clicks in apps with no Accessibility tree, without a round trip to the big model.
- Windows and Linux backends behind the same MCP tools.

## License

MIT
