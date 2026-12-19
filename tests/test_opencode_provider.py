from swoopdrop.providers.opencode import endpoint_down


def test_endpoint_down_matches_the_observed_wording():
    assert endpoint_down("Upstream request failed: Endpoint is unavailable")
    assert endpoint_down("ERROR endpoint is unavailable, retrying")


def test_endpoint_down_ignores_normal_output():
    assert not endpoint_down("Hi! How can I help you today?")
    assert not endpoint_down("")


import asyncio

import pytest

from swoopdrop.providers.opencode import EndpointDown, collect


class FakeStream:
    def __init__(self, chunks):
        self.chunks = list(chunks)

    async def read(self, n):
        if self.chunks:
            return self.chunks.pop(0)
        return b""


class FakeProc:
    def __init__(self, out, err, hang=False):
        self.stdout = FakeStream(out)
        self.stderr = FakeStream(err)
        self.hang = hang

    async def wait(self):
        if self.hang:
            await asyncio.sleep(60)
        return 0


def test_collect_returns_both_streams():
    proc = FakeProc([b"hel", b"lo"], [b"> build"])
    out, err = asyncio.run(collect(proc, 5))
    assert out == b"hello" and err == b"> build"


def test_collect_raises_fast_when_endpoint_is_down():
    proc = FakeProc([], [b"Upstream request failed: Endpoint is unavailable"], hang=True)
    with pytest.raises(EndpointDown):
        asyncio.run(collect(proc, 5))
