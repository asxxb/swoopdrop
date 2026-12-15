"""~/.swoopdrop holds local state, so it must stay private (0700)."""

import pytest

from swoopdrop.tasks import TaskStore


def mode(path):
    return path.stat().st_mode & 0o777


@pytest.fixture
def home(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    return tmp_path


def test_task_store_creates_a_private_data_dir(home):
    TaskStore(home / ".swoopdrop" / "tasks.sqlite").close()
    assert mode(home / ".swoopdrop") == 0o700
