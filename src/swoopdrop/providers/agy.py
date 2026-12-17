"""Antigravity CLI (agy) provider: runs `agy -p` headless with the frame attached via @file."""

from __future__ import annotations

import asyncio
import os
import shutil
import tempfile
from typing import AsyncIterator, Sequence

from ..commands import model_space
from ..redact import redact
from .._http import Frame, Message, ProviderError, StreamTiming, ToolSpec

GUARD = (
    "You are a screen-understanding model. The screenshot(s) are attached as @file "
    "references below: read ONLY those image files, nothing else. Do NOT run shell "
    "commands, write or modify any files, or browse the web. "
    "Reply with the answer only, in exactly the format requested.\n\n"
)


def find_agy() -> str | None:
    return shutil.which("agy") or (
        os.path.expanduser("~/.local/bin/agy")
        if os.path.exists(os.path.expanduser("~/.local/bin/agy"))
        else None
    )


class AgyProvider:
    supports_images = True
    supports_audio_in = False
    vendor = "agy"

    def __init__(self, model: str = ""):
        self.model = model
        self.name = f"agy:{model or 'default'}"
        self.timing = StreamTiming()
        # agy routes to Gemini models, which point on a 0-1000 grid.
        self.coordinate_space = model_space("google/gemini-3.5-flash")

    async def stream(
        self,
        messages: list[Message],
        *,
        images: Sequence[Frame] = (),
        tools: Sequence[ToolSpec] = (),
        max_tokens: int = 800,
    ) -> AsyncIterator[str]:
        agy = find_agy()
        if not agy:
            raise ProviderError("agy is not installed")
        self.timing = StreamTiming()
        with tempfile.TemporaryDirectory(prefix="swoopdrop-agy-") as tmp:
            os.chmod(tmp, 0o700)
            refs = []
            for i, f in enumerate(images):
                name = f"frame{i}.jpg"
                with open(os.path.join(tmp, name), "wb") as fh:
                    fh.write(f.jpeg)
                refs.append(f"@{name}")
            body = "\n\n".join(f"[{m.role}]\n{m.content}" for m in messages)
            prompt = GUARD + body + ("\n\nImage(s): " + " ".join(refs) if refs else "")
            cmd = [agy, "-p", prompt]
            if self.model and self.model != "default":
                cmd += ["--model", self.model]
            proc = await asyncio.create_subprocess_exec(
                *cmd, cwd=tmp,
                stdin=asyncio.subprocess.DEVNULL,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.PIPE,
            )
            try:
                out, err = await asyncio.wait_for(proc.communicate(), timeout=90)
            except asyncio.TimeoutError:
                proc.kill()
                raise ProviderError("agy timed out")
        if proc.returncode != 0:
            raise ProviderError(f"agy error: {redact(err.decode(errors='replace'))[:200]}")
        text = out.decode(errors="replace").strip()
        if not text:
            raise ProviderError("agy returned no output")
        self.timing.mark_token()
        yield text
        self.timing.mark_done()


def create(model: str, config, vendor: str = "agy") -> AgyProvider:
    return AgyProvider(model)