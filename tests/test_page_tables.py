"""A process's page tables under PAGES (tryst/kernel/space.tst): an entry
another of its threads mapped first stays, and the page cleared for it goes
back. With the kernel lock held no two threads can race to one entry, so the
race is made: a kernel whose window() does not look first maps a window that
is there already."""

import pytest

from tests.kernel import build, build_ram_pages, exit_with, kernel_with, run_image

# window() asks whether the window has a page before it takes one.
LOOKS = "        beqz  a0, k$space.window$5\n"
LOOKS_NOT = "        j     k$space.window$5\n"


def window(k: int) -> str:
    return f"""
        li    a0, SYS_WINDOW
        li    a1, {k}
        sys"""


# The free pages, the window twice with a word stored between, the word
# read back and the free pages again: exits (pages gone) x 100 + the word.
PROGRAM = f"""
        li    a0, SYS_INFO
        la    a1, info
        sys
        la    t0, info
        lw    s2, SI_FREE(t0)
        {window(2)}
        li    t0, V_BLOCK + PAGE * 2
        li    t1, 7
        sw    t1, 0(t0)
        {window(2)}
        li    t0, V_BLOCK + PAGE * 2
        lw    s4, 0(t0)
        li    a0, SYS_INFO
        la    a1, info
        sys
        la    t0, info
        lw    s3, SI_FREE(t0)
        sub   a1, s2, s3
        li    t0, 100
        mul   a1, a1, t0
        add   a1, a1, s4
        {exit_with("a1")}
info:   .words SYSINFO / 3
"""


@pytest.mark.parametrize("raced", [False, True], ids=["as-built", "raced"])
def test_a_second_map_of_an_entry_keeps_the_first_and_gives_its_page_back(raced):
    kernel = str(kernel_with("kernel-tryst.s", LOOKS, LOOKS_NOT)) if raced else None
    image = build(PROGRAM, **({"kernel": kernel} if kernel else {}))
    result = run_image(image, build_ram_pages(image, False))
    # One page gone, for the window, and the word in it still there.
    assert result.code_of(0) == 1 * 100 + 7
