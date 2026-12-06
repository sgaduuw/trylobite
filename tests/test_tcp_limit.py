"""Per-listener TCP limits and reservations (ipd,
user/rust/ipd/src/tcp.rs: `count`, `reserved`, admission). A SYN past
its listener's limit is dropped; an outgoing connect, or a SYN to the
echo service, takes only an entry no listener holds back. Each case of
tests/tcplimit.rs runs on its own machine, on a looped link."""

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image

CASES = (
    "limit",
    "default",
    "reserve",
    "overcommit",
    "release",
    "closing",
    "outgoing",
    "echo",
)


@pytest.mark.parametrize("case", CASES)
def test_tcp_limit(case):
    shell = assemble_file(ROOT / "shell.s")
    disk = bin_disk(programs=(ROOT / "tests/tcplimit.rs",))
    result = run_image(
        shell,
        input=f"tcplimit {case}\n",
        disk=disk,
        link="loop",
        # 3^6 pages: shell.s's 243, ipd's own 6 and its heap for the most
        # entries a case holds at once (9: default's four pairs and a
        # fifth connecting end; reserve's new pair beside an old end not
        # yet free) at 8 pages each (72), rounded up to a power of 3, as
        # tests/test_tcp_threads.py's tcpmany.
        ram_pages=729,
        # The longest case (reserve, echo) takes about 1,900,000 steps on
        # 1 or 3 harts (measured 2026-12-06): its waits are idle ticks,
        # which cost no steps. Ten times that.
        max_steps=20_000_000,
    )
    assert result.exit_code == 0, result.console
    assert f"ok {case}\n" in result.after_boot, result.after_boot
