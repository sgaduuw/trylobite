"""Every program of bin/ and sbin/ stays in the pages it takes today (#270):
one that grows into a page more needs that page more of RAM in every
process that runs it, so it is a change for the owner to accept, not one
to find later by comparing sizes by hand.

The pages are the kernel's (kernel/rust/trykern/src/mm.rs, exec): an
image's first EXEC_LOW (9,843) trytes share the process's own page, and
each further PAGE (19,683) trytes take a page more. The image is the
program file less its EXEC_HEAD (6) trytes of header, the size the
kernel reads.

PAGES records how many pages past its own each program takes; a program
it does not name takes none. A program of bin/ or sbin/ that ends in a
later page fails the test, and so does one that ends in an earlier page
than recorded, so that lowering PAGES after a shrink keeps the record
tight. The tests' own programs (tests/*.rs and the like) are held to
PAGES too, but only reported, as warnings: they are not shipped, and the
test machine has room (decision 9 of the #223 plan,
docs/superpowers/plans/2026-12-10-programs-trynum.md)."""

import warnings

import pytest

from tests import kernel
from tools.fs import PAGE, L

EXEC_LOW = L["EXEC_LOW"]
EXEC_HEAD = L["EXEC_HEAD"]

# Pages past the process's own page each program takes (above, in mm.rs),
# as built at the pinned detrytus. Change a number only with the change
# that moves the program, and say so in its pull request.
PAGES = {
    "bin/chown": 1,
    "bin/cp": 1,
    "bin/date": 1,
    "bin/diff": 1,
    "bin/fetch": 1,
    "bin/find": 1,
    "bin/host": 1,
    "bin/id": 1,
    "bin/kill": 1,
    "bin/less": 1,
    "bin/login": 2,
    "bin/ls": 1,
    "bin/nc": 1,
    "bin/passwd": 1,
    "bin/ping": 1,
    "bin/ps": 1,
    "bin/rfact": 1,
    "bin/rsort": 1,
    "bin/rthreads": 1,
    "bin/sh": 5,
    "bin/sort": 1,
    "bin/stat": 1,
    "bin/su": 1,
    "bin/tar": 1,
    "bin/tee": 1,
    "bin/telnet": 1,
    "bin/top": 1,
    "bin/vi": 2,
    "bin/whoami": 1,
    "bin/xargs": 1,
    "sbin/dhcp": 1,
    "sbin/fsck": 3,
    "sbin/httpd": 3,
    "sbin/ntpctl": 1,
    "sbin/ntpd": 1,
    "sbin/svcd": 2,
    "sbin/svctl": 2,
    "sbin/telnetd": 1,
    "tests/asuser.rs": 1,
    "tests/fill.rs": 1,
    "tests/rcclone.rs": 1,
    "tests/rclock.rs": 1,
    "tests/rclone.rs": 1,
    "tests/rcrypto.rs": 4,
    "tests/redges.rs": 4,
    "tests/renv.rs": 2,
    "tests/rexit.rs": 1,
    "tests/rfloat.rs": 1,
    "tests/rpipe.rs": 1,
    "tests/rsay.rs": 1,
    "tests/rsig.rs": 2,
    "tests/rstd.rs": 4,
    "tests/rtime.rs": 1,
    "tests/rtrynum.rs": 1,
    "tests/sshunimp.rs": 5,
    "tests/substgrab.rs": 1,
    "tests/svcparse.rs": 1,
    "tests/tcpfill.rs": 1,
    "tests/tcplimit.rs": 2,
    "tests/tcpmany.rs": 1,
    "tests/tcpthreads.rs": 1,
    "tests/tcptimeout.rs": 1,
}

# Programs of bin/ and sbin/ that may cross into a page more: the SSH
# programs, which carry the protocol and its cryptography and are expected
# to grow with it (decision 11 of the #223 plan). Each pull request that
# changes them still reports their sizes and pages before and after.
MAY_CROSS = {"bin/ssh", "bin/ssh-keygen", "sbin/sshd"}


def image_size(source) -> int:
    """The trytes of a program's image: its file less the header."""
    return len(kernel.built(source)) - EXEC_HEAD


def pages_past_own(size: int) -> int:
    """The pages past the process's own an image of `size` trytes takes,
    by mm.rs's rule."""
    return 0 if size <= EXEC_LOW else -(-(size - EXEC_LOW) // PAGE)


def name(source) -> str:
    """The program's name in PAGES: where it goes on the disk for those of
    bin/ and sbin/, its path in the repository for the tests' own."""
    if source in kernel.own_sources():
        return str(source.relative_to(kernel.ROOT))
    return kernel.disk_path(source)


def moved(source) -> str | None:
    """What is wrong with a program's pages against PAGES, or None."""
    size, want = image_size(source), PAGES.get(name(source), 0)
    have = pages_past_own(size)
    room = EXEC_LOW + want * PAGE
    if have > want:
        return (
            f"{name(source)}: {size:,} trytes, {size - room:,} over its pages'"
            f" {room:,} (PAGES records {want} past the process's own page,"
            f" it now takes {have})"
        )
    if have < want:
        return (
            f"{name(source)}: {size:,} trytes, {have} pages past the process's"
            f" own, where PAGES records {want}: lower PAGES to {have}"
        )
    return None


def test_pages_names_only_programs_there_are():
    """A misspelt or stale name in PAGES or MAY_CROSS would hold nothing."""
    names = {name(s) for s in [*kernel.bin_sources(), *kernel.own_sources()]}
    assert set(PAGES) - names == set()
    assert MAY_CROSS - names == set()
    assert MAY_CROSS.isdisjoint(PAGES)


def test_page_rule_is_the_kernels():
    """The edges of mm.rs's rule, so a slip here cannot pass every program."""
    assert pages_past_own(EXEC_LOW) == 0
    assert pages_past_own(EXEC_LOW + 1) == 1
    assert pages_past_own(EXEC_LOW + PAGE) == 1
    assert pages_past_own(EXEC_LOW + PAGE + 1) == 2


def test_bin_and_sbin_programs_stay_in_their_pages():
    sources = [s for s in kernel.bin_sources() if name(s) not in MAY_CROSS]
    assert len(sources) > 50  # every program, not an empty glob
    wrong = [m for m in map(moved, sources) if m]
    if wrong:
        pytest.fail("programs left their pages:\n" + "\n".join(wrong), pytrace=False)


def test_test_programs_pages_are_reported():
    """Decision 9: a test program in another page is a warning, not a
    failure."""
    sources = kernel.own_sources()
    assert sources
    for message in filter(None, map(moved, sources)):
        warnings.warn(f"a test program left its pages: {message}", stacklevel=1)
