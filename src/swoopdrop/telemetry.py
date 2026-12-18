"""Local-only JSONL log of timings and events. Nothing ever leaves the machine.

One file per session under `runs/`. Each line is a JSON object with `t`
(session seconds), `type` and fields. Frames are not stored, only their
sizes and timestamps. Typed text is stored, so treat runs/ as private.
"""

from __future__ import annotations

import json
import os
import time
import uuid
from collections.abc import Iterator
from pathlib import Path
from typing import Any

from .clock import SessionClock


MAX_RUN_FILES = 30
MAX_RUN_BYTES = 50 * 1024 * 1024


def prune_runs(runs_dir: str | Path, keep: Path | None = None,
               max_files: int = MAX_RUN_FILES, max_bytes: int = MAX_RUN_BYTES) -> int:
    """Delete the oldest *.jsonl run logs until at most `max_files` files and `max_bytes`
    bytes remain. Never touches `keep` (this session's file) or anything that is not a
    plain .jsonl file. Returns how many files were deleted."""
    d = Path(runs_dir)
    try:
        files = [p for p in d.glob("*.jsonl") if p.is_file() and not p.is_symlink() and p != keep]
        files.sort(key=lambda p: p.stat().st_mtime)  # oldest first
    except OSError:
        return 0
    sizes = {}
    for p in files:
        try:
            sizes[p] = p.stat().st_size
        except OSError:
            sizes[p] = 0
    total = sum(sizes.values()) + (keep.stat().st_size if keep is not None and keep.exists() else 0)
    count = len(files) + (1 if keep is not None else 0)
    removed = 0
    for p in files:
        if count <= max_files and total <= max_bytes:
            break
        try:
            p.unlink()
        except OSError:
            continue
        total -= sizes[p]
        count -= 1
        removed += 1
    return removed


class Telemetry:
    def __init__(self, runs_dir: str | Path, clock: SessionClock, session_id: str | None = None, enabled: bool = True):
        self.clock = clock
        self.session_id = session_id or time.strftime("%Y%m%d-%H%M%S-") + uuid.uuid4().hex[:6]
        self.enabled = enabled
        self.path: Path | None = None
        self._fh = None
        if enabled:
            d = Path(runs_dir)
            # Typed text lands here: a new runs dir and every log are owner-only.
            # An existing dir keeps the mode its owner gave it.
            d.mkdir(mode=0o700, parents=True, exist_ok=True)
            self.path = d / f"{self.session_id}.jsonl"
            fd = os.open(self.path, os.O_CREAT | os.O_APPEND | os.O_WRONLY, 0o600)
            self._fh = os.fdopen(fd, "a", encoding="utf-8")
            prune_runs(d, keep=self.path)

    def event(self, type_: str, **fields: Any) -> None:
        if not self._fh:
            return
        rec = {"t": round(self.clock.now(), 4), "type": type_, **fields}
        self._fh.write(json.dumps(rec, default=str) + "\n")
        self._fh.flush()

    def close(self) -> None:
        if self._fh:
            self._fh.close()
            self._fh = None


class RunRecordError(ValueError):
    def __init__(self, line: int, message: str, *, unterminated: bool = False) -> None:
        super().__init__(f"line {line}: {message}")
        self.unterminated = unterminated


def iter_run(path: str | Path) -> Iterator[dict[str, Any]]:
    """Read events in order, identifying a possibly interrupted final write."""
    with Path(path).open("rb") as fh:
        for lineno, row in enumerate(fh, 1):
            if not row.strip():
                continue
            unterminated = not row.endswith(b"\n")
            # Decode each record separately so a partial UTF-8 sequence at EOF
            # does not prevent earlier records from being read.
            try:
                line = row.decode("utf-8")
            except UnicodeDecodeError as exc:
                raise RunRecordError(
                    lineno,
                    "invalid UTF-8",
                    unterminated=unterminated and exc.reason == "unexpected end of data",
                ) from None
            try:
                record = json.loads(line)
            except json.JSONDecodeError:
                raise RunRecordError(lineno, "invalid JSON record", unterminated=unterminated) from None
            if not isinstance(record, dict) or not isinstance(record.get("type"), str):
                raise RunRecordError(lineno, "expected an event object with a string type")
            yield record


def read_run(path: str | Path) -> list[dict[str, Any]]:
    return list(iter_run(path))
