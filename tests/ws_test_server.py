"""WebSocket test transport using real unix sockets under /tmp."""

from __future__ import annotations

from contextlib import asynccontextmanager
from tempfile import TemporaryDirectory

from websockets.asyncio.client import unix_connect
from websockets.asyncio.server import unix_serve


def socket_dir() -> TemporaryDirectory:
    """A temporary directory for test sockets under /tmp to keep paths short."""
    return TemporaryDirectory(dir="/tmp")


@asynccontextmanager
async def ws_endpoint(handler, path):
    """Serve `handler` and yield a connect(uri) factory."""
    async with unix_serve(handler, str(path)):
        yield lambda uri: unix_connect(str(path), uri=uri)


@asynccontextmanager
async def ws_connection(handler, path, uri="ws://localhost/v1/session"):
    """Serve `handler` and yield one connected client websocket."""
    async with ws_endpoint(handler, path) as connect_to:
        async with connect_to(uri) as ws:
            yield ws
