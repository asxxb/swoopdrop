"""Health checks for the CLI providers (agy, opencode). Each returns (status line, fix or None).
They never send a model request: `agy -p "/usage"` and `opencode models` are local or free calls."""

from __future__ import annotations

import subprocess

from .providers.agy import find_agy
from .providers.opencode import DEFAULT_MODEL, find_opencode


def _run(cmd: list[str], timeout: float = 20.0) -> tuple[int | None, str]:
    try:
        p = subprocess.run(
            cmd, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL
        )
    except (OSError, subprocess.TimeoutExpired):
        return None, ""
    return p.returncode, (p.stdout or "") + (p.stderr or "")


def check_agy() -> tuple[str, str | None]:
    exe = find_agy()
    if not exe:
        return "not installed", "Install the Antigravity CLI from Swoopdrop's model step, or run Google's installer."
    # `/usage` answers instantly without a model call, and it needs a signed-in account.
    code, out = _run([exe, "-p", "/usage"])
    if code is None:
        return "installed, no answer in 20 s", "agy did not answer: run `agy` in Terminal and check it starts."
    if "Authentication required" in out or "authentication required" in out:
        return "installed, not signed in", "Sign in: open Swoopdrop's model step and click Sign in with Google, or run `agy`."
    if "Weekly Limit Remaining" in out:
        return "ready (usage readable)", None
    return "installed, unexpected output", (
        "agy's `/usage` output changed. Swoopdrop's usage bar and sign-in check may need an update."
    )


def check_opencode() -> tuple[str, str | None]:
    exe = find_opencode()
    if not exe:
        return "not installed", "Install OpenCode (see docs/PROVIDERS.md), then run `swoopdrop doctor` again."
    code, out = _run([exe, "models"])
    if code != 0:
        return "installed, `opencode models` failed", "Run `opencode models` in Terminal and check the error."
    model = DEFAULT_MODEL.split("/", 1)[-1]
    if model not in out:
        return f"installed, default model {DEFAULT_MODEL} not listed", (
            f"OpenCode no longer lists {DEFAULT_MODEL}. Pick another image-capable free model "
            "from `opencode models` and update DEFAULT_MODEL in providers/opencode.py."
        )
    return f"ready (default model {DEFAULT_MODEL} listed)", None
