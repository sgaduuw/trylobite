"""Threads of one process, each waiting in a TCP read at once: ipd's held
calls are one per calling thread (user/rust/ipd/src/held.rs), so they
wait together and are answered in any order. tests/tcpthreads.rs runs
both directions on a looped link."""

from tests.kernel import ROOT, assemble_file, bin_disk, run_image


def test_threads_wait_in_reads_at_once():
    shell = assemble_file(ROOT / "shell.s")
    disk = bin_disk(programs=(ROOT / "tests/tcpthreads.rs",))
    result = run_image(
        shell, input="tcpthreads\n", disk=disk, link="loop", max_steps=400_000_000
    )
    assert result.exit_code == 0, result.console
    out = result.after_boot
    assert out.count("to 1\nto 2\nto 3\nok\n") == 2, out


def test_more_than_eight_connections_at_once():
    """Six loopback connections, all accepted before any closes, are twelve
    of ipd's entries, each taking 8 pages of its heap (tests/tcpmany.rs)."""
    shell = assemble_file(ROOT / "shell.s")
    disk = bin_disk(programs=(ROOT / "tests/tcpmany.rs",))
    result = run_image(
        shell,
        input="tcpmany\n",
        disk=disk,
        link="loop",
        # 3^6 pages: shell.s's 243, 12 entries of ipd's heap at 8 pages
        # each (96) and its own 6, rounded up to a power of 3.
        ram_pages=729,
        max_steps=400_000_000,
    )
    assert result.exit_code == 0, result.console
    assert "ok 6\n" in result.after_boot, result.after_boot
