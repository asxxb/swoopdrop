"""Robustness tests for LocalDecider on edge-case inputs."""

from __future__ import annotations

import asyncio
import time

import pytest

from swoopdrop.decide.base import needs_replan, risk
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
def test_local_decider_risk_and_replan_edge_inputs(label, text):
    decider = LocalDecider()
    questions = [risk(), needs_replan()]

    t0 = time.perf_counter()
    answers = asyncio.run(decider.decide(questions, text=text))
    elapsed = time.perf_counter() - t0

    assert elapsed < 0.5, f"{label} took {elapsed:.3f}s"
    assert len(answers) == 2
    assert answers[0].name == "risk" and answers[0].kind == "score"
    assert answers[0].score is not None and 0.0 <= answers[0].score <= 4.0
    assert answers[1].name == "needs_replan" and answers[1].kind == "predicate"
    assert answers[1].probability is not None and 0.0 <= answers[1].probability <= 1.0
