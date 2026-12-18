# Adding a model provider

Swoopdrop plans with one provider at a time. A provider is a Python adapter in the brain
plus a Swift entry in the app. AGY (`agy`) and OpenCode (`opencode`) are the reference
implementations of a CLI provider; the OpenAI-compatible one is the reference for an HTTP provider.

## 1. Python: the adapter

Create `src/swoopdrop/providers/<name>.py`:

- A class with `supports_images`, `supports_audio_in`, `vendor`, `name`, `timing`
  (a `StreamTiming`), `coordinate_space` and
  `async def stream(messages, *, images=(), tools=(), max_tokens=800)` that yields text.
- `create(model, config, vendor="<name>")` returning the instance.
- Frames are JPEG bytes (`frame.jpeg`), not data URLs.
- CLI providers: write frames into a private temp dir (mode 0700), run the CLI from that dir
  with `stdin=DEVNULL`, wrap `communicate()` in `asyncio.wait_for(..., 90)`, then strip any
  header or colour codes the CLI prints. CLIs return the whole answer at once, so yield one chunk.
- Put a guard at the start of the prompt: read only the attached images, run no commands,
  write no files, answer only in the requested format.
- Never put a key, token or login URL in an error message. `ProviderError` redacts, but do not rely on it.
- Turn known failures (rate limit, not installed, not signed in) into short messages a user can act on.

Register it:

- `src/swoopdrop/providers/__init__.py`: add it to `VENDORS`.
- `src/swoopdrop/cli.py`: add it to `_key_vendor` (if it needs no API key) and to `APP_PROVIDERS`.
- Add a health check to `src/swoopdrop/cli_checks.py` (`check_<name>()` returning `(status, fix or None)`)
  and list it in `cmd_doctor`. It must not send a model request. Run `swoopdrop doctor` to see it.

## 2. Swift: the app

- `app/Sources/SwoopdropCore/<Name>CLI.swift`: `spec` (for example `"<name>:default"`),
  `candidates(home:)` and `find()`. Pure, no I/O beyond the injected file check.
- `BrainLaunch.spec(...)` and `deciderArguments(...)`: add the flag.
- `AppState`: a persisted `use<Name>` flag, included in `providerSpec`, in the
  "no base URL / no key" condition of `brain.ensure(...)`, and cleared by every other provider's
  "use" action.
- `ProviderCatalog` (`ProviderOption.swift`): one entry. Set `dataRecipient` honestly: who receives
  screenshots. Add it to `all` in display order.
- `OnboardingView`: `providerState`, `providerContent`, `selectedProviderID` and a
  `<name>Setup` view. The header constellation adds a node for it automatically.
- `Disclosure` and `ModelChoice`: add the recipient text and make sure the "needs an API key"
  check does not block Continue for a keyless provider.

## 3. Tests (required)

- Provider unit tests with `FakeProvider`-style stubs: normal reply, garbage reply, error exit,
  timeout, header stripping.
- Swift tests for the catalog entry, `BrainLaunch.spec`, `Disclosure` and `ModelChoice`.
- Run: `.venv/bin/pytest -q` and `app/scripts/test.sh --disable-xctest --no-parallel`.

## 4. Verify by hand (the tests cannot)

1. The CLI works headless from Terminal with a screenshot attached.
2. Select it in onboarding; the data line names the right recipient.
3. Run one real task end to end; check the run log in
   `~/Library/Application Support/Swoopdrop/runs/`.
4. Restart the brain after any Python change: it reads its files only at start.

## Known provider behaviour

| Provider | Headless | Images | Notes |
|---|---|---|---|
| agy | `agy -p` | `@file` in the prompt | Login prints a URL and waits for a pasted code on stdin; accounts can be refused as ineligible. |
| opencode | `opencode run -m <model> -f <file>` | `-f`, image-capable models only | Free models have a daily limit and may use prompts to improve the model. |
| freebuff | none (interactive only) | n/a | Shown as "coming soon" until it has a headless mode. |
