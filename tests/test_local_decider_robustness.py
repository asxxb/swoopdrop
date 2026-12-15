"""Robustness tests for LocalDecider on edge-case inputs."""

from __future__ import annotations

import asyncio
import time

import pytest

from swoopdrop.audio.voice import INTENT_COMPLETE
from swoopdrop.decide.base import addressed_to_agent
from swoopdrop.decide.local import LocalDecider

EDGE_INPUTS = [
    ("empty", ""),
    ("whitespace", "   \t\n\r \u00a0  "),
    ("long_ascii_12k", "open " + ("note " * 2500)),
    ("long_no_spaces_12k", "a" * 12000),
    ("non_ascii_cyrillic", "открой настройки и найди письмо"),
    ("non_ascii_cjk", "请打开浏览器并搜索最新消息"),
    ("non_ascii_arabic", "افتح المتصفح وابحث عن الأخبار"),
    ("emoji_only", "😀🎉🚀✨🔥👍💡🖥️"),
    ("emoji_with_command", "open 🚀 Safari 🔥 and find 🔍 weather 🌤️"),
]


@pytest.mark.parametrize(("label", "text"), EDGE_INPUTS)
def test_local_decider_addressed_and_intent_complete_edge_inputs(label, text):
    decider = LocalDecider()
    questions = [addressed_to_agent(), INTENT_COMPLETE]

    t0 = time.perf_counter()
    answers = asyncio.run(decider.decide(questions, text=text))
    elapsed = time.perf_counter() - t0

    assert elapsed < 0.5, f"{label} took {elapsed:.3f}s"
    assert len(answers) == 2
    for expected_name, ans in zip(("addressed_to_agent", "intent_complete"), answers):
        assert ans.name == expected_name
        assert ans.kind == "predicate"
        assert ans.backend == "local"
        assert ans.probability is not None and 0.0 <= ans.probability <= 1.0
        assert ans.latency_ms >= 0.0

    # Also exercise separate single-question calls for both questions.
    t1 = time.perf_counter()
    (single_addr,) = asyncio.run(decider.decide([addressed_to_agent()], text=text))
    (single_intent,) = asyncio.run(decider.decide([INTENT_COMPLETE], text=text))
    assert (time.perf_counter() - t1) < 0.5
    assert 0.0 <= single_addr.probability <= 1.0
    assert 0.0 <= single_intent.probability <= 1.0
