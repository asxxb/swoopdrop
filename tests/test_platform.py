"""`platform` in session.create: macOS only."""

import asyncio

import pytest

from swoopdrop import instant
from swoopdrop.brain.prompt import GUIDE_PROMPT, SYSTEM_PROMPT, system_prompt
from swoopdrop.commands import parse_line
from swoopdrop.config import Config
from swoopdrop.safety.gate import SafetyGate
from swoopdrop.server.dispatch import WireGate
from swoopdrop.server.session import PLATFORMS, Session


def test_macos_prompt_and_fallback():
    mac = system_prompt(platform="macos")
    assert "operates a macOS computer" in mac and "cmd+l" in mac
    assert system_prompt(guide=True, platform="macos") == GUIDE_PROMPT
    assert system_prompt() == mac
    assert SYSTEM_PROMPT == mac
    with pytest.raises(ValueError):
        system_prompt(platform="amiga")
    assert "0-1000 grid" in system_prompt("norm1000", platform="macos")


def test_session_create_reads_the_platform():
    async def create(**extra):
        s = Session(Config(provider="fake", decider="local"))
        try:
            await s.create({"mode": "dry-run", "modes": ["dry-run"], **extra})
            return s.platform, s.brain().cfg.platform, WireGate(s, None)
        finally:
            s.tasks.close()

    platform, planner, gate = asyncio.run(create())
    assert (platform, planner, gate.platform) == (None, None, "macos")
    platform, planner, gate = asyncio.run(create(platform="macos"))
    assert (platform, planner, gate.platform) == ("macos", "macos", "macos")
    with pytest.raises(ValueError):
        asyncio.run(create(platform="beos"))
    with pytest.raises(ValueError):
        asyncio.run(create(platform=["macos"]))
    assert PLATFORMS == ("macos",)


def test_gate_rejects_unknown_platform():
    with pytest.raises(ValueError):
        SafetyGate(platform="os2")


def test_macos_gate_rules_and_navigation_shortcuts():
    mac = SafetyGate(platform="macos")
    assert mac.rule_check(parse_line("press shift+del")) is None
    assert mac.rule_check(parse_line('type "del /f /s /q *"')) is None
    assert mac.needs_risk_check(parse_line("press ctrl+l"))
    assert not mac.needs_risk_check(parse_line("press cmd+l"))


def test_instant_zoom_uses_cmd_on_macos():
    assert instant.match("zoom in", platform="macos").keys == ("cmd", "=")
    assert instant.match("zoom out", platform="macos").keys == ("cmd", "-")
