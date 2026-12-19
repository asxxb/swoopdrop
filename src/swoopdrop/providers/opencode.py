"""OpenCode provider: runs `opencode run` headless with the frame attached via -f."""

from __future__ import annotations

import asyncio
import os
import re
import shutil
import tempfile
from typing import AsyncIterator, Sequence

from ..commands import model_space
from ..redact import redact
from .._http import Frame, Message, ProviderError, StreamTiming, ToolSpec

# An image-capable free model from `opencode models`; "default" in a spec maps here.
DEFAULT_MODEL = "opencode/nemotron-3.5-super-vl-free"

GUARD = (
    "You are a screen-understanding model. The screenshot(s) are attached as files: "
    "read ONLY those images, nothing else. Do NOT run shell commands, write or modify "
    "any files, or browse the web. Reply with the answer only, in exactly the format requested.\n\n"
)

_ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")


def find_opencode() -> str | None:
    home = os.path.expanduser("~")
    return shutil.which("opencode") or next(
        (p for p in (f"{home}/.opencode/bin/opencode", f"{home}/.local/bin/opencode") if os.path.exists(p)), None
    )


def clean(text: str) -> str:
    """Drop colour codes and the '> build · model' header line opencode prints first."""
    text = _ANSI.sub("", text).strip()
    lines = text.splitlines()
    if lines and lines[0].lstrip().startswith(">"):
        lines = lines[1:]
    return "\n".join(lines).strip()


def endpoint_down(text: str) -> bool:
    """True when opencode reports that its endpoint is unavailable."""
    return "endpoint is unavailable" in text.lower()


class EndpointDown(Exception):
    """opencode printed that its endpoint is unavailable."""


async def collect(proc: asyncio.subprocess.Process, timeout: float) -> tuple[bytes, bytes]:
    """Read stdout and stderr to the end while the process runs; raises asyncio.TimeoutError."""
    out_buf: list[bytes] = []
    err_buf: list[bytes] = []

    async def pump(stream, buf):
        seen = ""
        while True:
            chunk = await stream.read(4096)
            if not chunk:
                return
            buf.append(chunk)
            seen = (seen + chunk.decode(errors="replace"))[-400:]
            if endpoint_down(seen):
                raise EndpointDown()

    await asyncio.wait_for(
        asyncio.gather(pump(proc.stdout, out_buf), pump(proc.stderr, err_buf), proc.wait()),
        timeout=timeout,
    )
    return b"".join(out_buf), b"".join(err_buf)


class OpenCodeProvider:
    supports_images = True
    supports_audio_in = False
    vendor = "opencode"

    def __init__(self, model: str = ""):
        self.model = DEFAULT_MODEL if model in ("", "default") else model
        self.name = f"opencode:{self.model}"
        self.timing = StreamTiming()
        self.coordinate_space = model_space(self.model)

    async def stream(
        self,
        messages: list[Message],
        *,
        images: Sequence[Frame] = (),
        tools: Sequence[ToolSpec] = (),
        max_tokens: int = 800,
    ) -> AsyncIterator[str]:
        exe = find_opencode()
        if not exe:
            raise ProviderError("opencode is not installed")
        self.timing = StreamTiming()
        with tempfile.TemporaryDirectory(prefix="swoopdrop-oc-") as tmp:
            os.chmod(tmp, 0o700)
            files: list[str] = []
            for i, f in enumerate(images):
                name = f"frame{i}.jpg"
                with open(os.path.join(tmp, name), "wb") as fh:
                    fh.write(f.jpeg)
                files += ["-f", name]
            body = "\n\n".join(f"[{m.role}]\n{m.content}" for m in messages)
            cmd = [exe, "run", "-m", self.model, GUARD + body, *files]
            proc = await asyncio.create_subprocess_exec(
                *cmd, cwd=tmp,
                stdin=asyncio.subprocess.DEVNULL,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.PIPE,
            )
            try:
                out, err = await collect(proc, 90)
            except asyncio.TimeoutError:
                proc.kill()
                raise ProviderError("opencode timed out")
            except EndpointDown:
                proc.kill()
                raise ProviderError("OpenCode's free endpoint is unavailable right now. Try again later or switch provider.")
        if proc.returncode != 0:
            msg = redact(err.decode(errors="replace") + out.decode(errors="replace"))
            low = msg.lower()
            if "429" in low or "rate limit" in low or "limit reached" in low or "quota" in low:
                raise ProviderError("OpenCode's free daily limit was reached. Wait a while or switch provider.")
            raise ProviderError(f"opencode error: {msg[:200]}")
        text = clean(out.decode(errors="replace"))
        if not text:
            raise ProviderError("opencode returned no output")
        self.timing.mark_token()
        yield text
        self.timing.mark_done()


def create(model: str, config, vendor: str = "opencode") -> OpenCodeProvider:
    return OpenCodeProvider(model)
