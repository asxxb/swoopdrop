# Swoopdrop: Product & Architecture Concept

> A macOS cursor companion that sees your screen, hears you on-device, and acts alongside you—without taking over your mouse.

---

## 1. Core Thesis

Most computer-use agents hijack the user's cursor, stream everything indiscriminately, require vendor lock-in, and burn resources while idle. **Swoopdrop** is designed around four opposing principles:

1. **Your real cursor stays yours.** An on-screen companion (`SwoopCursor`) flies, points, clicks, types, and guides visually while your own pointer remains free (`Background` and `Guide` modes), only sharing foreground control when you explicitly allow `Drive`.
2. **Privacy by construction.** Speech recognition runs strictly on-device (`SFSpeechRecognizer` with `requiresOnDeviceRecognition = true`), screen capture starts only on demand and stops at idle, password fields are skipped in Accessibility scans, and `Private` mode masks everything outside one selected app.
3. **Bring your own model.** Any OpenAI-compatible chat/vision endpoint (`Base URL`, `/models` discovery, single Keychain API key) powers planning—cloud or local—with no vendor-specific provider lock-in.
4. **Hard physical safety.** An event-tap kill switch (`Esc Esc`), input yield detection (`InputArbiter`), and a timed `ConfirmPill` gate before risky actions (sending, deleting, paying, entering passwords) remain enforceable regardless of what a model outputs.

---

## 2. How Swoopdrop Works (End-to-End Flow)

```text
  Trigger: Hold ⌃Space anywhere (or ⇧⌘Space / menu-bar icon)
        │
        ▼
  On-Device Speech (Audio.swift: SFSpeechRecognizer)
   └─ Streams partial transcript to overlay; sends final text + pointer point on key release
        │
        ▼
  Zero-Latency Router (instant.py / AppState)
   ├─ Deterministic instant command ("scroll down", "zoom", "open …") ──► Execute directly (no LLM)
   └─ Natural language task ──► Wake capture + AXSearch on target app
                                      │
                                      ▼
                       Local Brain Loop (ws://127.0.0.1:<port>)
                        ├─ Sends 1 masked frame + AX element table (#1, #2…) + cursor point
                        ├─ VLM chooses next step: press #N / click / type / drag / draw / say / done
                        │
                        ▼
                 Safety Gate (safety/gate.py + ConfirmPill)
                  └─ If risky & confirm enabled: pause with countdown ("Now" / Esc -> default No)
                        │
                        ▼
                 Execute on macOS (Executor.swift / SwoopCursor Overlay)
                  ├─ Guide: fly cursor, outline elements, draw arrows/labels, show answer
                  ├─ Background: AXPress / AXValue / scoped events + verify local pixel change
                  └─ Drive: real mouse/keyboard events, yielding immediately if user moves/types
                        │
                        ▼
                 Done / Stop ──► Return to static idle (0% overlay timer, capture stops ~15 s later)
```

---

## 3. Execution Modes & Safety Model

### Four Modes
| Mode | Cursor & Input | Screen Effects | Best Used For |
|---|---|---|---|
| **Guide** | Never clicks or types | `SwoopCursor` points; draws boxes, arrows, labels, answers | Learning where a setting lives or answering questions on screen |
| **Background** *(default)* | Real pointer never moves; uses Accessibility (`AXPress`, element text) and scoped app events | `SwoopCursor` flies to target, animates `.click`/`.text`/`.drag` | Running everyday tasks in an app while you keep working elsewhere |
| **Drive** | Uses real foreground mouse and keyboard | Full cursor animation + trails | Apps that ignore synthetic background events or require real pointer focus |
| **Dry-run** | Plans and moves companion only; acts on nothing | Visualizes planned targets cleanly | Testing prompts, replaying, and safe demos |

### Non-Negotiable Safety Guarantees
- **`Esc Esc` kill switch** (`InputTap.swift`, `safety/killswitch.py`): Installed for the entire session so double-pressing `Esc` halts any active or queued command even from idle.
- **User input preemption** (`InputArbiter`, `PointerTolerance`): In `Drive` and `Dry-run`, real user mouse movement (`Standard`, `Sensitive`, or `Assistive` drift threshold) or typing pauses automation immediately (`"Paused"`).
- **Risk confirmation (`ConfirmPill`)**: High-risk actions (sending, deleting, purchasing, paying, password entry) raise an inline countdown pill beneath `SwoopCursor`. Choosing nothing defaults to **No** (refused) when the timer expires.
- **Fail-closed Private mode (`FrameGate`)**: When set to `CaptureMode.app`, `ScreenCapturer` restricts capture to the chosen app's bound process (`ProcessIdentity`), blacks out non-target regions, restricts `AXSearch` strictly to that PID, and drops any frame containing unmasked non-target pixels.
- **Stagnation & verification guards**: Background clicks prefer deterministic `AXPress` (`press #N`), check frontmost requirements for coordinate fallbacks, compare local pixels around the click point (excluding the cursor) before claiming success, and abort after repeated no-op clicks.

---

## 4. Visual Identity: `SwoopCursor` as the Primary UI

Instead of separating status into floating chat panels, Swoopdrop places state directly at the cursor tip:

- **Shared Silhouette**: `SwoopCursorShape` (`584 × 554` design coordinate nose geometry) drives the on-screen companion (`SwoopCursor.swift`), the macOS `AppIcon.icns` (`make_icon.swift`), in-app brand marks (`DropMark`), and the monochrome menu-bar template (`StatusIcon`, `isTemplate = true`, no glow).
- **High-Contrast Legibility**: Dark radial interior, luminous white inner rim, and thin dark outer edge ensure visibility over both white documents and dark editors.
- **Clock-Driven State Cues** (`BuddyView` + `Overlay.swift`):
  - `idle` / `normal` — static pointer; 60 Hz overlay timer stops completely when settled
  - `loading` (Thinking) / `busy` (Waiting / `wait`) — corner spinner animated off `effectTime`
  - `click` — tip-anchored scale pulse and single expanding ring (`clickPhase`)
  - `text` (Typing) / `drag` (Dragging) — I-beam / tri-dot drag trail
  - `listening` / `confirm` / `paused` / `done` / `error` — concentric mic rings, amber hold bars + `ConfirmPill`, green burst + checkmark, red glow + `!` shake
- **Accessibility**: Full `Reduce Motion` (no flight arcs/trails, static rings) and `Increase Contrast` support, plus screen-edge clipping without ever shifting the cursor hotspot `tip`.

---

## 5. System Architecture

| Layer | Language / Location | Responsibilities |
|---|---|---|
| **macOS Shell & UI** | Swift (`app/Sources/SwoopdropApp/`) | Menu-bar item (`main.swift`), command popover/panel (`PopoverView.swift`), settings (`SettingsView.swift`), onboarding & disclosure (`OnboardingView.swift`, `ShareView.swift`), `AppState` lifecycle |
| **Client Engine & Overlay** | Swift (`app/Sources/SwoopdropClient/`) | `ScreenCapturer` (`Capture.swift`), `AXSearch` (`LiveSupport.swift`), `Executor` (`Executor.swift`, `AX.swift`, `EventPoster.swift`), on-device `OnDeviceSpeechRecognizer` (`Audio.swift`), `InputTap`, Keychain secrets (`KeychainWrite.swift`), `OverlayController` & `DrawOverlayController` |
| **Pure Core Domain** | Swift (`app/Sources/SwoopdropCore/`) | Command grammar (`Commands.swift`), wire types (`Protocol.swift`), display/image mapping (`Mapping.swift`), shortcuts (`Shortcuts.swift`), safety rules (`Safety.swift`), drawing parser (`Draw.swift`, `DrawGeometry.swift`) |
| **Local Brain Server** | Python (`src/swoopdrop/`) | WebSocket server (`server/session.py`, `server/dispatch.py`), VLM turn loop & prompts (`brain/loop.py`, `brain/prompt.py`), safety classifier (`safety/gate.py`), instant command router (`instant.py`), redaction (`redact.py`), OpenAI-compatible client (`providers/openai_compatible.py`) |

Key architectural properties:
- **Zero-idle design**: At connected rest with the mic closed, Swift overlay timers stop (`0.0%` CPU), `OverlayPanel` orders out when empty, and `ScreenCapturer` turns off ~15 s after task/voice end.
- **Process & key boundary**: The API key never lives in Python config files or telemetry; Swift stores it in macOS Keychain (`BrainLaunch.apiKeyAccount`) and injects it only into the spawned local brain process environment.

---

## 6. UI Simplification Roadmap (Before Redesign)

The current codebase retains scaffolding from earlier iterations that should be trimmed before investing in a visual UI redesign:

### Target Surface Architecture (3 Surfaces)
1. **Floating Command Bar** *(replacing the dense Popover cards)*
   - Compact Spotlight-style prompt input + hold-to-talk trigger (`⌃Space`).
   - Mode pill (`Guide` · `Background` · `Drive` · `Dry-run`) and active `Private: [App]` indicator.
   - Single inline status row (`Now` + `Stop`) when running.
2. **Unified On-Screen Companion** *(consolidating duplicate answer UIs)*
   - `SwoopCursor` + one pill/card system below it for step state, confirmation countdowns, Guide annotations, and final written answers (with `Copy` / `Insert`), eliminating competing answer surfaces across `PopoverView`, `NoteCard`, and `AnswerCard`.
3. **Lean First-Run Setup & Settings**
   - **3-step Setup** *(cutting the 7-step animated wizard in `OnboardingView`, `OnboardingArt`, `OnboardingStyle`)*:
     1. Endpoint (`Base URL`, Keychain `API Key`, `Model` + `Demo` option)
     2. Disclosure & `Private mode` choice
     3. Permissions (`Accessibility`, `Screen Recording`, `Microphone`, `Speech Recognition`)
   - **4-tab Settings** *(cutting duplicate `Brain` sections, `About` tab, and `HistoryView`)*:
     - `Models` (Brain launch + endpoint)
     - `Privacy` (`Private mode`, permissions, capture visibility)
     - `Safety` (risky confirmation, countdown, `Drive` consent, pointer tolerance)
     - `General` (default mode, speed, shortcuts, voice language, login item)

### Specific Cuts to Make Before Redesigning
- **Onboarding art & practice sandbox** (`OnboardingArt.swift`, `OnboardingStyle.swift`, `PracticeStage`): ~1,200+ Swift lines tightly bound to the 7-step layout.
- **Release-bundled dev harnesses** (`Shots.swift`, `OnboardingRender.swift`, `SelfTest.swift` flags inside `SwoopdropApp`): ~384 lines of hardcoded sample fixtures that break on any view refactor; keep `FixtureApp` only as the E2E test target.
- **`HistoryView` 6-clock telemetry chart** (`HistoryView.swift`): Developer latency waterfall (`See/Send/Think/Act/App/Check`) exposed as a full split-pane window; keep JSONL logs for debugging and show only lightweight recent history if needed.
- **Secondary low-value toggles**: Spoken TTS replies (`Speech.swift`), idle cursor-following, custom `Memory` UI (`~/.swoopdrop/memory.json`), and the redundant extra `Stop` shortcut alongside `Esc Esc`.
