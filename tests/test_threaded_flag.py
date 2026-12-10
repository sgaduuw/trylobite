"""trystd's THREADED flag is read on every allocation, print and
environment lookup (LibLock::needed). A Relaxed load of one tryte is a
plain `lt` on detrytus (detrytus#115, docs/rust.md, Atomics), so reading
it takes no lock; had it gone through the atomics lock, every allocation
would cost two lock round trips more."""

import re

from tests.kernel import ROOT
from tests.test_trynum import translated


def test_reading_threaded_takes_no_lock():
    source = translated(ROOT / "bin" / "rthreads" / "main.rs")
    lines = [line.split("#")[0].strip() for line in source.splitlines()]
    lines = [line for line in lines if line]
    loads = [
        i
        for i, line in enumerate(lines)
        if re.fullmatch(r"la\s+(\w+), \S+8THREADED\S*", line)
        and lines[i + 1].startswith("lt ")
    ]
    assert loads, "no load of THREADED in rthreads"
    for i in loads:
        assert "ll$lock" not in lines[i - 1], lines[i - 2 : i + 3]
        assert "ll$unlock" not in lines[i + 2], lines[i - 2 : i + 4]
