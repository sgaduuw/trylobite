"""IO_TIMEOUT: a TCP connection's read and write time limits (ipd,
user/rust/ipd/src/held.rs; trystd's TcpStream::set_read_timeout and
set_write_timeout). tests/tcptimeout.rs checks each on a looped link:
a read that times out and reads later, a write whose peer stops reading
and one whose peer keeps reading past the limit, refusals, and no
limit."""

from tests.kernel import ROOT, assemble_file, bin_disk, run_image


def test_io_timeout():
    shell = assemble_file(ROOT / "shell.s")
    disk = bin_disk(programs=(ROOT / "tests/tcptimeout.rs",))
    result = run_image(
        shell, input="tcptimeout\n", disk=disk, link="loop", max_steps=400_000_000
    )
    assert result.exit_code == 0, result.console
    out = result.after_boot
    for line in (
        "read timed out",
        "read after: x",
        "write partial",
        "write timed out",
        "write drained",
        "negative refused",
        "file refused",
        "none waits",
        "ok",
    ):
        assert line + "\n" in out, out
