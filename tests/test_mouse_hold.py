import asyncio

from swoopdrop.act.events import HeldState, plan_events, release_all
from swoopdrop.act.mapping import Mapping
from swoopdrop.commands import Command, Rejected, parse_line
from swoopdrop.decide.local import LocalDecider
from swoopdrop.safety.gate import SafetyGate

M = Mapping(1280, 800, 0, 0, 1440, 900)


def test_mouse_hold_drag_release_parse():
    for line in ("move 640 400", "hold mouse left", "release mouse"):
        assert isinstance(parse_line(line, width=1280, height=800), Command)


def test_mouse_hold_drag_release_events():
    held = HeldState()
    assert plan_events(parse_line("hold mouse"), M, held)[0].kind == "mouse_down"
    assert held.describe() == "mouse:left"
    assert plan_events(parse_line("hold mouse"), M, held) == []
    assert plan_events(parse_line("move 100 100"), M, held)[0].kind == "mouse_drag"
    up = plan_events(parse_line("release mouse"), M, held)
    assert up[0].kind == "mouse_up" and "cursor" in up[0].describe()
    assert plan_events(parse_line("move 100 100"), M, held)[0].kind == "mouse_move"
    plan_events(parse_line("hold mouse right"), M, held)
    assert [e.kind for e in release_all(held)] == ["mouse_up"]
    assert isinstance(parse_line("hold mouse sideways"), Rejected)


def test_mouse_hold_is_risk_checked():
    verdict = asyncio.run(SafetyGate(LocalDecider()).check(parse_line("hold mouse")))
    assert verdict.action == "allow"
