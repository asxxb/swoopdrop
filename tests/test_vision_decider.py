import asyncio

from swoopdrop.decide import base as dq
from swoopdrop.decide.vision import VisionDecider, parse_probability
from swoopdrop.providers.fake import FakeProvider
from swoopdrop.types import Frame


def frame():
    return Frame(b"\xff\xd8jpeg", 1280, 831, 0.0)


def judge(provider, images=None, question=None):
    d = VisionDecider(provider, call_timeout_s=2.0)
    qs = [question or dq.step_done()]
    return asyncio.run(d.decide(qs, text="Task: draft a mail", images=[frame()] if images is None else images))[0]


def test_parse_probability():
    assert parse_probability("0.85") == 0.85
    assert parse_probability(".7") == 0.7
    assert parse_probability("1") == 1.0
    assert parse_probability("85%") == 0.85
    assert parse_probability("Reasoning here.\n0.2") == 0.2
    assert parse_probability("no idea") is None


def test_low_score_comes_from_the_model_not_the_local_default():
    a = judge(FakeProvider(script="0.1\n"))
    assert a.probability == 0.1 and a.backend == "vision"


def test_garbage_reply_falls_back_to_local():
    a = judge(FakeProvider(script="I cannot tell.\n"))
    assert a.probability == 0.5 and a.backend == "local"


def test_provider_error_falls_back_to_local():
    class Boom:
        async def stream(self, messages, **kw):
            raise RuntimeError("down")
            yield ""

    a = judge(Boom())
    assert a.probability == 0.5 and a.backend == "local"


def test_no_image_skips_the_model():
    p = FakeProvider(script="0.9\n")
    a = judge(p, images=[])
    assert a.backend == "local" and p.calls == []


def test_risk_never_waits_on_the_model():
    p = FakeProvider(script="0.9\n")
    a = judge(p, question=dq.risk())
    assert a.backend == "local" and p.calls == []


def test_words_map_to_probabilities():
    assert judge(FakeProvider(script="yes\n")).probability == 0.95
    assert judge(FakeProvider(script="No.\n")).probability == 0.05
    assert judge(FakeProvider(script="unsure\n")).probability == 0.5
