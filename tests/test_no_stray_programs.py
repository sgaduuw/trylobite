"""bin/ and sbin/ hold only program directories (#212): a program file
left directly in either, the layout before the move (a branch merged
from before it can bring one), is built by neither make nor bin_disk."""

from tests import kernel


def test_bin_and_sbin_hold_only_program_directories():
    stray = sorted(
        f"{home}/{p.name}"
        for home in ("bin", "sbin")
        for p in (kernel.ROOT / home).iterdir()
        if p.is_file() and p.suffix in (".rs", ".s", ".tc")
    )
    assert stray == []
