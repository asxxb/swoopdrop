"""Decider registry (local offline heuristic only)."""

from __future__ import annotations

from ..config import Config, split_spec
from .base import Answer, Decider, Question
from .local import LocalDecider, create

__all__ = ["get_decider", "Answer", "Decider", "Question", "DECIDERS", "LocalDecider"]

DECIDERS: dict[str, str] = {
    "local": "local",
    "heuristic": "local",
    "none": "local",
    "vision": "vision",
}


def get_decider(spec: str, config: Config | None = None) -> Decider:
    config = config or Config()
    kind, rest = split_spec(spec)
    if kind not in DECIDERS:
        raise ValueError(f"unknown decider {kind!r}; known: {', '.join(sorted(DECIDERS))}")
    if DECIDERS[kind] == "vision":
        from .vision import create as create_vision

        return create_vision(rest, config)
    return create(rest, config)
