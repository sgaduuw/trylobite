"""The file server's stack (servers/fsd/fsd.s, fs_main; include/layout.s,
FS_STACK_PAGES): it maps its stack pages at boot, so that no page is
taken while it serves a call, where one the kernel has not got would
end it with the call half done; and tools/server.py refuses a build
whose deepest chain of calls could reach past them."""

import pytest

from tests.test_files import disk, open_, report, run, said, string
from tests.test_files_rename import rename
from tools import fs, server
from tools.fs import PAGE, Filesystem
from tools.kernel import BuildError

FSD = server.SERVERS["fsd"]

L = fs.L

# The file server's process number and its page count from procinfo,
# once it has registered, which it does only after it has started.
PAGES_AFTER_BOOT = """
        li    a0, SYS_LOOKUP
        la    a1, fs_name
        li    a2, LOOKUP_WAIT
        sys
        mv    s1, a0
        li    a0, SYS_PROC
        mv    a1, s1
        la    a2, pinfo
        sys
        la    t0, pinfo
        lw    a1, PI_PAGES(t0)
        li    t0, 100
        mul   a1, a1, t0
        add   a1, a1, s1               # pages * 100 + its number
        li    a0, SYS_EXIT
        sys
fs_name: .string "fs"
        .align 3
pinfo:  .words PROCINFO / 3
"""


def test_the_file_server_has_its_stack_pages_from_boot():
    # No disk, so that the record can be read after the run (Run.words):
    # fs_main maps the pages before the server looks for a filesystem.
    result = run(PAGES_AFTER_BOOT)
    pages, pid = divmod(result.code_of(0), 100)
    k = result.image.symbols
    at = result.procs() + pid * k["PCB_SIZE"]
    stack, mapped = result.words([at + k["PCB_STACK"], at + k["PCB_MAPPED"]])
    assert stack == L["FS_STACK_PAGES"]
    # procinfo counts them: its tables and every page its leaf maps.
    assert pages == L["PAGES_PER_PROCESS"] - 1 + mapped


def chain(depth: int) -> str:
    """A translation whose one chain of calls takes depth trytes: the
    entry's frame and its callee's."""
    return f"""
fsd_main:
        addi  sp, sp, -366
        call  f
f:
        addi  sp, sp, -{depth - 366}
        ret
"""


def test_the_build_fits_the_deepest_call_in_the_stack_mapped_at_boot():
    # Down to the lowest word fs_main's store maps, V_USER - 9840 -
    # FS_STACK_PAGES * PAGE, less the assembly's largest frame, which the
    # translation's frames leave out.
    leaf = server.asm_leaf([p.read_text() for p in FSD.asm])
    budget = 9840 + L["FS_STACK_PAGES"] * L["PAGE"] - leaf
    assert server.stack_budget(FSD) == budget
    assert leaf >= 3  # fs_find's word at least (servers/fsd/fs_find.s)
    assert server.check_stack(chain(budget - 3), FSD) == budget - 3
    assert server.check_stack(chain(budget), FSD) == budget
    with pytest.raises(BuildError, match=rf"may take {budget + 1} trytes.*fsd_main"):
        server.check_stack(chain(budget + 1), FSD)


def test_the_largest_assembly_frame_is_kept_off_the_stack():
    # A frame the translation cannot see: the largest of the assembly's,
    # however many functions there are and however a frame is made.
    fsd = "fs_a:\n        addi  sp, sp, -3\n        ret\n"
    more = "fs_b:\n        addi  sp, sp, -12\n        addi  sp, sp, -6\n        ret\n"
    assert server.asm_leaf([fsd]) == 3
    assert server.asm_leaf([fsd, more]) == 18
    assert server.asm_leaf([]) == 0


def seek_and_read(block: int) -> str:
    """A tryte of the file open as s4, from its block'th block."""
    return f"""
        li    a0, SYS_IOCALL
        mv    a1, s4
        li    a2, IO_LSEEK
        li    a3, {block} * PAGE
        li    a4, SEEK_SET
        sys
        li    a0, SYS_READ
        mv    a1, s4
        la    a2, buf
        li    a3, 1
        sys"""


def pages_and_free(pages: str, free: str) -> str:
    """The file server's (s1's) pages from procinfo in one register, the
    machine's free pages in another; a0 the first."""
    return f"""
        li    a0, SYS_PROC
        mv    a1, s1
        la    a2, pinfo
        sys
        la    t0, pinfo
        lw    {pages}, PI_PAGES(t0)
        li    a0, SYS_INFO
        la    a1, info
        sys
        la    t0, info
        lw    {free}, SI_FREE(t0)
        mv    a0, {pages}"""


def test_the_deepest_call_takes_no_page():
    # The Rust build's deepest chain when this was written (tools/server.py's
    # stack_depth) is a rename that replaces a file with extents, which go:
    # rename_into, drop_link, free_data, then the tree's put. The Tryst
    # build's is a write down through Fs::put to the disk call; the page
    # check below holds for either, but it drives the Rust one's chain.
    # Reading a tryte from each of ten blocks first makes all NWIN block
    # windows, which are made as blocks come in (win.rs), so that a page
    # the rename takes could only be its stack's; the heap is the server's
    # from its start.
    assert L["NWIN"] < 10
    program = report(
        """
        li    a0, SYS_LOOKUP
        la    a1, fs_name
        li    a2, LOOKUP_WAIT
        sys
        mv    s1, a0""",
        open_("big") + "\n        mv    s4, a0",
        *[seek_and_read(k) for k in range(10)],
        pages_and_free("s2", "s3"),
        rename("a", "b"),
        pages_and_free("s5", "s6") + "\n        sub   a0, s5, s2",
        "        sub   a0, s6, s3",
        data="""
        .align 3
pinfo:  .words PROCINFO / 3
info:   .words SYSINFO / 3
"""
        + string("fs_name", "fs")
        + string("big", "big")
        + string("a", "a")
        + string("b", "b"),
    )
    on = disk(40, big="o" * (10 * PAGE), a="new", b="o" * (PAGE + 1))
    free_blocks = len(Filesystem.load(on[0]).free_blocks())
    numbers = said(run(program, disk=on))
    # The server's number, big's descriptor, ten reads, the server's
    # pages, the rename's answer, then what moved across it.
    assert len(numbers) == 16, numbers
    _, _, *reads, _, renamed, more_pages, less_free = numbers
    assert reads == [1] * 10
    assert renamed == 0
    made = Filesystem.load(on[0])
    assert made.read("b") == "new"
    assert len(made.free_blocks()) == free_blocks + 2  # b's extent freed
    assert more_pages == 0  # the server's pages, its stack's among them
    assert less_free == 0  # and the machine's free pages


def through_a_pointer(depth: int) -> str:
    """fsd_main calls f, which calls g only through a pointer, g's
    address in data as the translation writes a vtable."""
    return f"""
fsd_main:
        addi  sp, sp, -366
        call  f
f:
        addi  sp, sp, -6
        lw    t4, 0(a0)
        jalr  ra, 0(t4)
        addi  sp, sp, 6
        ret
g:
        addi  sp, sp, -{depth - 372}
        addi  sp, sp, {depth - 372}
        ret
vtable:
        .tryte (g) % 256, (g) / 256 % 256, (g) / 65536 % 256, (g) / 16777216 % 256
"""


def test_a_call_through_a_pointer_counts_against_the_stack():
    stack = server.stack_budget(FSD)
    with pytest.raises(BuildError):
        server.check_stack(through_a_pointer(stack + 3), FSD)
    assert server.check_stack(through_a_pointer(stack), FSD) == stack
    # Any entry of a vtable's line, not only its first.
    shallow = (
        through_a_pointer(stack + 3).replace(
            ".tryte (g) % 256,", ".tryte (h) % 256, (h) / 256 % 256, (g) % 256,"
        )
        + "h:\n        ret\n"
    )
    with pytest.raises(BuildError):
        server.check_stack(shallow, FSD)
