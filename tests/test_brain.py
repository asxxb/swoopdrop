import asyncio

from swoopdrop.act.executor import Executor
from swoopdrop.act.quartz import DryRunBackend
from swoopdrop.brain import Brain, BrainConfig, timing_table
from swoopdrop.capture.ring import FrameRing
from swoopdrop.clock import SessionClock
from swoopdrop.decide.base import Answer
from swoopdrop.providers.fake import FakeProvider
from swoopdrop.safety.gate import SafetyGate
from swoopdrop.safety.killswitch import KillSwitch
from swoopdrop.types import DisplayGeometry, Frame

DISPLAY = DisplayGeometry(1, 0, 0, 1512, 982, 2.0)


class StubDecider:
    name = "stub"

    def __init__(self, answers=None, delay_s: float = 0.0):
        self.answers = answers or {}
        self.delay_s = delay_s
        self.calls = []

    async def decide(self, questions, *, text: str = "", images=(), state=None):
        self.calls.append({"questions": [q.name for q in questions], "text": text, "images": len(images)})
        if self.delay_s:
            await asyncio.sleep(self.delay_s)
        out = []
        for q in questions:
            v = self.answers.get(q.name)
            a = Answer(q.name, q.kind, backend=self.name)
            if q.kind == "predicate":
                a.probability = 0.5 if v is None else float(v)
            elif q.kind == "choice":
                a.choice = v if v is not None else (q.options or [None])[0]
            else:
                a.score = 0.0 if v is None else float(v)
            out.append(a)
        return out


def make(script, decider=None, delay=0.0, **cfg):
    clock = SessionClock()
    ring = FrameRing()
    ring.push(Frame(b"\xff\xd8jpeg", 1280, 831, clock.now(), display=DISPLAY))
    backend = DryRunBackend()
    ks = KillSwitch()
    provider = FakeProvider(script=script, chunk=5, delay_s=delay)
    decider = decider or StubDecider({"risk": 0, "step_done": 0.9})
    brain = Brain(
        provider=provider,
        decider=decider,
        ring=ring,
        executor=Executor(backend, clock, ks),
        gate=SafetyGate(decider),
        clock=clock,
        killswitch=ks,
        config=BrainConfig(**{"max_turns": 3, **cfg}),
        printer=lambda msg: None,
    )
    return brain, provider, backend, decider


def test_commands_dispatch_while_model_is_still_streaming():
    script = "click 10 10\n" + "x" * 200 + '\ndone "ok"\n'
    brain, provider, backend, _ = make(script, delay=0.005)
    result = asyncio.run(brain.run("test"))
    assert result.status == "done"
    first = result.timings[0]
    # The click was dispatched long before the provider finished streaming.
    assert first.dispatched_t is not None
    assert provider.timing.done_at is not None
    assert brain.clock.from_mono(provider.timing.done_at) - first.dispatched_t > 0.1
    assert [e.kind for e in backend.posted][:3] == ["mouse_move", "mouse_down", "mouse_up"]


def test_lines_after_done_never_run():
    brain, provider, backend, _ = make('click 10 10\ndone "ok"\nclick 20 20\ntype "late"\n')
    result = asyncio.run(brain.run("test"))
    assert result.status == "done" and result.commands == 2
    assert [t.command for t in result.timings] == ["click 10 10", 'done "ok"']
    assert [e.kind for e in backend.posted].count("mouse_down") == 1
    assert not any(e.kind == "unicode" for e in backend.posted)


def test_cancelled_run_releases_held_input():
    brain, provider, backend, _ = make("hold shift\n" + "x" * 2000 + "\n", delay=0.01)

    async def go():
        task = asyncio.create_task(brain.run("t"))
        for _ in range(200):
            await asyncio.sleep(0.01)
            if brain.executor.held.keys:
                break
        assert brain.executor.held.keys == ["shift"]
        task.cancel()
        await asyncio.gather(task, return_exceptions=True)

    asyncio.run(go())
    assert brain.executor.held.keys == []
    assert [(e.kind, e.key) for e in backend.posted][-1] == ("key_up", "shift")


def test_context_carries_held_modifiers_and_confirmed_commands():
    scripts = ["hold shift\nclick 5 5\n", 'release shift\ndone "ok"\n']
    brain, provider, backend, _ = make(scripts)
    result = asyncio.run(brain.run("select things"))
    assert result.status == "done" and result.turns == 2
    second_ctx = provider.calls[1]["messages"][1].content
    assert "Held modifiers: shift" in second_ctx
    # Held keys no longer need a confirmation: only sends, deletes, payments, credentials do.
    assert "click 5 5 (ok, simulated" in second_ctx and "would ask user" not in second_ctx
    assert "Mode: dry-run" in second_ctx
    assert brain.executor.held.describe() == "none"


def test_rejected_lines_feed_back_and_risky_commands_are_flagged():
    scripts = ["click 99999 1\n", 'type "pay now"\ndone "x"\n']
    decider = StubDecider({"risk": 4})
    brain, provider, backend, _ = make(scripts, decider=decider)
    result = asyncio.run(brain.run("t"))
    ctx2 = provider.calls[1]["messages"][1].content
    assert "rejected 'click 99999 1'" in ctx2
    typed = [t for t in result.timings if t.command.startswith("type")][0]
    assert typed.extra["verdict"] == "confirm" and typed.extra["risk"] == 1.0
    assert "risk" in decider.calls[0]["questions"]


def test_live_mode_denies_unconfirmed_risky_action():
    brain, provider, backend, _ = make(['type "delete everything"\ndone "x"\n'], decider=StubDecider({"risk": 4}))
    brain.cfg.dry_run = False
    brain.gate.live = True  # no confirm callback -> deny
    result = asyncio.run(brain.run("t"))
    assert backend.posted == []
    assert result.timings[0].extra["verdict"] == "deny"


def test_kill_switch_stops_run():
    brain, provider, backend, _ = make(["click 1 1\n" * 50], delay=0.01)

    async def go():
        async def kill():
            await asyncio.sleep(0.05)
            brain.killswitch.trigger("test")

        asyncio.create_task(kill())
        return await brain.run("t")

    result = asyncio.run(go())
    assert result.status == "stopped"
    assert len(result.timings) < 50


def test_step_done_verification_and_timing_table():
    brain, provider, backend, decider = make(['done "finished"\n'])
    result = asyncio.run(brain.run("t"))
    assert result.summary == "finished"
    assert any("step_done" in c["questions"] for c in decider.calls)
    table = timing_table(result.timings)
    assert "obs" in table and "done" in table


def test_no_commands_produces_feedback():
    brain, provider, backend, _ = make(["I think I should click.\n", 'done "ok"\n'])
    asyncio.run(brain.run("t"))
    assert "no valid command lines" in provider.calls[1]["messages"][1].content


def test_note_and_task_commands_update_store():
    brain, provider, backend, _ = make(['note "the button is blue"\ntask add "second job"\ndone "ok"\n'])
    asyncio.run(brain.run("first job"))
    titles = [t.title for t in brain.tasks.list()]
    assert titles == ["first job", "second job"]
    assert brain.tasks.notes() == ["the button is blue"]


def test_done_with_low_step_done_is_unverified_in_dry_run():
    brain, provider, backend, _ = make(['done "searched"\n'], decider=StubDecider({"risk": 0, "step_done": 0.0}))
    result = asyncio.run(brain.run("t"))
    assert result.status == "unverified" and result.verified_p == 0.0
    assert "step_done p=0.00" in result.error and "dry-run" in result.error
    assert len(provider.calls) == 1


def clicks(backend):
    return [e for e in backend.posted if e.kind == "mouse_down"]


def test_early_step_done_ends_task_before_the_next_turn_acts():
    # The model would click again; step_done already sees the task complete.
    scripts = ["click 10 10\n", 'click 20 20\ndone "x"\n']
    decider = StubDecider({"risk": 0, "step_done": 0.9}, delay_s=0.05)
    brain, provider, backend, _ = make(scripts, decider=decider, app_response_timeout_s=0.05)
    brain.cfg.dry_run = False
    result = asyncio.run(brain.run("t"))
    assert result.status == "done" and result.verified_p == 0.9 and result.turns == 1
    assert "step_done" in result.summary
    # The second turn streamed (overlapped) but its click was held, then dropped.
    assert len(provider.calls) == 2
    assert len(clicks(backend)) == 1
    assert [t.command for t in result.timings] == ["click 10 10"]


def test_early_step_done_below_threshold_lets_the_turn_act():
    scripts = ["click 10 10\n", 'click 20 20\ndone "x"\n']
    decider = StubDecider({"risk": 0, "step_done": 0.6}, delay_s=0.05)
    brain, provider, backend, _ = make(scripts, decider=decider, app_response_timeout_s=0.05)
    brain.cfg.dry_run = False
    result = asyncio.run(brain.run("t"))
    assert result.status == "done" and result.turns == 2 and result.summary == "x"
    assert len(clicks(backend)) == 2


def test_early_step_done_is_off_in_dry_run_and_when_disabled():
    scripts = ["click 10 10\n", 'done "x"\n']
    for dry, thr in ((True, 0.8), (False, None)):
        brain, provider, backend, decider = make(scripts, app_response_timeout_s=0.05, early_done_threshold=thr)
        brain.cfg.dry_run = dry
        result = asyncio.run(brain.run("t"))
        assert result.turns == 2 and result.summary == "x"


def test_small_changes_never_trigger_needs_replan():
    brain, *_ = make(['done "x"\n'])
    f = Frame(b"", 1000, 500, 0.0)
    f.meta["changed_rect"] = []
    assert brain._small_change(f)
    f.meta["changed_rect"] = [0, 0, 50, 50]
    assert brain._small_change(f)
    f.meta["changed_rect"] = [0, 0, 400, 300]
    assert not brain._small_change(f)
    del f.meta["changed_rect"]
    assert not brain._small_change(f)


def test_a_new_window_is_never_a_small_change():
    brain, *_ = make(['done "x"\n'])
    base = Frame(b"", 1000, 500, 0.0)
    base.meta["windows"] = 1
    f = Frame(b"", 1000, 500, 1.0)
    f.meta.update(changed_rect=[10, 10, 40, 20], windows=1)
    assert brain._small_change(f, base)
    f.meta["windows"] = 2  # a small dialog opened
    assert not brain._small_change(f, base)
    g = Frame(b"", 1000, 560, 1.0)  # the captured area grew
    g.meta.update(changed_rect=[10, 10, 40, 20], windows=1)
    assert not brain._small_change(g, base)


def test_done_with_low_step_done_keeps_going_in_live_mode():
    scripts = ['done "too early"\n', 'done "really done"\n']
    brain, provider, backend, _ = make(scripts, decider=StubDecider({"risk": 0, "step_done": 0.1}), max_turns=2)
    brain.cfg.dry_run = False
    result = asyncio.run(brain.run("t"))
    assert len(provider.calls) == 2
    assert "not done yet" in provider.calls[1]["messages"][1].content
    assert result.status == "unverified" and "no turns left" in result.error


def test_step_done_timeout_does_not_report_success_or_repeat_an_action():
    class TimeoutDecider(StubDecider):
        async def decide(self, questions, **kwargs):
            if questions[0].name == "step_done":
                raise TimeoutError("offline test")
            return await super().decide(questions, **kwargs)

    brain, provider, backend, _ = make(
        'click 10 10\ndone "selected"\n',
        decider=TimeoutDecider({"risk": 0}),
        dry_run=False,
        app_response_timeout_s=0.01,
    )
    result = asyncio.run(brain.run("select the row"))
    assert result.status == "unverified" and result.verified_p is None
    assert result.summary == "selected" and "step_done" in result.error
    assert len(provider.calls) == 1 and len(clicks(backend)) == 1


def test_missing_step_done_probability_is_unverified():
    from swoopdrop.decide.base import Answer

    class NoProbability(StubDecider):
        async def decide(self, questions, **kwargs):
            return [Answer("step_done", "predicate")]

    brain, *_ = make('done "ready"\n', decider=NoProbability(), dry_run=False)
    result = asyncio.run(brain.run("check the label"))
    assert result.status == "unverified" and result.verified_p is None


def test_missing_verifier_preserves_dry_run_and_explicit_opt_out():
    for options in ({"dry_run": True}, {"dry_run": False, "verify_done": False}):
        brain, *_ = make('done "ready"\n', **options)
        brain.decider = None
        result = asyncio.run(brain.run("check the label"))
        assert result.status == "done" and result.verified_p is None


def test_a_question_to_the_user_ends_the_run_instead_of_asking_again():
    """#94: the prompt says "If you need the user, use say". A turn that only
    asks must hand over to the user, not start another turn on the same
    screen and ask the same question again until max_turns."""
    question = 'say "Should I search YouTube or Google?"\n'
    brain, provider, backend, _ = make(question, max_turns=6, dry_run=False, app_response_timeout_s=0.01)
    result = asyncio.run(brain.run("search for news"))
    assert result.status == "asked" and result.turns == 1
    assert result.summary == "Should I search YouTube or Google?"
    assert len(provider.calls) == 1


def test_saying_while_acting_or_waiting_is_not_a_question():
    # Narration with an action, or with a wait for the page, keeps the run going.
    for turn in ('say "Opening Chrome"\npress cmd+space\n', 'say "Waiting for the page"\nwait 100\n'):
        brain, provider, _, _ = make(
            [turn, 'done "ok"\n'], dry_run=False, app_response_timeout_s=0.01, early_done_threshold=None
        )
        result = asyncio.run(brain.run("open chrome"))
        assert result.status == "done" and result.turns == 2, turn


def test_saying_while_drawing_is_not_a_question():
    # A say with a drawing shows the user something; the run keeps going.
    brain, provider, _, _ = make(
        ['circle 40 18 12\nsay "This is the button"\n', 'done "ok"\n'],
        dry_run=False,
        app_response_timeout_s=0.01,
        early_done_threshold=None,
    )
    result = asyncio.run(brain.run("show me the button"))
    assert result.status == "done" and result.turns == 2


def test_a_question_after_some_work_still_hands_over():
    scripts = ["click 10 10\n", 'note "two results"\nsay "Which of the two results do you want?"\n']
    brain, provider, _, _ = make(
        scripts,
        decider=StubDecider({"risk": 0, "step_done": 0.1}),
        max_turns=6,
        dry_run=False,
        app_response_timeout_s=0.01,
    )
    result = asyncio.run(brain.run("open the result"))
    assert result.status == "asked" and result.turns == 2 and len(provider.calls) == 2


def _live(script, decider=None, **cfg):
    return make(
        script,
        decider=decider or StubDecider({"risk": 0, "step_done": 0.1}),
        dry_run=False,
        app_response_timeout_s=0.01,
        **{"max_turns": 6, **cfg},
    )


def _clicks(backend):
    return sum(e.kind == "mouse_down" for e in backend.posted)


def test_two_identical_clicks_with_no_change_stop_and_say_no_effect():
    """Two identical clicks with no regional screen change stop with 'the click had no effect'."""
    brain, provider, backend, _ = _live("click 746 519\n")
    result = asyncio.run(brain.run("open the video"))
    assert result.status == "stuck" and result.turns == 2
    assert len(provider.calls) == 2 and _clicks(backend) == 2
    assert result.error == "the click had no effect"


def test_doing_something_different_after_the_warning_continues():
    scripts = ["press return\n", "press return\n", "click 100 200\n", 'done "opened"\n']
    brain, provider, backend, _ = _live(
        scripts, decider=StubDecider({"risk": 0, "step_done": 0.9}), early_done_threshold=None
    )
    result = asyncio.run(brain.run("open the video"))
    assert result.status == "done" and result.turns == 4 and _clicks(backend) == 1
    assert "exactly the same actions as last turn: press return" in provider.calls[2]["messages"][1].content


def test_a_repeated_line_is_skipped_but_the_rest_of_the_turn_runs():
    scripts = ["press tab\n", "press tab\n", 'press tab\ntype "cats"\n', 'done "searched"\n']
    brain, provider, backend, _ = _live(
        scripts, decider=StubDecider({"risk": 0, "step_done": 0.9}), early_done_threshold=None
    )
    result = asyncio.run(brain.run("search cats"))
    assert result.status == "done"
    assert sum(e.kind == "key_down" for e in backend.posted) == 2
    assert any(e.kind == "unicode" for e in backend.posted)
    assert "press tab (skipped: the same action already ran" in provider.calls[3]["messages"][1].content


def _screen_moves_after_each_action(brain):
    run = brain.executor.execute

    async def execute(cmd, frame):
        res = await run(cmd, frame)
        # The screen moved: a new, changed frame arrives after each action. It
        # reuses the last frame's time, as a coarse clock (Windows) can: the
        # guard must not depend on timestamps to see the change.
        brain.ring.push(
            Frame(b"\xff\xd8moved" + bytes([brain.ring.seq]), 1280, 831, brain.ring.newest().t, display=DISPLAY)
        )
        return res

    brain.executor.execute = execute


def test_scrolling_that_moves_the_screen_is_not_stuck():
    brain, provider, backend, _ = _live("scroll 640 400 0 500\n", max_turns=5)
    _screen_moves_after_each_action(brain)
    result = asyncio.run(brain.run("find the pricing table"))
    assert result.status == "max_turns" and result.turns == 5


def test_the_same_click_that_keeps_changing_the_screen_is_not_stuck():
    """A wizard's Next button sits in the same place on every page: clicking it
    again is progress as long as each click changes the screen."""
    brain, provider, backend, _ = _live("click 900 700\n", max_turns=5)
    _screen_moves_after_each_action(brain)
    result = asyncio.run(brain.run("finish the setup wizard"))
    assert result.status == "max_turns" and result.turns == 5 and _clicks(backend) == 5
    assert not any("exactly the same actions" in c["messages"][1].content for c in provider.calls)


def test_the_same_click_stops_once_the_screen_stops_changing():
    """The wizard's last page: Next no longer changes anything, so the
    following repeats count and the run ends as stuck."""
    brain, provider, backend, _ = _live("click 900 700\n", max_turns=8)
    run = brain.executor.execute
    pages = iter(range(2))  # the first two clicks turn a page, later ones do nothing

    async def execute(cmd, frame):
        res = await run(cmd, frame)
        if next(pages, None) is not None:
            brain.ring.push(
                Frame(b"\xff\xd8page" + bytes([brain.ring.seq]), 1280, 831, brain.ring.newest().t, display=DISPLAY)
            )
        return res

    brain.executor.execute = execute
    result = asyncio.run(brain.run("finish the setup wizard"))
    # Clicks 1-2 turn pages, clicks 3-4 change nothing -> stopped with 'the click had no effect'.
    assert result.status == "stuck" and result.turns == 4 and _clicks(backend) == 4
    assert result.error == "the click had no effect"


def test_unrelated_clock_and_cursor_motion_do_not_bypass_click_stagnation():
    """Clock changes outside the click region and cursor motion inside it must not count as a screen change."""
    from io import BytesIO
    from PIL import Image, ImageDraw

    def make_shot(*, clock_color=(255, 0, 0), button_color=(200, 200, 200), cursor_at=None):
        img = Image.new("RGB", (640, 400), (240, 240, 240))
        d = ImageDraw.Draw(img)
        d.rectangle([560, 4, 636, 24], fill=clock_color)  # clock far from click (120, 200)
        d.rectangle([80, 180, 160, 220], fill=button_color)
        if cursor_at is not None:
            cx, cy = cursor_at
            d.rectangle([cx, cy, cx + 10, cy + 14], fill=(0, 0, 0))
        buf = BytesIO()
        img.save(buf, "JPEG", quality=92)
        return buf.getvalue()

    cursor_pos = [(100.0, 190.0)]
    brain, provider, backend, _ = _live("click 120 200\n", max_turns=5)
    brain.cursor = lambda: cursor_pos[0]
    shot0 = make_shot(clock_color=(255, 0, 0), cursor_at=(100, 190))
    brain.ring.clear()
    brain.ring.push(Frame(shot0, 640, 400, 0.0, display=DisplayGeometry(1, 0, 0, 640, 400, 1.0)))
    run = brain.executor.execute
    ticks = iter([((0, 255, 0), (110, 195)), ((0, 0, 255), (125, 205))])

    async def execute(cmd, frame):
        res = await run(cmd, frame)
        cc, cur = next(ticks, ((255, 255, 0), (130, 210)))
        cursor_pos[0] = (float(cur[0]), float(cur[1]))
        brain.ring.push(
            Frame(
                make_shot(clock_color=cc, cursor_at=cur),
                640,
                400,
                brain.clock.now(),
                display=DisplayGeometry(1, 0, 0, 640, 400, 1.0),
                changed=True,
            )
        )
        return res

    brain.executor.execute = execute
    result = asyncio.run(brain.run("click the button"))
    assert result.status == "stuck" and result.turns == 2
    assert result.error == "the click had no effect"


def test_click_with_no_screen_change_is_recorded_as_failed():
    # Live click with no regional screen change records the step as failed.
    brain, provider, _, _ = _live(["click 100 200\n", 'done "ok"\n'], verify_done=False, early_done_threshold=None)
    result = asyncio.run(brain.run("click button"))
    assert result.status == "done"
    assert brain.confirmed[0] == "click 100 200 (failed: screen did not change)"
    assert brain.timings[0].extra.get("step_failed") is True
    assert "click 100 200 failed: screen did not change" in provider.calls[1]["messages"][1].content

    # When the screen changes after the click, it stays ok.
    brain2, _, _, _ = _live(["click 100 200\n", 'done "ok"\n'], verify_done=False, early_done_threshold=None)
    _screen_moves_after_each_action(brain2)
    result2 = asyncio.run(brain2.run("click button"))
    assert result2.status == "done"
    assert brain2.confirmed[0] == "click 100 200 (ok)"
    assert not brain2.timings[0].extra.get("step_failed")

    # Dry-run never expects the screen to change and remains unaffected.
    dry_brain, _, _, _ = make(["click 100 200\n", 'done "ok"\n'], dry_run=True)
    dry_res = asyncio.run(dry_brain.run("click button"))
    assert dry_res.status == "done"
    assert dry_brain.confirmed[0] == "click 100 200 (ok, simulated)"


def test_scrolling_that_changes_nothing_is_stuck():
    brain, provider, backend, _ = _live("scroll 640 400 0 500\n")
    result = asyncio.run(brain.run("find the pricing table"))
    assert result.status == "stuck" and result.turns == 3


def test_prompt_requires_done_after_goal_satisfying_and_single_action_turns():
    from swoopdrop.brain.prompt import system_prompt

    for p_kwargs in ({}, {"platform": "macos", "app_client": True, "elements": True}):
        p = system_prompt(**p_kwargs)
        assert "When the goal is satisfied after the last action, you must end the reply with done" in p
        assert "For single-action tasks" in p and "in that same turn" in p


def test_single_action_task_click_wifi_finishes_in_one_turn_when_verified():
    from swoopdrop.decide.local import LocalDecider

    # Model omits `done` on Turn 1 for plain phrasing "click Wi-Fi", but the
    # click changes the screen cleanly -> finishes in 1 turn with no further turns.
    brain, provider, backend, _ = make(
        ["click 361 227\n", "click 361 227\n"],
        decider=LocalDecider(),
        dry_run=False,
        app_response_timeout_s=0.05,
        click_verify_timeout_s=0.1,
    )
    _screen_moves_after_each_action(brain)
    result = asyncio.run(brain.run("click Wi-Fi"))
    assert result.status == "done" and result.turns == 1
    assert len(provider.calls) == 1 and _clicks(backend) == 1

    # Without a verified screen change, it does not claim done prematurely and
    # still triggers the stagnation guard on repeat.
    fail_brain, fail_provider, fail_backend, _ = make(
        ["click 361 227\n", "click 361 227\n"],
        decider=LocalDecider(),
        dry_run=False,
        app_response_timeout_s=0.01,
        click_verify_timeout_s=0.01,
    )
    fail_res = asyncio.run(fail_brain.run("click Wi-Fi"))
    assert fail_res.status == "stuck" and fail_res.turns == 2
    assert fail_res.error == "the click had no effect"


def test_multi_step_phrasing_does_not_early_finish_as_single_action():
    from swoopdrop.brain.loop import is_single_action_task

    assert is_single_action_task("click Wi-Fi")
    assert is_single_action_task("Click on the Gmail tab")
    assert is_single_action_task("please press return")
    assert not is_single_action_task("click Wi-Fi and connect to Home")
    assert not is_single_action_task("open Settings, then click Wi-Fi")
    assert not is_single_action_task("finish the setup wizard")


def test_prompt_includes_gmail_draft_url_rule_for_mac_app():
    from swoopdrop.brain.prompt import system_prompt

    app = system_prompt(platform="macos", app_client=True)
    assert "Chrome's Tab Search" in app and "cmd+shift+a" in app
    assert "press c to start a message" in app and "Never send." in app
    assert "Chrome's Tab Search" not in system_prompt(platform="macos", app_client=False)


def test_form_filling_task_gets_higher_turn_limit():
    from swoopdrop.brain.loop import effective_max_turns, is_form_task

    assert is_form_task("Open the Gmail tab and draft a mail to swati@gmail.com")
    assert is_form_task("fill out the signup form")
    assert not is_form_task("click Wi-Fi")
    assert effective_max_turns("fill out the registration form", 6) == 10
    assert effective_max_turns("click Wi-Fi", 6) == 6
    assert effective_max_turns("fill out the registration form", 3) == 3

    # 7-turn form-filling task finishes under default max_turns=6 (bumped to 10),
    # while a 7-turn non-form task hits max_turns at 6.
    turns = [f"wait 10\n" for _ in range(6)] + ['done "submitted"\n']
    form_brain, form_provider, _, _ = make(turns, max_turns=6)
    form_res = asyncio.run(form_brain.run("fill out the registration form"))
    assert form_res.status == "done" and form_res.turns == 7
    assert "Turn 1 of 10" in form_provider.calls[0]["messages"][1].content

    plain_brain, _, _, _ = make(turns, max_turns=6)
    plain_res = asyncio.run(plain_brain.run("do seven unrelated clicks"))
    assert plain_res.status == "max_turns" and plain_res.turns == 6


def test_prompt_tells_the_model_to_say_why_instead_of_claiming_done():
    from swoopdrop.brain.prompt import system_prompt

    p = system_prompt(platform="macos", app_client=True)
    assert "Never write done for a task you could not do" in p
