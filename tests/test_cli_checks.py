import swoopdrop.cli_checks as cc


def fake_run(code, out):
    return lambda cmd, timeout=20.0: (code, out)


def test_agy_not_installed(monkeypatch):
    monkeypatch.setattr(cc, "find_agy", lambda: None)
    status, fix = cc.check_agy()
    assert status == "not installed" and fix


def test_agy_signed_in(monkeypatch):
    monkeypatch.setattr(cc, "find_agy", lambda: "/x/agy")
    monkeypatch.setattr(cc, "_run", fake_run(0, "Quota:\nGemini Models  Weekly Limit Remaining  31%  2026-12-23 23:02 +03"))
    assert cc.check_agy() == ("ready (usage readable)", None)


def test_agy_needs_login(monkeypatch):
    monkeypatch.setattr(cc, "find_agy", lambda: "/x/agy")
    monkeypatch.setattr(cc, "_run", fake_run(1, "Error: authentication required. Run 'agy' to log in"))
    status, fix = cc.check_agy()
    assert "not signed in" in status and fix


def test_agy_output_changed(monkeypatch):
    monkeypatch.setattr(cc, "find_agy", lambda: "/x/agy")
    monkeypatch.setattr(cc, "_run", fake_run(0, "something new"))
    status, fix = cc.check_agy()
    assert "unexpected" in status and fix


def test_agy_timeout(monkeypatch):
    monkeypatch.setattr(cc, "find_agy", lambda: "/x/agy")
    monkeypatch.setattr(cc, "_run", fake_run(None, ""))
    assert cc.check_agy()[1]


def test_opencode_ready_and_model_missing(monkeypatch):
    monkeypatch.setattr(cc, "find_opencode", lambda: "/x/opencode")
    monkeypatch.setattr(cc, "_run", fake_run(0, "opencode/nemotron-3.5-super-vl-free\nother"))
    assert cc.check_opencode()[1] is None
    monkeypatch.setattr(cc, "_run", fake_run(0, "opencode/other-free"))
    status, fix = cc.check_opencode()
    assert "not listed" in status and fix


def test_opencode_not_installed(monkeypatch):
    monkeypatch.setattr(cc, "find_opencode", lambda: None)
    assert cc.check_opencode()[0] == "not installed"
