"""Images are stamped with a fixed time (#304): tools/fs.py runs the host
tool with TRYFS_TIME, 2026-01-01 unless the environment sets another, so
the same tree builds the same image whatever the date, and the step
counts of a boot or the benchmark do not move with the calendar."""

from tools import benchmark, fs
from tools.fs import Filesystem


def build() -> bytes:
    made = Filesystem.new(27)
    made.mkdir("etc")
    made.write("etc/motd", "hello\n")
    return made.image.read_bytes()


def test_two_builds_are_the_same_image():
    assert build() == build()


def test_what_is_made_has_the_build_time_the_benchmark_boots_at():
    made = Filesystem.new(27)
    made.write("f", "x")
    node = made.stat("f")
    assert fs.BUILD_TIME == benchmark.CLOCK == 1767225600
    for t in (node.atime, node.mtime, node.ctime, node.btime):
        assert (t.secs, t.nanos) == (fs.BUILD_TIME, 0)


def test_the_environment_may_set_another(monkeypatch):
    monkeypatch.setenv("TRYFS_TIME", "1800000000")
    made = Filesystem.new(27)
    made.write("f", "x")
    assert made.stat("f").mtime.secs == 1800000000
