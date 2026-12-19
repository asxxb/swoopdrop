"""Task ledger: a compact record of what already happened in this task, built by code
from what actually ran and shown to the planner every turn, so it does not repeat
finished steps or retry an approach that already failed."""

from __future__ import annotations

from dataclasses import dataclass

MAX_COMMAND_CHARS = 120
MAX_FACTS = 8
MAX_FACT_CHARS = 200


@dataclass
class Entry:
    turn: int
    last_turn: int
    command: str
    ok: bool
    detail: str = ""
    count: int = 1


def classify(status: str) -> tuple[bool, str]:
    """(ok, detail) from a status such as 'ok', 'failed: screen did not change', 'error: x'."""
    s = status.strip()
    if s.lower().startswith("ok"):
        return True, ""
    return False, s


class Ledger:
    MAX_SHOWN = 14

    def __init__(self, goal: str = ""):
        self.goal = goal
        self.entries: list[Entry] = []
        self.facts: list[str] = []

    def add(self, turn: int, command: str, status: str) -> None:
        command = " ".join(command.split())[:MAX_COMMAND_CHARS]
        ok, detail = classify(status)
        last = self.entries[-1] if self.entries else None
        if last is not None and last.command == command and last.ok == ok:
            last.count += 1
            last.last_turn = turn
            return
        self.entries.append(Entry(turn, turn, command, ok, detail))

    def note(self, text: str) -> None:
        text = " ".join(text.split())[:MAX_FACT_CHARS]
        if text and text not in self.facts:
            self.facts.append(text)
            del self.facts[:-MAX_FACTS]

    def did(self, command: str) -> bool:
        """True when this exact command already ran successfully."""
        command = " ".join(command.split())[:MAX_COMMAND_CHARS]
        return any(e.ok and e.command == command for e in self.entries)

    def render(self) -> str:
        if not self.entries and not self.facts:
            return ""
        lines = ["Progress so far in this task (built from what actually ran):"]
        shown = self.entries[-self.MAX_SHOWN :]
        hidden = len(self.entries) - len(shown)
        if hidden:
            lines.append(f"  (+{hidden} earlier steps not shown)")
        for e in shown:
            when = f"turn {e.turn}" if e.last_turn == e.turn else f"turns {e.turn}-{e.last_turn}"
            times = f" x{e.count}" if e.count > 1 else ""
            result = "ok" if e.ok else "NOT DONE"
            why = f" ({e.detail})" if e.detail and not e.ok else ""
            lines.append(f"  {when}: {e.command}{times} -> {result}{why}")
        worked = {e.command for e in self.entries if e.ok}
        failed = sorted({e.command for e in self.entries if not e.ok and "stale_target" not in e.detail} - worked)
        if failed:
            lines.append("Approaches that did not work (do not repeat unchanged): " + "; ".join(failed[:6]))
        if self.facts:
            lines.append("Facts to keep: " + " | ".join(self.facts))
        if self.entries:
            lines.append("Do not redo a step marked ok unless the screen shows it was undone.")
        return "\n".join(lines)
