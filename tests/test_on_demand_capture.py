"""Tests for on-demand screen capture, first-frame wait, grace period, and no-capture instant commands."""

import asyncio
import json
from contextlib import asynccontextmanager
from io import BytesIO

import pytest
from PIL import Image

from ws_test_server import socket_dir, ws_connection

from swoopdrop.config import Config
from swoopdrop.server import Hub
from swoopdrop.server.session import HEADER


def _frame(seq: int = 1, color: str = "white") -> bytes:
    buf = BytesIO()
    Image.new("RGB", (128, 96), color).save(buf, "JPEG")
    return HEADER.pack(1, 0.5 + seq * 0.01, seq) + buf.getvalue()


async def _send(ws, kind: str, **data) -> None:
    await ws.send(json.dumps(dict(type=kind, data=data)))


async def _until(ws, kind: str, timeout: float = 3.0, **fields) -> dict:
    async with asyncio.timeout(timeout):
        while True:
            event = json.loads(await ws.recv())
            data = event["data"]
            if event["type"] == kind and fields.items() <= data.items():
                return data


@asynccontextmanager
async def _open_session(**cfg_kw):
    cfg = Config(provider="fake:demo", decider="local", stt="fake:search", **cfg_kw)
    hub = Hub(cfg)
    with socket_dir() as tmp:
        async with ws_connection(hub.websocket, tmp + "/ws") as ws:
            await _send(
                ws,
                "session.create",
                mode="dry-run",
                modes=["dry-run", "background", "drive"],
                drive_consent=True,
                displays=[dict(id=7, width_pt=64, height_pt=48, scale=2, origin=[0, 0])],
            )
            await _until(ws, "session.created")
            await _until(ws, "computer.label.updated", label="Listening")
            s = next(iter(hub.sessions))
            yield ws, s


def test_session_open_does_not_require_frames_and_first_turn_waits():
    async def run():
        async with _open_session(first_frame_timeout_s=0.5, capture_idle_s=0.05) as (ws, s):
            assert s.ring.newest() is None
            assert not s._capturing_requested

            # Task begins -> brain requests capture, planner waits until first frame arrives.
            await _send(ws, "input.text.append", text="show me a dry run")
            cap = await _until(ws, "media.capture", active=True)
            assert cap == {"active": True}
            await asyncio.sleep(0.05)
            assert s.job is not None and not s.job.done()  # waiting for first frame

            await ws.send(_frame(1))
            cmds = await _until(ws, "computer.commands")
            c = cmds["cmds"][0]
            await _send(
                ws,
                "computer.command.results",
                results=[dict(cmd_id=c["cmd_id"], at=1.0, ok=True, error="")],
            )
            while True:
                ev = json.loads(await ws.recv())
                if ev["type"] == "computer.commands":
                    cmd = ev["data"]["cmds"][0]
                    await _send(
                        ws,
                        "computer.command.results",
                        results=[dict(cmd_id=cmd["cmd_id"], at=1.0, ok=True, error="")],
                    )
                elif ev["type"] == "task.updated" and ev["data"]["state"] == "done":
                    break

            # Grace period expires -> brain stops capture and drops frame ring buffer.
            stopped_cap = await _until(ws, "media.capture", active=False)
            assert stopped_cap == {"active": False}
            assert s.ring.newest() is None

    asyncio.run(run())


def test_first_planner_turn_times_out_with_clear_error():
    async def run():
        async with _open_session(first_frame_timeout_s=0.05) as (ws, s):
            await _send(ws, "input.text.append", text="show me a dry run")
            await _until(ws, "media.capture", active=True)
            err = await _until(ws, "error")
            assert "no frames captured" in err["message"].lower()

    asyncio.run(run())


def test_observe_requests_capture_and_grace_period_drops_ring():
    async def run():
        async with _open_session(first_frame_timeout_s=0.5, capture_idle_s=0.06) as (ws, s):
            obs_task = asyncio.create_task(s.call("observe"))
            await _until(ws, "media.capture", active=True)
            await ws.send(_frame(2))
            shot = await asyncio.wait_for(obs_task, 1.0)
            assert shot["seq"] == 2
            assert s.ring.newest() is not None

            # Still warm briefly before grace expires.
            await asyncio.sleep(0.02)
            assert s.ring.newest() is not None

            # Audio chunk extends/reschedules idle timer, then stops after grace.
            await ws.send(HEADER.pack(2, 0, 1) + b"\x00\x00" * 40)
            await _send(ws, "input.audio.end")
            await _until(ws, "error", code="audio")
            stopped_cap = await _until(ws, "media.capture", active=False)
            assert stopped_cap == {"active": False}
            assert s.ring.newest() is None

    asyncio.run(run())


def test_instant_commands_work_without_capture(monkeypatch):
    monkeypatch.setattr("swoopdrop.server.session.get_provider", lambda *_: (_ for _ in ()).throw(AssertionError("model")))

    async def run():
        async with _open_session(first_frame_timeout_s=0.1) as (ws, s):
            for text, extra, expected_prefix in [
                ("scroll down", {}, "scroll 64 48 0 360"),
                ("next tab", {}, "press control+tab"),
                ("zoom in", {}, "press cmd+="),
                ("click", {"pointer": {"x": 16, "y": 12}}, "click 32 24"),
                ('type "hello"', {}, 'type "hello"'),
            ]:
                await _send(ws, "input.text.append", text=text, **extra)
                cmds = await _until(ws, "computer.commands")
                cmd = cmds["cmds"][0]
                assert cmd["line"] == expected_prefix
                assert "frame_seq" not in cmd
                await _send(
                    ws,
                    "computer.command.results",
                    results=[dict(cmd_id=cmd["cmd_id"], at=1.0, ok=True, error="")],
                )
                await _until(ws, "task.updated", state="done")
            assert s.ring.newest() is None
            assert not s._capturing_requested

    asyncio.run(run())
