import os
import time

from swoopdrop.telemetry import prune_runs


def make(d, name, size=10, age=0):
    p = d / name
    p.write_bytes(b"x" * size)
    t = time.time() - age
    os.utime(p, (t, t))
    return p


def test_oldest_files_go_first_when_over_the_count(tmp_path):
    old = make(tmp_path, "a.jsonl", age=300)
    mid = make(tmp_path, "b.jsonl", age=200)
    new = make(tmp_path, "c.jsonl", age=100)
    assert prune_runs(tmp_path, max_files=2) == 1
    assert not old.exists() and mid.exists() and new.exists()


def test_size_cap_deletes_oldest_until_under(tmp_path):
    a = make(tmp_path, "a.jsonl", size=60, age=300)
    b = make(tmp_path, "b.jsonl", size=60, age=200)
    c = make(tmp_path, "c.jsonl", size=60, age=100)
    prune_runs(tmp_path, max_files=100, max_bytes=100)
    assert not a.exists() and not b.exists() and c.exists()


def test_current_session_file_is_never_deleted(tmp_path):
    cur = make(tmp_path, "cur.jsonl", size=500, age=900)
    other = make(tmp_path, "other.jsonl", size=10, age=10)
    prune_runs(tmp_path, keep=cur, max_files=1, max_bytes=100)
    assert cur.exists() and not other.exists()


def test_other_files_and_symlinks_are_left_alone(tmp_path):
    note = make(tmp_path, "notes.txt", age=999)
    target = make(tmp_path, "real.jsonl", age=1)
    link = tmp_path / "link.jsonl"
    link.symlink_to(target)
    prune_runs(tmp_path, max_files=0, max_bytes=0)
    assert note.exists() and link.is_symlink()


def test_missing_folder_is_not_an_error(tmp_path):
    assert prune_runs(tmp_path / "nope") == 0
