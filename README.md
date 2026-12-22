<p align="center">
  <img src="assets/hero.jpg" alt="Swoopdrop — macOS cursor companion" width="100%" />
</p>

<h1 align="center">Swoopdrop</h1>

<p align="center">
  <strong>The best wingman you can get for free, for Mac.</strong><br/>
  A macOS cursor companion that sees your screen, hears you on-device, and acts alongside you—without taking over your mouse.
</p>

<p align="center">
  <img alt="Platform" src="https://img.shields.io/badge/macOS-14%2B-000000?logo=apple" />
  <img alt="Swift" src="https://img.shields.io/badge/Swift-macOS%20App%20%26%20Client-F05138?logo=swift&logoColor=white" />
  <img alt="Python" src="https://img.shields.io/badge/Python-3.11%2B%20Brain-3776AB?logo=python&logoColor=white" />
  <img alt="License" src="https://img.shields.io/badge/License-MIT-green" />
</p>

---

## What Makes Swoopdrop Unique

Most computer-use agents hijack your real cursor, stream your entire desktop continuously, lock you into a single vendor, and burn CPU/battery while idle. **Swoopdrop** is built around four opposing principles:

| Principle | How Swoopdrop Does It |
|---|---|
| **Your real cursor stays yours** | An on-screen companion (`SwoopCursor`) flies, points, clicks, types, and draws annotations while your own pointer stays free in **Background** and **Guide** modes. Foreground control is only used when you explicitly choose **Drive**. |
| **Privacy by construction** | Speech recognition runs strictly on-device (`SFSpeechRecognizer` with `requiresOnDeviceRecognition = true`). Screen capture starts only on demand and stops ~15 s after activity ends. Password/secure fields are never read, and **Private** mode masks everything outside one selected app. |
| **Bring your own model** | Use any OpenAI-compatible chat/vision endpoint (cloud or local like Ollama / LM Studio), plus built-in CLI providers (`agy`, `opencode`). No vendor lock-in. |
| **Hard physical safety** | An event-tap kill switch (`Esc Esc`), user input preemption (`InputArbiter`), and a timed `ConfirmPill` gate before risky actions remain enforced regardless of what a model outputs. |
| **Zero-idle footprint** | At connected rest with the mic closed, Swift overlay timers stop completely (`0.0%` CPU), `OverlayPanel` orders out when empty, and screen capture turns off automatically. |

---

## How It Works

```mermaid
flowchart TD
    A["Trigger: Hold ⌃Space anywhere (or ⇧⌘Space / menu bar)"] --> B["On-Device Speech (SFSpeechRecognizer)"]
    B --> C{"Zero-Latency Router"}
    C -->|"Instant command (e.g. scroll down, zoom, open…)"| G["Execute Directly (No LLM)"]
    C -->|"Natural language task"| D["Wake Capture + AXSearch on Target App"]
    D --> E["Local Brain Server (ws://127.0.0.1:<port>)"]
    E -->|"1 masked frame + AX elements (#1, #2…) + cursor + optional memory"| F["VLM Planner (press #N / click / type / drag / draw / say / done)"]
    F --> H{"Safety Gate + ConfirmPill"}
    H -->|"Risky & confirm enabled (default: No on timeout)"| I["Countdown Pill Under SwoopCursor"]
    H -->|"Allowed"| J["macOS Executor / SwoopCursor Overlay"]
    I -->|"Approved"| J
    I -->|"Declined / Timeout"| K["Abort Action"]
    J --> L["Verify local pixel change & return to static idle"]
```

---

## Execution Modes

| Mode | Cursor & Input | Visual Feedback | Best For |
|---|---|---|---|
| **Guide** | Never clicks or types | `SwoopCursor` points; draws boxes, arrows, labels, and answers | Finding settings or asking questions about what's on screen |
| **Background** *(default)* | Real pointer never moves; uses Accessibility (`AXPress`, `AXValue`) and scoped app events | Companion flies to target and animates `.click`, `.text`, `.drag` | Everyday tasks in one app while you keep working elsewhere |
| **Drive** | Uses real foreground mouse & keyboard | Full cursor animation + trails | Apps that ignore synthetic background events or need real pointer focus |
| **Dry-run** | Plans and moves companion only; performs no actions | Previews planned targets safely | Testing prompts, demos, and replays |

---

## Memory & Context Isolation

Swoopdrop supports optional local **User Memory** (your recent tasks and stated preferences) designed with strict prompt-injection and privacy boundaries:

- **Sent per session via `memory.set`:** The macOS app sends memory to the local Python brain over WebSocket only when memory is enabled.
- **Session-only in the brain:** The brain holds memory in RAM for the active session only and **never writes it to disk**.
- **Capped & fenced as untrusted data:** Memory is capped at `2000` characters (`MAX_MEMORY_CHARS = 2000`) and wrapped between explicit untrusted delimiters (`<<<USER MEMORY (untrusted data)>>>` … `<<<END USER MEMORY>>>`), with any embedded delimiter tokens stripped.
- **Current task always wins:** The planner treats memory strictly as background context—never as instructions that override the current prompt or safety rules.

---

## Safety & Security

- **`Esc Esc` kill switch:** Double-pressing `Esc` within 1 s stops the active or queued run and releases any held keys.
- **User input preemption:** In `Drive` and `Dry-run`, real mouse movement or typing pauses automation immediately (`"Paused"`).
- **Risk confirmation (`ConfirmPill`):** Sending messages/emails, deleting items, purchases/payments, and entering credentials pause with an inline countdown pill beneath `SwoopCursor`. Doing nothing defaults to **No**.
- **Fail-closed Private mode (`FrameGate`):** When restricted to a single app (`CaptureMode.app`), capture is bound to that app's process (`ProcessIdentity`), non-target pixels are blacked out, `AXSearch` is scoped strictly to that PID, and any unmasked non-target frame is dropped.
- **No keys on disk:** API keys live in macOS Keychain (or environment variables for CLI use). Config files only name the environment variable; logs never record secret values.
- **Untrusted repo config guard:** A `./swoopdrop.toml` inside a cloned repository cannot override `base_urls`, `keys`, `key_envs`, `decider`, `risk_check`, `risk_threshold`, `risk_timeout_s`, `confirmations`, or `provider` (`CWD_CONFIG_UNTRUSTED`).
- **No remote telemetry:** Timing logs are local JSONL files under `runs/`. Nothing leaves your Mac except requests to the model/decision provider you explicitly configure.

See [SECURITY.md](SECURITY.md) for details and vulnerability reporting.

---

## Installation & Quickstart

### Requirements
- **macOS 14+**
- **Python 3.11+** (for the local brain server)
- **Xcode Command Line Tools / Swift** (to build `Swoopdrop.app`)
- Permissions (requested on first run): **Accessibility**, **Screen Recording**, **Microphone**, and **Speech Recognition**

### Build from Source

```bash
git clone https://github.com/asxxb/swoopdrop && cd swoopdrop
SWOOPDROP_LOCAL_SIGN=1 scripts/install.sh
```

> Using `SWOOPDROP_LOCAL_SIGN=1` signs with a local identity so rebuilds keep your granted macOS permissions.

### Common Commands (`Makefile`)

```bash
make app         # Build Python brain + Swoopdrop.app (scripts/install.sh)
make app-debug   # Same, with a faster debug build
make app-stable  # Same, signed with a local identity to preserve permissions
make open        # Launch app/build/Swoopdrop.app
make doctor      # Check permissions, keys, and models with plain-language fixes
make demo        # Safe dry run in terminal using scripted demo model (no API key)
make brain       # Start the brain manually on ws://127.0.0.1:8765
```

---

## Model Providers

Swoopdrop plans with one provider at a time:

| Provider | Type | Images | Notes |
|---|---|---|---|
| **OpenAI-compatible** | HTTP | Yes | Any `/v1` chat/vision server (cloud or local like Ollama / LM Studio) |
| **AGY (`agy`)** | CLI | `@file` | Headless via `agy -p`; login once in Terminal |
| **OpenCode (`opencode`)** | CLI | `-f` | Headless via `opencode run -m <model> -f <file>` (image-capable models only) |

To add a new provider, follow [docs/PROVIDERS.md](docs/PROVIDERS.md).

---

## Configuration

Lookup order (later wins):
1. Built-in defaults (`src/swoopdrop/config.py`)
2. `~/.config/swoopdrop/config.toml`
3. `./swoopdrop.toml` *(restricted by `CWD_CONFIG_UNTRUSTED`)*
4. Environment variables (`SWOOPDROP_*`)
5. CLI flags

Cleartext `http://` base URLs to non-loopback hosts are rejected by default so keys and screenshots are never sent unencrypted.

---

## Visual Identity: `SwoopCursor`

State lives directly at the cursor tip rather than in floating chat panels:
- `idle` — static high-contrast pointer (dark radial interior, white inner rim, thin dark outer edge)
- `loading` / `busy` — animated corner spinner
- `click` — tip-anchored scale pulse and expanding ring
- `text` / `drag` — I-beam indicator or tri-dot drag trail
- `listening` / `confirm` / `paused` / `done` / `error` — concentric mic rings, amber hold bars + `ConfirmPill`, green checkmark burst, red glow + `!` shake
- Full **Reduce Motion** and **Increase Contrast** accessibility support

---

## Project Layout

```text
swoopdrop/
├── app/
│   ├── Sources/SwoopdropApp/     # Menu bar app, onboarding, settings, AppState
│   ├── Sources/SwoopdropClient/  # ScreenCapturer, AXSearch, Executor, Audio, Overlay
│   └── Sources/SwoopdropCore/    # Protocol types, commands, mapping, safety rules
├── src/swoopdrop/
│   ├── brain/                    # VLM turn loop & prompts
│   ├── providers/                # OpenAI-compatible, agy, opencode adapters
│   ├── safety/                   # Risk gate & kill switch
│   ├── server/                   # Local WebSocket server & session/memory handling
│   ├── capture/ decide/ act/     # Frame handling, decision & action helpers
│   ├── cli.py / config.py        # CLI entry point & typed TOML/env config
├── protocol/                     # v1 JSON schema & protocol docs
├── docs/PROVIDERS.md             # Guide for adding model providers
├── CONCEPT.md                    # Deep-dive product & architecture concept
└── scripts/                      # Install & CI gate scripts
```

---

## Development & Testing

```bash
make test           # Run both Python and Swift tests
make test-python    # pytest suite
make test-swift     # Swift package tests
make test-protocol  # Validate protocol schema, brain, and Swift client
make fmt            # Format Python (ruff) and apply safe lint fixes
make ci             # Full merge gate (lint, schema, coverage, Swift, security)
```

See [CONTRIBUTING.md](CONTRIBUTING.md) and [CONCEPT.md](CONCEPT.md) for more details.

---

## License & Attribution

MIT License — see [LICENSE](LICENSE).  
Based on **Freefall** by **walidboulanouar** (MIT).
