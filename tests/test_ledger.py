from swoopdrop.brain.ledger import Ledger, classify


def test_classify():
    assert classify("ok") == (True, "")
    assert classify("ok, simulated") == (True, "")
    assert classify("failed: screen did not change") == (False, "failed: screen did not change")
    assert classify("error: open_not_found")[0] is False
    assert classify("denied: risky")[0] is False


def test_empty_ledger_renders_nothing():
    assert Ledger("t").render() == ""


def test_steps_and_failures_are_marked():
    g = Ledger("t")
    g.add(1, "click 5 5", "ok")
    g.add(1, "type \"Jev\"", "failed: screen did not change")
    out = g.render()
    assert "turn 1: click 5 5 -> ok" in out
    assert 'type "Jev" -> NOT DONE (failed: screen did not change)' in out
    assert 'Approaches that did not work' in out and 'type "Jev"' in out


def test_consecutive_repeats_collapse_with_a_count():
    g = Ledger("t")
    g.add(1, "click 5 5", "ok")
    g.add(2, "click 5 5", "ok")
    assert "turns 1-2: click 5 5 x2 -> ok" in g.render()


def test_failed_approach_that_later_worked_is_not_listed():
    g = Ledger("t")
    g.add(1, "click 5 5", "failed: screen did not change")
    g.add(2, "click 5 5", "ok")
    assert "Approaches that did not work" not in g.render()


def test_did_matches_only_successful_commands():
    g = Ledger("t")
    g.add(1, "press cmd+t", "ok")
    g.add(1, "click 9 9", "error: x")
    assert g.did("press cmd+t") and not g.did("click 9 9")


def test_only_the_latest_steps_are_shown():
    g = Ledger("t")
    for i in range(20):
        g.add(i, f"click {i} {i}", "ok")
    out = g.render()
    assert "(+6 earlier steps not shown)" in out
    assert "click 19 19" in out and "click 0 0" not in out


def test_facts_dedupe_and_cap():
    g = Ledger("t")
    for i in range(12):
        g.note(f"fact {i}")
    g.note("fact 11")
    assert len(g.facts) == 8 and g.facts[-1] == "fact 11"
    assert "Facts to keep:" in g.render()


def test_long_commands_are_trimmed():
    g = Ledger("t")
    g.add(1, "type " + "x" * 500, "ok")
    assert len(g.entries[0].command) == 120


def test_stale_target_is_not_listed_as_a_failed_approach():
    g = Ledger("t")
    g.add(1, "click 5 5", "error: stale_target")
    out = g.render()
    assert "NOT DONE" in out
    assert "Approaches that did not work" not in out
