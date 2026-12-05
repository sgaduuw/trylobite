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
