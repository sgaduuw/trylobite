"""Each process's umask in the file server (user/rust/fsd/src/lib.rs):
FS_UMASK reads and sets it, a program started by spawnf inherits it, and
a process started any other way, or in a slot a process left, has the
default. open and mkdir make with their mode less the mask."""

from tests.kernel import wait_for
from tests.test_files import disk, disk_program, open_, report, run, said, string
from tests.test_files_write import after, mkdir, write
from tools import fs

L = fs.L
DEFAULT = L["UMASK_DEFAULT"]
OVER = L["UMASK_MAX"] + 1  # one bit more than a mask holds
MASK_077 = 0o077  # a mask that takes everything from group and others
MASK_027 = 0o027  # one that takes write from the group and all from others
CREATE = "O_WRONLY + O_CREAT"


def umask_call(mask: int | str) -> str:
    return f"""
        CALL_FS
        li    a2, FS_UMASK
        li    a3, {mask}
        sys"""


def test_set_gives_the_old_mask_and_keep_id_reads():
    program = report(
        umask_call("KEEP_ID"),
        umask_call(MASK_077),
        umask_call("KEEP_ID"),
        umask_call(MASK_027),
        umask_call("KEEP_ID"),
    )
    assert said(run(program, disk=disk())) == [
        DEFAULT,
        DEFAULT,
        MASK_077,
        MASK_077,
        MASK_027,
    ]


def test_a_mask_outside_the_permission_bits_is_refused():
    program = report(umask_call(OVER), umask_call(-2), umask_call("KEEP_ID"))
    assert said(run(program, disk=disk())) == [L["E_INVAL"], L["E_INVAL"], DEFAULT]


def test_a_program_started_by_spawnf_inherits_the_mask_and_cannot_change_its_parents():
    child = disk_program("""
        CALL_FS
        li    a2, FS_UMASK
        li    a3, 0
        sys
        mv    a1, a0
        li    a0, SYS_EXIT
        sys
""")
    program = report(
        umask_call(MASK_077),
        """
        CALL_FS
        li    a2, FS_SPAWN
        la    a3, mask
        li    a5, 0
        sys
        mv    s1, a0""",
        wait_for("s1") + "\n        mv    a0, a1",
        umask_call("KEEP_ID"),
        data=string("mask", "/bin/mask"),
    )
    on = disk(dirs=("bin",), bin__mask=child)
    assert said(run(program, disk=on)) == [DEFAULT, 3, MASK_077, MASK_077]


def umask_child(first: int | str = "KEEP_ID") -> str:
    """Sets the mask to `first` (KEEP_ID reads) and exits with the old one."""
    return f"""
        CALL_FS
        li    a2, FS_UMASK
        li    a3, {first}
        sys
        mv    a1, a0
        li    a0, SYS_EXIT
        sys
"""


def spawn_image(n: int) -> str:
    return f"""
        li    a0, SYS_SPAWN
        li    a1, {n}
        sys
        mv    s1, a0"""


def test_a_child_made_by_spawn_starts_with_the_default():
    # Covers the path that is not spawnf: a spawn never copies the mask.
    # It cannot see a stale NOTE_ENDED reset, since the slot is fresh; only
    # the reuse test below guards that.
    program = report(
        umask_call(MASK_077),
        spawn_image(1),
        wait_for("s1") + "\n        mv    a0, a1",
    )
    result = run(program, umask_child(), disk=disk())
    assert said(result) == [DEFAULT, 3, DEFAULT]


def test_a_reused_slot_starts_with_the_default():
    # Slots are handed out round the table, so the parent spawns (and
    # waits for, which frees the slot) the same child until one lands in
    # the first child's slot again. Each child reads its mask, then sets
    # 0, so a slot that kept its old tenant's mask shows as 0.
    child = """
        CALL_FS
        li    a2, FS_UMASK
        li    a3, KEEP_ID
        sys
        mv    s1, a0
        CALL_FS
        li    a2, FS_UMASK
        li    a3, 0
        sys
        mv    a1, s1
        li    a0, SYS_EXIT
        sys
"""
    program = report(
        spawn_image(1),
        wait_for("s1") + "\n        mv    a0, a1",
        f"""
1:      li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s2, a0
        {wait_for("s2")}
        mv    s3, a1
        bne   s2, s1, 1b
        mv    a0, s2""",
        "        mv    a0, s3",
    )
    result = run(program, child, disk=disk(), max_steps=100_000_000)
    said_ = said(result)
    assert said_[0] == said_[2]  # the second came to the first's slot
    assert said_ == [3, DEFAULT, 3, DEFAULT]


def test_open_and_mkdir_make_with_the_mode_less_the_umask():
    program = report(
        umask_call(MASK_027),
        open_("a", CREATE, str(0o666)),
        open_("b", CREATE, str(0o777)),
        mkdir("d", str(0o777)),
        open_("c", CREATE, str(0o4755)),
        umask_call(0),
        open_("e", CREATE, str(0o600)),
        data="".join(string(n, n) for n in "abcde"),
    )
    on = disk()
    assert said(run(program, disk=on)) == [DEFAULT, 0, 1, 0, 2, MASK_027, 3]
    made = after(on)
    modes = {n: made.stat(n).mode for n in "abcde"}
    assert modes == {
        "a": 0o640,
        "b": 0o750,
        "c": 0o4750,  # a special bit is not a permission the mask takes
        "d": 0o750,
        "e": 0o600,
    }


def test_a_special_bit_survives_the_umask():
    program = report(
        umask_call(L["UMASK_MAX"]),
        open_("s", CREATE, str(0o7777)),
        mkdir("t", str(0o1777)),
        data=string("s", "s") + string("t", "t"),
    )
    on = disk()
    assert said(run(program, disk=on)) == [DEFAULT, 0, 0]
    made = after(on)
    assert (made.stat("s").mode, made.stat("t").mode) == (0o7000, 0o1000)


def test_a_mode_is_checked_only_when_a_name_is_made():
    above, below = L["MODE_MAX"] + 1, -2
    on = disk(x="hi")
    # The precondition: an existing file the junk modes below must not touch.
    assert after(on).stat("x").mode == L["MODE_FILE"]
    program = report(
        open_("n", CREATE, above),
        open_("n", CREATE, below),
        mkdir("m", above),
        mkdir("m", below),
        open_("x", CREATE, below),  # there already: the mode is ignored
        open_("x", "O_RDONLY", below),
        mkdir("x", above),  # E_EXIST comes first
        data=string("n", "n") + string("m", "m") + string("x", "x"),
    )
    bad = L["E_INVAL"]
    assert said(run(program, disk=on)) == [bad, bad, bad, bad, 0, 1, L["E_EXIST"]]
    made = after(on)
    assert made.lookup("n") is None and made.lookup("m") is None
    assert made.stat("x").mode == L["MODE_FILE"]


def test_a_file_made_with_mode_0_is_still_the_makers_to_write():
    program = report(
        open_("z", CREATE, 0),
        write(0, 5),
        data=string("z", "z") + string("text", "hello"),
    )
    on = disk()
    assert said(run(program, disk=on)) == [0, 5]
    assert after(on).stat("z").mode == 0
