"""Each process's umask in the file server (user/fsd.s): FS_UMASK reads
and sets it, a program started by spawnf inherits it, and a process
started any other way, or in a slot a process left, has the default."""

from tests.kernel import wait_for
from tests.test_files import disk, disk_program, report, run, said, string
from tools import fs

L = fs.L


def umask_call(mask: int | str) -> str:
    return f"""
        CALL_FS
        li    a2, FS_UMASK
        li    a3, {mask}
        sys"""


def test_set_gives_the_old_mask_and_keep_id_reads():
    program = report(
        umask_call("KEEP_ID"),
        umask_call(63),
        umask_call("KEEP_ID"),
        umask_call(23),
        umask_call("KEEP_ID"),
    )
    assert said(run(program, disk=disk())) == [18, 18, 63, 63, 23]


def test_a_mask_outside_the_permission_bits_is_refused():
    program = report(umask_call(512), umask_call(-2), umask_call("KEEP_ID"))
    assert said(run(program, disk=disk())) == [L["E_INVAL"], L["E_INVAL"], 18]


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
        umask_call(63),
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
    assert said(run(program, disk=on)) == [18, 3, 63, 63]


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
    program = report(
        umask_call(63),
        spawn_image(1),
        wait_for("s1") + "\n        mv    a0, a1",
    )
    result = run(program, umask_child(), disk=disk())
    assert said(result) == [18, 3, 18]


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
    assert said_ == [3, 18, 3, 18]
