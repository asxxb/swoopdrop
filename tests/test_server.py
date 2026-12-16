"""No TCP, external services or real OS input. Exercise actual WebSocket frames."""

import asyncio
import json
import sys
from contextlib import asynccontextmanager
from io import BytesIO

import pytest
from PIL import Image

from ws_test_server import socket_dir, ws_connection

from swoopdrop.config import Config
from swoopdrop.decide.base import Answer
from swoopdrop.providers.fake import FakeProvider


class _StubDecider:
    name = "stub"

    def __init__(self, answers=None):
        self.answers = answers or {}
        self.calls = []

    async def decide(self, questions, *, text: str = "", images=(), state=None):
        self.calls.append({"questions": [q.name for q in questions], "text": text})
        out = []
        for q in questions:
            a = Answer(q.name, q.kind, backend=self.name)
            v = self.answers.get(q.name, 0.0)
            if q.kind == "predicate":
                a.probability = float(v)
            else:
                a.score = float(v)
            out.append(a)
        return out
from swoopdrop.server import Hub
from swoopdrop.server.session import HEADER, Session
from swoopdrop.server.dispatch import WireGate, stale
from swoopdrop.commands import parse_line

# Use a shortcut that triggers the real platform's confirmation rule.
DELETE = "press shift+delete" if sys.platform == "win32" else "press cmd+delete"


def frame(seq=17, color="white"):
    buf = BytesIO()
    Image.new("RGB", (128, 96), color).save(buf, "JPEG")
    return HEADER.pack(1, 0.5, seq) + buf.getvalue()


async def send(ws, kind, **data):
    await ws.send(json.dumps(dict(type=kind, data=data)))


async def until(ws, kind, **fields):
    async with asyncio.timeout(3):
        while True:
            event = json.loads(await ws.recv())
            assert event["session"] and event["id"] and event["ts"] >= 0
            data = event["data"]
            if event["type"] == kind and fields.items() <= data.items():
                return data
            assert event["type"] != "computer.commands", event


@asynccontextmanager
async def client(mode="dry-run", **create):
    hub = Hub(Config(provider="fake", decider="local", stt="fake:search"))
    with socket_dir() as tmp:
        async with ws_connection(hub.websocket, tmp + "/ws") as ws:
            await send(
                ws,
                "session.create",
                mode=mode,
                modes=["dry-run", "background", "drive"],
                **create,
            )
            await until(ws, "session.created", brain="swoopdrop/0.2")
            await until(ws, "computer.label.updated", label="Listening")
            await ws.send(frame())
            await send(ws, "media.frame.meta", seq=17, display=7)
            s = next(iter(hub.sessions))
            await s.ring.wait_first()
            yield ws, s


async def ack(ws, c, ok=True):
    await send(
        ws,
        "computer.command.results",
        results=[dict(cmd_id=c["cmd_id"], at=1, ok=ok, error="" if ok else "stale_target")],
    )


def test_streaming_and_audio(monkeypatch):
    ready = asyncio.Event()

    class Planner(FakeProvider):
        async def stream(self, *a, **kw):
            yield "click 4"
            yield " 6\n"
            await ready.wait()
            yield 'done "ok"'

    monkeypatch.setattr("swoopdrop.server.session.get_provider", lambda *_: Planner())

    async def run():
        async with client() as (ws, s):
            # Not silence: the brain skips transcribing a silent recording.
            await ws.send(HEADER.pack(2, 0, 1) + b"\x00\x10\x00\xf0" * 40)
            await send(ws, "input.audio.end")
            await until(ws, "task.updated", title="search")
            await until(ws, "computer.safety.started")
            await until(ws, "computer.safety.finished", outcome="allow")
            c = (await until(ws, "computer.commands"))["cmds"][0]
            assert c["seq"] == 17 and c["target"] == dict(x=4, y=6, display=7)
            await ack(ws, c)
            assert (await until(ws, "clock.report"))["disp"] >= 0
            ready.set()
            await ack(ws, (await until(ws, "computer.commands"))["cmds"][0])
            await until(ws, "task.updated", state="done")

    asyncio.run(run())


def test_nack_stops_pending_and_requires_fresh_frame():
    async def run():
        async with client() as (ws, s):
            await send(ws, "input.text.append", text="test")
            await until(ws, "computer.commands")
            await send(ws, "computer.input.nack", scope="user-input", cmd_ids=[])
            await until(ws, "computer.label.updated", label="Paused")
            await until(ws, "task.updated", state="stopped")
            assert not s.pending and s.job.done()
            await send(ws, "input.text.append", text="retry")
            await until(ws, "computer.label.updated", label="Thinking")
            # The ring stamps frames with SessionClock.now(), which on Windows
            # only ticks every ~15.6 ms: wait one tick so this frame is newer.
            await asyncio.sleep(0.02)
            await ws.send(frame(18))
            assert (await until(ws, "computer.commands"))["cmds"][0]["seq"] == 18

    asyncio.run(run())


def test_held_modifier_runs_without_confirmation_but_delete_asks():
    async def run():
        async with client("background") as (ws, s):
            # Holding keys is not irreversible: no prompt (a prompt would
            # stall here until the 3 s timeout).
            lines = ["hold cmd", "press q", "release cmd"]
            work = asyncio.create_task(s.call("act", lines=lines))
            for line in lines:
                command = (await until(ws, "computer.commands"))["cmds"][0]
                assert command["line"] == line
                await ack(ws, command)
            assert all("denied" not in r for r in await work)
            assert not s.held
            # Deleting still asks, and a no is a no.
            work = asyncio.create_task(s.call("act", lines=[DELETE]))
            q = await until(ws, "confirm.request")
            await send(ws, "confirm.reply", confirm_id=q["confirm_id"], approved=False)
            assert "denied" in (await work)[-1]

    asyncio.run(run())


def test_confirmations_off_never_asks():
    async def run():
        async with client("background", confirmations=False) as (ws, s):
            assert s.confirmations is False and s.capture_mode == "screen"
            work = asyncio.create_task(s.call("act", lines=[DELETE]))
            command = (await until(ws, "computer.commands"))["cmds"][0]
            assert command["line"] == DELETE
            await ack(ws, command)
            assert (await work) == [f"{DELETE} (ok)"]

    asyncio.run(run())


def test_consent_confirmation_and_revocation():
    async def run():
        async with client() as (ws, s):
            with pytest.raises(ValueError):
                await s.call("set_mode", mode="drive")
            await send(ws, "client.state", drive_consent=True)
            await send(ws, "bad")
            await until(ws, "error")
            await s.call("set_mode", mode="drive")
            work = asyncio.create_task(s.call("act", lines=[DELETE]))
            q = await until(ws, "confirm.request")
            await send(ws, "confirm.reply", confirm_id=q["confirm_id"], approved=False)
            assert "denied" in (await work)[0]
            work = asyncio.create_task(s.call("act", lines=[DELETE]))
            await until(ws, "confirm.request")
            await send(ws, "client.state", drive_consent=False)
            with pytest.raises(ValueError):
                await work
            await until(ws, "computer.label.updated", label="Paused")
            assert not s.pending

    asyncio.run(run())


def test_drive_consent_omitted_from_planner_hints():
    async def run():
        async with client() as (ws, s):
            await send(ws, "client.state", drive_consent=False, frontmost_app="Notes")
            await asyncio.sleep(0.05)
            hints = "\n".join(s.brain(planning=False).hints)
            assert "drive_consent" not in hints
            assert "Notes" in hints

    asyncio.run(run())


def test_stale_replans(monkeypatch):
    planner = FakeProvider(script=["click 2 3\npress space\n", 'done "new"'])
    monkeypatch.setattr("swoopdrop.server.session.get_provider", lambda *_: planner)

    async def run():
        async with client() as (ws, s):
            await send(ws, "input.text.append", text="test")
            c = (await until(ws, "computer.commands"))["cmds"][0]
            await ws.send(frame(18, "red"))
            await ack(ws, c, False)
            c = (await until(ws, "computer.commands"))["cmds"][0]
            assert c["seq"] == 18 and c["line"] == 'done "new"'
            await ack(ws, c)
            await until(ws, "task.updated", state="done")

    asyncio.run(run())


def test_wire_gate_honors_risk_check_off_in_dry_run_only():
    decider = _StubDecider({"risk": 4})
    s = Session(Config(decider="local", risk_check="off"))
    try:
        s.cmd_id = "c_test"
        assert s.mode == "dry-run"
        gate = WireGate(s, decider)
        assert gate.mode == "off"
        verdict = asyncio.run(gate.check(parse_line('type "hello"')))
        assert verdict.action == "allow" and decider.calls == []
    finally:
        s.tasks.close()


@pytest.mark.parametrize("mode", ["background", "drive"])
def test_wire_gate_still_asks_in_live_modes_with_risk_check_off(mode):
    # A config file must not turn off the send/delete/pay confirmation when input is real.
    decider = _StubDecider({"risk": 4})
    s = Session(Config(decider="local", risk_check="off"))
    try:
        s.cmd_id = "c_test"
        s.mode = mode
        gate = WireGate(s, decider)
        assert gate.mode == "mutating" and gate.live
        asked = []

        async def confirm(cmd, verdict):
            asked.append(cmd.raw)
            return False

        gate.confirm = confirm
        verdict = asyncio.run(gate.check(parse_line("click 10 10")))
        assert decider.calls and asked == ["click 10 10"]
        assert verdict.action == "deny" and "not confirmed" in verdict.reason
    finally:
        s.tasks.close()


def test_region_freshness():
    s = Session(Config())
    s.media(frame())
    old = s.ring.newest()
    cmd = parse_line("click 5 5")
    s.media(frame(18))
    assert not stale(cmd, old, s.ring.newest(), old.t + 2)
    s.media(frame(19, "red"))
    assert not stale(cmd, old, s.ring.newest(), old.t + 1)
    assert stale(cmd, old, s.ring.newest(), old.t + 2)
    s.tasks.close()


def test_brain_rejects_browser_origins_and_bad_handshakes(monkeypatch):
    from websockets.asyncio.client import connect
    from websockets.asyncio.server import serve as listen
    from websockets.exceptions import InvalidStatus, ConnectionClosedError
    from swoopdrop import server

    async def run():
        ready = asyncio.get_running_loop().create_future()

        @asynccontextmanager
        async def capture_port(*args, **kwargs):
            async with listen(*args, **kwargs) as listener:
                ready.set_result(listener.sockets[0].getsockname()[1])
                yield listener

        monkeypatch.setattr(server, "listen", capture_port)
        task = asyncio.create_task(server.serve("127.0.0.1", 0, Config()))
        try:
            uri = f"ws://127.0.0.1:{await asyncio.wait_for(ready, 5)}/v1/session"
            with pytest.raises(InvalidStatus) as error:
                await connect(uri, origin="https://example.invalid", proxy=None)
            assert error.value.response.status_code == 403
            for bad in (b"{}", '{"type":"session.create","data":null}', "[" * 2000):
                async with connect(uri, proxy=None) as ws:
                    await ws.send(bad)
                    with pytest.raises(ConnectionClosedError):
                        await ws.recv()
                    assert ws.close_code == 1008
        finally:
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)

    asyncio.run(run())


def test_confirmation_approval_and_task_events(monkeypatch):
    # A background task needs a non-scripted planner (fake: runs in dry-run only),
    # so stand one in under a real-looking spec.
    monkeypatch.setattr("swoopdrop.server.session.get_provider", lambda *_: FakeProvider())

    async def run():
        async with client("background") as (ws, s):
            s.cfg.provider = "openrouter:test/planner"
            work = asyncio.create_task(s.call("act", lines=[DELETE]))
            q = await until(ws, "confirm.request")
            await send(ws, "confirm.reply", confirm_id=q["confirm_id"], approved=True)
            c = (await until(ws, "computer.commands"))["cmds"][0]
            assert c["mode"] == "background" and c["frame_seq"] == 17
            await ack(ws, c)
            assert (await work) == [f"{DELETE} (ok)"]
            task = s.tasks.add("one")
            await send(ws, "task.dismiss", task_id=task.id)
            await until(ws, "task.updated", state="stopped")
            await send(ws, "task.activate", task_id=task.id)
            await until(ws, "task.updated", state="active")
            await until(ws, "computer.commands")
            await send(ws, "task.finish", task_id=task.id)
            await until(ws, "task.updated", state="done")

    asyncio.run(run())


def test_malformed_media_does_not_end_session():
    async def run():
        async with client() as (ws, s):
            for bad in (
                b"bad",
                HEADER.pack(1, float("nan"), 18) + frame(18)[HEADER.size :],
                '{"type":"client.state","data":{"held":null}}',
                '{"type":"client.state","data":[]}',
                "[" * 2000 + "]" * 2000,
                frame(16),
                HEADER.pack(2, 1, 2) + b"x",
                HEADER.pack(1, 1, 18) + b"bad",
            ):
                await ws.send(bad)
                await until(ws, "error", code="bad_event")
            await ws.send(frame(18))
            await send(ws, "input.text.append", text="continue")
            assert (await until(ws, "computer.commands"))["cmds"][0]["seq"] == 18

    asyncio.run(run())


def test_inspect_overlay_and_say():
    async def run():
        async with client() as (ws, s):
            result = asyncio.create_task(s.call("act", lines=["inspect 1 2 30 40", 'say "look"']))
            ink = await until(ws, "ink.draw", shape="rect")
            assert ink["params"]["w"] == 30
            await ack(ws, (await until(ws, "computer.commands"))["cmds"][0])
            await until(ws, "say", text="look")
            await ack(ws, (await until(ws, "computer.commands"))["cmds"][0])
            assert len(await result) == 2

    asyncio.run(run())


def test_port_probes_do_not_log_handshake_tracebacks(monkeypatch):
    """The app checks the port with a bare connect-and-close; plain HTTP
    clients send Connection: close. Neither is worth a traceback in
    brain.log. A malformed request still is."""
    import logging
    from websockets.asyncio.server import serve as listen
    from swoopdrop import server

    records: list[logging.LogRecord] = []

    class Keep(logging.Handler):
        def emit(self, record):
            records.append(record)

    handler = Keep()
    log = server.ws_logger()
    log.addHandler(handler)

    async def run():
        ready = asyncio.get_running_loop().create_future()

        @asynccontextmanager
        async def capture_port(*args, **kwargs):
            async with listen(*args, **kwargs) as listener:
                ready.set_result(listener.sockets[0].getsockname()[1])
                yield listener

        monkeypatch.setattr(server, "listen", capture_port)
        task = asyncio.create_task(server.serve("127.0.0.1", 0, Config()))
        try:
            port = await asyncio.wait_for(ready, 5)

            async def send(data: bytes) -> None:
                reader, writer = await asyncio.open_connection("127.0.0.1", port)
                if data:
                    writer.write(data)
                    await writer.drain()
                    await reader.read(100)
                writer.close()
                await writer.wait_closed()

            await send(b"")  # BrainProcess.listening: connect, close
            await send(b"GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
            await asyncio.sleep(0.2)
            assert [r.getMessage() for r in records] == []
            await send(b"NOT HTTP\r\n\r\n")  # a broken client, not a probe
            for _ in range(50):
                if records:
                    break
                await asyncio.sleep(0.02)
            assert [r.getMessage() for r in records] == ["opening handshake failed"]
            assert records[0].exc_info is not None
        finally:
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)

    try:
        asyncio.run(run())
    finally:
        log.removeHandler(handler)


def test_push_to_talk_over_the_cap_says_so_and_sends_nothing(monkeypatch):
    """Past 120 s (the most the brain keeps) push to talk
    used to answer every extra chunk with "Invalid event or busy session".
    Now the rest is dropped quietly, the end says so plainly, and no audio
    leaves the Mac."""
    from swoopdrop.audio import stt as stt_mod

    sent = []
    monkeypatch.setattr(stt_mod, "client", lambda *_a, **_k: sent.append(1))  # any request would land here

    async def run():
        async with client() as (ws, s):
            s.cfg.stt = "openai-compatible:whisper-1"
            monkeypatch.setattr(Config, "api_key", lambda self, vendor: "test-key" if vendor == "openai-compatible" else None)
            # 121 s at 24 kHz, 16-bit mono: audible, sent in chunks like the app does.
            chunk = b"\x00\x10\x00\xf0" * 12000  # 1 s
            for i in range(121):
                await ws.send(HEADER.pack(2, i * 1000, i + 1) + chunk)
            await send(ws, "input.audio.end")
            message = (await until(ws, "error", code="audio"))["message"]
            assert message == (
                "That push to talk ran past 120 s, the most Swoopdrop transcribes at a time. "
                "Nothing was sent. Say it in shorter parts, or type it."
            )
            # The next push to talk works again.
            assert not s.audio_overflow and not s.audio

    asyncio.run(run())
    assert sent == []


def test_done_command_does_not_emit_working_and_returns_to_listening(monkeypatch):
    from swoopdrop.providers.fake import FakeProvider

    monkeypatch.setattr("swoopdrop.server.dispatch.scripted", lambda *_: False)
    monkeypatch.setattr("swoopdrop.server.session.scripted", lambda *_: False)

    async def run():
        # 1. Done-only turn: never enters Working and always returns to Listening.
        monkeypatch.setattr(
            "swoopdrop.server.session.get_provider",
            lambda *_: FakeProvider(script=['done "already done"\n']),
        )
        async with client("drive", drive_consent=True) as (ws, s):
            labels = []
            await send(ws, "input.text.append", text="check status")
            while True:
                ev = json.loads(await asyncio.wait_for(ws.recv(), 5))
                if ev["type"] == "computer.label.updated":
                    labels.append(ev["data"]["label"])
                    if labels[-1] == "Listening":
                        break
                elif ev["type"] == "computer.commands":
                    await ack(ws, ev["data"]["cmds"][0])
            assert "Working" not in labels
            assert labels == ["Thinking", "Listening"]

        # 2. Acting command then done in drive and background returns to Listening.
        for mode, extra in (("drive", {"drive_consent": True}), ("background", {})):
            monkeypatch.setattr(
                "swoopdrop.server.session.get_provider",
                lambda *_: FakeProvider(script=['wait 10\ndone "clicked"\n']),
            )
            async with client(mode, **extra) as (ws, s):
                labels = []
                done_task = False
                await send(ws, "input.text.append", text="click button")
                while not (done_task and labels and labels[-1] == "Listening"):
                    ev = json.loads(await asyncio.wait_for(ws.recv(), 5))
                    if ev["type"] == "computer.label.updated":
                        labels.append(ev["data"]["label"])
                    elif ev["type"] == "task.updated" and ev["data"].get("state") == "done":
                        done_task = True
                    elif ev["type"] == "computer.commands":
                        await ack(ws, ev["data"]["cmds"][0])
                assert labels == ["Thinking", "Working", "Listening"], (mode, labels)

    asyncio.run(run())


def test_session_click_wifi_single_action_finishes_without_done_line(monkeypatch):
    """Plain phrasing 'click Wi-Fi' (no 'then say done') finishes after one verified click and returns to Listening."""
    from swoopdrop.providers.fake import FakeProvider

    planner = FakeProvider(script=["click 60 48\n", "click 60 48\n"])
    monkeypatch.setattr("swoopdrop.server.session.get_provider", lambda *_: planner)
    monkeypatch.setattr("swoopdrop.server.dispatch.scripted", lambda *_: False)
    monkeypatch.setattr("swoopdrop.server.session.scripted", lambda *_: False)

    async def run():
        async with client("drive", drive_consent=True) as (ws, s):
            await send(ws, "input.text.append", text="click Wi-Fi")
            c = (await until(ws, "computer.commands"))["cmds"][0]
            assert c["line"] == "click 60 48"
            await ack(ws, c)
            # Push a changed frame around the click so regional click verification succeeds.
            await asyncio.sleep(0.02)
            await ws.send(frame(18, color="black"))
            labels = []
            done_task = False
            while not (done_task and labels and labels[-1] == "Listening"):
                ev = json.loads(await asyncio.wait_for(ws.recv(), 5))
                if ev["type"] == "computer.label.updated":
                    labels.append(ev["data"]["label"])
                elif ev["type"] == "task.updated" and ev["data"].get("state") == "done":
                    done_task = True
            assert len(planner.calls) == 1
            assert labels[-1] == "Listening"

    asyncio.run(run())


def test_spoken_text_append_sends_pointer_and_honors_stop_words(monkeypatch):
    from swoopdrop.providers.fake import FakeProvider

    gate = asyncio.Event()

    class HoldingPlanner(FakeProvider):
        async def stream(self, *a, **kw):
            yield "wait 50\n"
            await gate.wait()
            yield 'done "ok"\n'

    async def run():
        async with client(
            "dry-run",
            displays=[dict(id=7, width_pt=1280, height_pt=800, scale=2, origin=[0, 0])],
        ) as (ws, s):
            # 1. Instant command sent as spoken text carries the pointer at key release.
            await send(ws, "input.text.append", text="click", pointer={"x": 640, "y": 400}, spoken=True)
            c = (await until(ws, "computer.commands"))["cmds"][0]
            assert c["line"] == "click 64 48"
            await ack(ws, c)
            await until(ws, "task.updated", state="done")

            # 2. Spoken noise tag does not start a task.
            await send(ws, "input.text.append", text="[BLANK_AUDIO]", spoken=True)
            err = await until(ws, "error", code="audio")
            assert err["message"] == "No speech heard"

        # 3. Spoken stop word stops an active running task instead of failing as busy.
        monkeypatch.setattr("swoopdrop.server.session.get_provider", lambda *_: HoldingPlanner())
        async with client("dry-run") as (ws, s):
            await send(ws, "input.text.append", text="wait a second")
            first_cmd = (await until(ws, "computer.commands"))["cmds"][0]
            await ack(ws, first_cmd)
            await send(ws, "input.text.append", text="Stop.", spoken=True)
            await until(ws, "computer.label.updated", label="Paused")
            upd = await until(ws, "task.updated", state="stopped")
            assert upd["state"] == "stopped"
            gate.set()

    asyncio.run(run())
