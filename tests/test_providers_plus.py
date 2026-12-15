"""Ollama thinking off.

Every network peer here is a fake HTTP server on 127.0.0.1; any other
connection fails the test (`offline`)."""

from __future__ import annotations

import asyncio
import json
import socket
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

from swoopdrop.config import Config, load_config
from swoopdrop.providers import get_provider
from swoopdrop._http import Frame, Message
from swoopdrop.providers.openai_compatible import is_ollama

KEY = "vck_test0000secret0000value0000"
FRAME = Frame(b"\xff\xd8jpeg", 320, 200, 0.0)


def _loopback(address) -> bool:
    host = address[0] if isinstance(address, tuple) else address
    return host in ("127.0.0.1", "::1", "localhost")


@pytest.fixture
def offline(monkeypatch):
    """Block every connection and name lookup that is not loopback."""
    real_connect, real_gai = socket.socket.connect, socket.getaddrinfo
    blocked: list = []

    def connect(self, address):
        if not _loopback(address):
            blocked.append(address)
            raise OSError(f"network blocked in test: {address}")
        return real_connect(self, address)

    def getaddrinfo(host, *a, **kw):
        h = host.decode() if isinstance(host, bytes) else host
        if h is not None and not _loopback((h,)):
            blocked.append(h)
            raise socket.gaierror(f"name lookup blocked in test: {h}")
        return real_gai(host, *a, **kw)

    monkeypatch.setattr(socket.socket, "connect", connect)
    monkeypatch.setattr(socket, "getaddrinfo", getaddrinfo)
    return blocked


class FakeServer:
    """Loopback HTTP server. `routes[(method, path)]` -> callable(body) ->
    (status, content_type, bytes). Records every request."""

    def __init__(self):
        self.requests: list[dict] = []
        self.routes: dict = {}
        outer = self

        class Handler(BaseHTTPRequestHandler):
            def _serve(self, method):
                n = int(self.headers.get("content-length") or 0)
                raw = self.rfile.read(n) if n else b""
                body = json.loads(raw) if raw else None
                outer.requests.append(
                    {"method": method, "path": self.path, "headers": dict(self.headers), "body": body}
                )
                route = outer.routes.get((method, self.path))
                status, ctype, data = route(body) if route else (404, "application/json", b'{"error":"nope"}')
                self.send_response(status)
                self.send_header("content-type", ctype)
                self.send_header("content-length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def do_GET(self):
                self._serve("GET")

            def do_POST(self):
                self._serve("POST")

            def log_message(self, *a):
                pass

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.httpd.server_address[1]}"
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def close(self):
        self.httpd.shutdown()
        self.httpd.server_close()


@pytest.fixture
def server():
    s = FakeServer()
    yield s
    s.close()


def sse(*events) -> tuple[int, str, bytes]:
    text = "".join(f"data: {json.dumps(e)}\n\n" for e in events) + "data: [DONE]\n\n"
    return 200, "text/event-stream", text.encode()


def collect(provider, **kw) -> str:
    async def go():
        return "".join([t async for t in provider.stream([Message("user", "click Apply")], **kw)])

    return asyncio.run(go())


# ------------------------------------------------------------------ Ollama
def ollama_cfg(server, tmp_path, think_toml: str = "") -> Config:
    conf = tmp_path / "c.toml"
    conf.write_text(f'[base_urls]\nollama = "{server.url}/v1"\n' + think_toml)
    server.routes[("POST", "/v1/chat/completions")] = lambda body: sse(
        {"choices": [{"delta": {"content": "click 1 2\n"}}]}
    )
    return load_config(conf)


def test_ollama_turns_thinking_off_by_default(offline, server, tmp_path):
    p = get_provider("ollama:qwen3-vl:8b", ollama_cfg(server, tmp_path))
    assert collect(p, images=[FRAME]) == "click 1 2\n"
    body = server.requests[0]["body"]
    # /v1 shape (reasoning_effort) and native shape (think) both say off.
    assert body["reasoning_effort"] == "none" and body["think"] is False
    assert "authorization" not in {k.lower() for k in server.requests[0]["headers"]}


def test_ollama_think_override_all_models_and_per_model(offline, server, tmp_path):
    p = get_provider("ollama:qwen3-vl:8b", ollama_cfg(server, tmp_path, "[ollama]\nthink = true\n"))
    collect(p)
    assert "think" not in server.requests[-1]["body"] and "reasoning_effort" not in server.requests[-1]["body"]
    cfg = ollama_cfg(server, tmp_path, '[ollama]\nthink = ["qwen3-vl:8b"]\n')
    collect(get_provider("ollama:qwen3-vl:8b", cfg))
    assert "think" not in server.requests[-1]["body"]
    collect(get_provider("ollama:gemma4:4b", cfg))
    assert server.requests[-1]["body"]["think"] is False


def test_ollama_think_config_is_validated(tmp_path):
    conf = tmp_path / "c.toml"
    conf.write_text('[ollama]\nthink = "yes"\n')
    with pytest.raises(ValueError, match="ollama.think"):
        load_config(conf)
    conf.write_text("[ollama]\nthinking = true\n")
    with pytest.raises(ValueError, match="unknown keys"):
        load_config(conf)


def test_ollama_is_detected_by_spec_or_its_loopback_port():
    assert is_ollama("ollama", "http://192.168.1.4:11434/v1")
    assert is_ollama("openai-compatible", "http://127.0.0.1:11434/v1")
    assert is_ollama("openai-compatible", "http://localhost:11434/v1")
    assert not is_ollama("openai-compatible", "http://127.0.0.1:8000/v1")
    assert not is_ollama("lmstudio", "http://localhost:1234/v1")
    assert not is_ollama("openai-compatible", "https://example.com:11434/v1")
    # Other compatible servers get no Ollama fields.
    p = get_provider("lmstudio:qwen", Config())
    body = p.payload([Message("user", "hi")], [], 10)
    assert "think" not in body and "reasoning_effort" not in body
