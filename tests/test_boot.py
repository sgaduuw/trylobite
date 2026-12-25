"""The boot report (tryst/kernel/boot.tst): what the kernel says
it found before it starts init, and init's lines in shell.s as it starts
each server."""

import os
import shutil
import subprocess
import threading
import tomllib

import pytest

from tests.kernel import (
    DONE,
    EXIT,
    ROOT,
    TABLE_PAGES,
    _assemble,
    assemble_file,
    bin_disk,
    build,
    kernel_with,
    new_disk,
    run,
    run_image,
)


def report(console: str) -> list[str]:
    """The kernel's boot report, up to and with "starting init"."""
    head, found, _ = console.partition("trylobite: starting init\n")
    assert found, console
    return (head + found).splitlines()


def test_the_kernel_says_what_it_found_before_it_starts_init(harts):
    ram = 40 + TABLE_PAGES
    result = run(DONE, ram_pages=ram, disk=(new_disk(), 5))
    assert result.exit_code == 0, result.console
    symbols = result.image.symbols
    # a page each, no fs here, then the process table's pages
    first_free = symbols["P_PROG0"] + symbols["NPROG"] + TABLE_PAGES
    free = ram - first_free  # + 1, less the log's page
    assert report(result.console) == [
        "trylobite: version 0.1.0, a microkernel for detrytus, the "
        "balanced-ternary machine",
        f"trylobite: memory: {ram} pages ({ram * 19683} trytes), {free} free",
        f"trylobite: harts: {harts}",
        "trylobite: irq0: interrupt controller, 3 sources, at page -13",
        "trylobite: cons0: console, at page -1",
        "trylobite: disk0: block device, 5 blocks, at page -14",
        "trylobite: net0: network device, no link, at page -16",
        "trylobite: process table: 243 slots, 3 programs in the image",
        "trylobite: starting init",
    ]


def test_the_kernels_tables_do_not_overlap():
    # The process table and what goes with it, each on its own trytes, in
    # the pages after the images. The addresses are of words' centres.
    result = run(DONE)
    k = result.image.symbols
    names = ["procs_at", "epochs_at", "seen_at", "sleep_at", "run_at"]
    slots, harts = k["NPROC"], k["NHART"]
    sizes = [slots * k["PCB_SIZE"], 3 * slots, 3 * harts * slots, 3 * slots, 3 * slots]
    at = result.words([result.image.labels[n] + k["KOFF"] for n in names])
    first = (k["P_PROG0"] + k["NPROG"]) * k["PAGE"] - k["PAGE"] // 2 + k["DMAP"]
    assert at[0] - 1 == first
    for here, size, after in zip(at, sizes, at[1:], strict=False):
        assert here + size == after
    assert at[-1] - 1 + sizes[-1] <= first + TABLE_PAGES * k["PAGE"]


@pytest.mark.parametrize("more", [0, 2])
def test_the_memory_the_kernel_asks_for_is_enough_and_a_page_less_is_not(more):
    # After the images come the process table and its company, the log's page
    # and what init takes, with a page for each of its image's above the first
    # (`more`), not of program 1's four. A machine without room for them stops
    # at once, saying how many it needs; with exactly that many, init runs.
    image = _assemble(
        ["-"],
        stdin=f"""
        .equ  NPROG, 2
        .include "include/kernel.s"
        .section prog0, P_PROG0 * PAGE, V_USER
        .org  V_USER + IMAGE_PAGES
        .word {1 + more}
        .org  V_USER
        li    a1, 7
        {EXIT}
        .section prog1, (P_PROG0 + 1 + {more}) * PAGE, V_USER
        .org  V_USER + IMAGE_PAGES
        .word 4
""",
    )
    k = image.symbols
    images = k["P_PROG0"] + 1 + more + 4  # and the pages before them
    need = images - 1 + TABLE_PAGES + 1 + k["PAGES_PER_PROCESS"] + more
    short = run_image(image, ram_pages=need - 1)
    assert short.exit_code == k["HALT_NOINIT"], short.console
    assert short.console == (
        f"trylobite: too little memory: {need - 1} pages of RAM, "
        f"the kernel needs {need}\n"
    )
    assert run_image(image, ram_pages=need).code_of(0) == 7


def test_an_init_that_cannot_start_is_said_and_powers_off():
    # On a kernel that is shutting down from the start, where spawn refuses.
    kernel = kernel_with("data.s", "\ndown:       .word 0", "\ndown:       .word 1")
    image = build(DONE, kernel=str(kernel))
    result = run_image(image)
    assert result.exit_code == image.symbols["HALT_NOINIT"], result.console
    assert result.console.endswith(
        "trylobite: starting init\ntrylobite: cannot start init\n"
    )


def test_an_image_that_says_it_takes_too_many_pages_is_said_and_powers_off():
    # An image's first word is its size in pages. A garbled one would send
    # the boot walk off through RAM; the kernel stops and says which image
    # (program 1 here, which claims more pages than an address space holds).
    symbols = run(DONE).image.symbols
    pages = symbols["LEAF_HALF"] + 2
    image = f"""
        .org  V_USER + IMAGE_PAGES
        .word {pages}
        .org  V_USER
        li    a1, 0
        {EXIT}
"""
    result = run(DONE, image)
    assert result.exit_code == symbols["HALT_NOINIT"], result.console
    assert result.console == (
        f"trylobite: program image 1 has a bad size word: {pages}\n"
    )


def _bad_size(word: int):
    """A run whose program 1 has `word` as its image's size word."""
    image = f"""
        .org  V_USER + IMAGE_PAGES
        .word {word}
        .org  V_USER
        li    a1, 0
        {EXIT}
"""
    return run(DONE, image)


def test_a_bad_size_word_is_said_whole_even_past_32_bits():
    pages = 3**20  # 3,486,784,401: past i32::MAX (2,147,483,647)
    result = _bad_size(pages)
    assert result.exit_code == run(DONE).image.symbols["HALT_NOINIT"], result.console
    assert result.console == (
        f"trylobite: program image 1 has a bad size word: {pages}\n"
    )


def test_a_negative_size_word_is_refused_and_said_whole():
    # Not taken for one page, as a word of 0 or 1 is.
    result = _bad_size(-5)
    assert result.exit_code == run(DONE).image.symbols["HALT_NOINIT"], result.console
    assert result.console == "trylobite: program image 1 has a bad size word: -5\n"


def test_no_disk_is_said():
    lines = report(run(DONE).console)
    assert "trylobite: disk0: block device, no disk, at page -14" in lines


def test_the_network_device_says_its_address_with_a_link():
    lines = report(run(DONE, link="loop").console)
    line = "trylobite: net0: network device, 02:00:00:00:00:01, at page -16"
    assert line in lines


def test_the_network_devices_address_is_in_hexadecimal():
    # Every octet its own, with a digit's and a letter's first and last.
    mac = "9a:af:f9:01:e0:bd"
    result = run_image(build(DONE), options=("--net", "loop", "--mac", mac))
    line = f"trylobite: net0: network device, {mac}, at page -16"
    assert line in report(result.console)


def test_the_version_is_the_package_version():
    project = tomllib.loads((ROOT / "pyproject.toml").read_text())["project"]
    line = report(run(DONE).console)[0]
    assert line.startswith(f"trylobite: version {project['version']}, ")


def test_init_says_each_server_it_starts_and_then_the_shell():
    result = run_image(assemble_file(ROOT / "shell.s"), input="", disk=bin_disk())
    assert result.exit_code == 0, result.console
    after = result.console.partition("trylobite: starting init\n")[2]
    assert after.startswith(
        "init: started console, process 1\n"
        "init: started disk, process 2\n"
        "init: started fs, process 3\n"
        "init: started pipe, process 4\n"
        "init: started net, process 5\n"
        "init: started ip, process 6\n"
        "init: starting sh\n"
        "$ "
    ), after


def boot_from(disk: tuple, session: str, harts: int) -> tuple[int, str]:
    """`detrytus run --disk` with no program: detrytus' boot ROM loads the
    kernel from the disk's boot blocks. The exit status and the console."""
    from tests.kernel import detrytus, disk_options, input_options

    done = detrytus(
        "run",
        "--ram-pages",
        "243",
        "--harts",
        str(harts),
        *input_options(session),
        *disk_options(disk),
    )
    return done.returncode, done.stdout


# Free blocks a bootable disk keeps once the kernel is in. Reading or
# starting a file updates its access time by a copy-on-write commit, which
# needs a free block, so a full disk fails every spawn as "cannot start".
# Four: two so that a commit can follow another while the blocks the first
# freed are held for one more commit, and two of slack, which nothing
# measures. info()["free"] already leaves out both superblocks.
HEADROOM = 4


def bootable_disk(**texts: str) -> tuple:
    """bin_disk with shell.s, the kernel, in its boot blocks (tools/fs.py
    new --boot, as make builds disk.img). It has bin_disk's default size,
    not a hand-picked one: a size picked to fit left no room once /sbin/fsck
    grew a block, and that size's system image is already built for every
    other test. HEADROOM free blocks are asserted, so growth fails here
    saying how many are left."""
    from tools.fs import Filesystem, boot_entry, boot_image

    path, blocks = bin_disk(**texts)
    made = Filesystem.load(path)
    image = assemble_file(ROOT / "shell.s").path.read_bytes()
    made.set_boot(boot_image(image), boot_entry(image))
    made.save(path)
    info = made.info()
    assert len(info["free"]) >= HEADROOM, (
        f"the {blocks}-block disk has {len(info['free'])} free blocks after "
        f"the kernel, needs {HEADROOM}: pass blocks= here, or raise bin_disk's "
        f"default and update test_fsck_finds_a_sound_disk_sound; {info}"
    )
    return path, blocks


def test_the_kernel_boots_from_the_disk(harts):
    disk = bootable_disk(notes="kept on the disk\n")
    status, console = boot_from(disk, "hello\ncat notes\nexit\n", harts)
    assert status == 0, console
    assert report(console)[0].startswith("trylobite: version")
    assert f"trylobite: harts: {harts}" in console
    shell = console.partition("init: starting sh\n")[2]
    assert "hello from a balanced-ternary machine\n" in shell
    assert "kept on the disk\n" in shell
    assert "trylobite: all processes exited" in shell


def test_the_same_disk_runs_with_the_kernel_loaded_as_a_file():
    disk = bootable_disk()
    result = run_image(
        assemble_file(ROOT / "shell.s"), input="hello\nexit\n", disk=disk
    )
    assert result.exit_code == 0, result.console
    assert "hello from a balanced-ternary machine\n" in result.after_boot


def test_a_disk_without_a_kernel_does_not_boot():
    status, console = boot_from(bin_disk(), "", 1)
    assert (status, console) == (1, "boot: no boot record in block 0\n")


def boot_typing(disk: tuple, typed: str, harts: int) -> tuple[int, str]:
    """`detrytus run --live --disk` with someone at the console: `typed`
    goes in once the boot ROM has shown its prompt, so its first line is
    the ROM's, and then the console closes."""
    from tests.kernel import disk_options

    binary = os.environ.get("DETRYTUS") or shutil.which("detrytus")
    command = [binary, "run", "--live", "--console-size", "24x80"]
    with subprocess.Popen(
        [*command, "--ram-pages", "729", "--harts", str(harts), *disk_options(disk)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        text=True,
    ) as machine:
        # Killed after a minute, so that a machine that waits for good (a
        # boot ROM without a prompt, say) fails the test.
        deadline = threading.Timer(60, machine.kill)
        deadline.start()
        try:
            out = ""
            while not out.endswith("boot> "):
                c = machine.stdout.read(1)
                assert c, f"no prompt: {out}"
                out += c
            out += machine.communicate(typed)[0]
        finally:
            deadline.cancel()
            machine.kill()  # if it has not ended
    return machine.returncode, out


# What a disk that asks who you are starts, each line of it something
# single-user leaves out.
LOGIN_INIT = "login\npipe\ndevice null /sbin/nulld\n/bin/hello\n"


def test_boot_s_is_a_root_shell_before_etc_init_and_exit_goes_on(harts):
    disk = bootable_disk(etc_init=LOGIN_INIT, users=True)
    status, console = boot_typing(
        disk, "boot -s\nid | upper\nexit\nroot\nid\nexit\n", harts
    )
    assert status == 0, console
    single, found, multi = console.partition("init: starting login\n")
    assert found, console
    # Only what the shell needs, and pipes: nothing /etc/init says.
    lines = [x for x in single.splitlines() if x.startswith("init:")]
    assert lines == [
        "init: started console, process 1",
        "init: started disk, process 2",
        "init: started fs, process 3",
        "init: started pipe, process 4",
        "init: single-user: exit the shell to go on with the boot",
        "init: starting sh",
        # The shell's exit: the rest of /etc/init, but for the pipe server,
        # which is up.
        "init: started /sbin/nulld, process 8",
        "init: started /bin/hello, process 9",
    ], console
    assert "UID=0(ROOT)" in single
    assert "login: " not in single
    assert (
        "hello from a balanced-ternary machine"
        not in single.partition("init: started /sbin/nulld")[0]
    )
    # Then login asks, as it would have.
    assert "login: root\n" in multi
    assert "uid=0(root)" in multi


def test_a_plain_boot_at_the_prompt_is_not_single_user(harts):
    disk = bootable_disk(etc_init=LOGIN_INIT, users=True)
    status, console = boot_typing(disk, "boot\nroot\nexit\n", harts)
    assert status == 0, console
    assert "init: starting login\n" in console
    assert "init: starting sh\n" not in console
    assert "single-user" not in console


def test_boot_s_does_not_need_etc_init(harts):
    # Without /etc/init every server starts, once the single-user shell ends.
    status, console = boot_typing(
        bootable_disk(), "boot -s\nexit\nhello\nexit\n", harts
    )
    assert status == 0, console
    single, _, multi = console.partition("init: started net, process ")
    assert single.count("init: starting sh\n") == 1, console
    assert multi.count("init: starting sh\n") == 1, console
    assert "hello from a balanced-ternary machine\n" in multi


def test_a_killed_single_user_shell_starts_again_still_single_user(harts):
    # Three times, all init allows it, and the next shell has its own three.
    disk = bootable_disk(etc_init="pipe\n")
    typed = "boot -s\n" + "kill -9 $$\n" * 3 + "exit\n" + "kill -9 $$\nid\nexit\n"
    status, console = boot_typing(disk, typed, harts)
    assert status == 0, console
    assert console.count("init: starting sh\n") == 6, console
    assert console.count("init: sh ended, starting it again\n") == 4, console
    assert "\nuid=0 " in console  # no /etc/passwd here to name it
