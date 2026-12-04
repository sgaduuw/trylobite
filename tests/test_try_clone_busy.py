"""trystd's OwnedFd::try_clone passes over a descriptor a server has
reserved for another thread's call (lib/rust/trystd/src/fs.rs)."""

import re

from tests.kernel import ROOT, assemble_file, bin_disk, run_image

RCLONE = ROOT / "tests" / "rclone.rs"


def test_try_clone_passes_over_a_descriptor_reserved_for_another_threads_open():
    shell = assemble_file(ROOT / "shell.s")
    disk = bin_disk(programs=(RCLONE,), notes="hello notes\n")
    result = run_image(shell, input="rclone\n", disk=disk, max_steps=400_000_000)
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert "clones true busy 0 other 0 opened 150\n" in out, out


RCCLONE = ROOT / "tests" / "rcclone.rs"


def test_try_clone_passes_over_the_descriptor_a_waiting_connect_reserved():
    # Deterministic: the IP server holds the reservation for the whole
    # connect, and rcclone clones only after the server has answered a
    # later call of its own, so after the connect's turn reserved.
    shell = assemble_file(ROOT / "shell.s")
    disk = bin_disk(programs=(RCCLONE,))
    result = run_image(
        shell, input="rcclone\n", disk=disk, link="loop", max_steps=100_000_000
    )
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert "during 4 failed true after 3\n" in out, out
