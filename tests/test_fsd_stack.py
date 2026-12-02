"""The file server's stack (user/fsd.s, fs_main; include/layout.s,
FS_STACK_PAGES): it maps its stack pages at boot, so that no page is
taken while it serves a call, where one the kernel has not got would
end it with the call half done; and tools/server.py refuses a build
whose deepest chain of calls could reach past them."""

from tests.test_files import run
from tools import fs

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
