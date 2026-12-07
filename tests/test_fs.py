"""The filesystem format (docs/filesystem.md) and tools/fs.py, which builds
and reads its images through tools/rust/tryfs, the host's disk tool, on
crates/tryfs, the code the file server runs. The tool must agree with
the assembler about every number in include/layout.s;
tests/test_files.py has the kernel read the tool's images. The format's
own tests (the tree, transactions, fsck) are the crate's: cargo test
--features std in crates/tryfs."""

import hashlib
import struct
import subprocess

import pytest

from tests.kernel import build
from tools import fs
from tools.fs import HALF, PAGE, Filesystem, FsError

L = fs.L


def test_the_tool_reads_layout_as_the_assembler_does():
    symbols = build("li a1, 0\n        li a0, SYS_EXIT\n        sys").symbols
    shared = {name: value for name, value in fs.L.items() if name in symbols}
    assert {"FS_MAGIC", "SB_ROOT", "K_EXTENT", "IN_MTIME", "NAME_MAX"} <= shared.keys()
    assert shared == {name: symbols[name] for name in shared}


def test_the_numbers_fit_their_blocks():
    # A directory entry's key is its directory, its kind and its name,
    # three code points to a word; the superblock's words follow the boot
    # record, SB_SEQ the first of them; an inode's last word is its parent.
    assert L["KEY_MAX"] == 2 + L["NAME_WORDS"]
    assert 3 * L["NAME_WORDS"] >= L["NAME_MAX"]
    sb = ("SB_SEQ", "SB_NEXT_INO", "SB_INODES", "SB_SUM", "SB_TABLE", "SB_ROOT")
    assert min(L[k] for k in sb) == L["SB_SEQ"]
    assert L["BOOT_ENTRY"] < L["BLOCK_W0"] + 3 * L["SB_SEQ"]
    assert L["SB_SUM"] < L["SB_WORDS"]
    assert L["IN_PARENT"] == L["INODE_WORDS"] - 1
    # An extent of EXT_MAX blocks is the longest value but an inline one,
    # which is what the file server has room for on its stack.
    assert (L["EX_START"], L["EX_LEN"], L["EX_BIRTH"], L["EX_SUMS"]) == (0, 1, 2, 3)
    assert L["EX_SUMS"] + L["EXT_MAX"] == L["INODE_WORDS"]
    # An inline value is a file's trytes three to a word: at INLINE_MAX
    # (3^7) it is 729 words, and its item under an eighth of a leaf's room.
    assert (L["K_INODE"], L["K_DIRENT"], L["K_EXTENT"], L["K_INLINE"]) == (-1, 0, 1, 2)
    assert L["INLINE_MAX"] == 3**7
    room = L["BLOCK_WORDS"] - L["N_ITEMS"]
    assert L["IT_KEY"] + 2 + -(-L["INLINE_MAX"] // 3) <= room // 8


def test_the_superblock_holds_a_root_table():
    assert (L["FS_VERSION"], L["FS_SUPERS"]) == (6, 2)
    assert L["SB_SUM"] < L["SB_TABLE"]
    assert L["SB_ROOT"] == L["SB_TABLE"] + L["RT_ROOT"]  # the live entry is entry 0
    assert L["RT_WORDS"] == L["RT_NAME"] + L["NAME_WORDS"]
    assert L["SB_WORDS"] == L["SB_TABLE"] + L["ROOT_MAX"] * L["RT_WORDS"]
    assert L["SB_WORDS"] <= L["BLOCK_WORDS"]
    assert (L["RT_NONE"], L["RT_LIVE"]) == (0, 1)
    assert (L["CH_BLOCK"], L["CH_SUM"], L["CHILD_WORDS"]) == (0, 1, 2)


@pytest.mark.parametrize("value", [0, 1, -1, 9841, -9842, 3**26, -(3**27 - 1) // 2])
def test_a_word_splits_into_trytes_and_back(value):
    trytes = fs.split_word(value)
    assert all(-fs.HALF <= t <= fs.HALF for t in trytes)
    assert fs.join_word(trytes) == value


def test_a_new_filesystem_is_an_empty_root():
    made = Filesystem.new(3)
    root = made.inode(L["ROOT_INO"])
    assert (root.type, root.links, root.size) == (L["T_DIR"], 2, 2)  # . and ..
    assert (root.mode, root.parent) == (L["MODE_DIR"], L["ROOT_INO"])
    assert made.listdir() == []
    assert made.free_blocks() == []  # two superblocks and the leaf
    info = made.info()
    assert (info["blocks"], info["inodes"], info["boot"]) == (3, 1, None)


def test_a_new_filesystem_has_two_superblocks():
    info = Filesystem.new(3).info()
    assert info["supers"] == [{"state": "good", "seq": 2}, {"state": "good", "seq": 1}]
    assert (info["super"], info["held"], info["free"]) == (0, [], [])


def test_files_and_directories_survive_a_save_and_a_load(tmp_path):
    image = tmp_path / "disk.img"
    long = "ternary " * 3000  # 24,000 trytes: two blocks
    made = Filesystem.new(10)
    made.write("notes", "kept on a ternary disk\n")
    made.mkdir("docs")
    made.write("/docs/long", long)
    made.write("docs/empty", "")
    made.save(image)
    assert image.stat().st_size == 10 * PAGE * 2

    again = Filesystem.load(image)
    # In name order: a directory reads sorted, as its keys are.
    assert [(n, i.size) for n, i in again.listdir()] == [("docs", 4), ("notes", 23)]
    assert [(n, i.size) for n, i in again.listdir("docs")] == [
        ("empty", 0),
        ("long", 24000),
    ]
    assert again.read("notes") == "kept on a ternary disk\n"
    assert again.read("//docs/long") == long
    assert again.read("docs/empty") == ""
    assert again.inode(again.lookup("docs")).links == 2
    assert again.inode(again.lookup("/")).links == 3  # ., .. and docs/..
    assert again.stat("docs/long").blocks == 2
    assert again.stat("docs/empty").blocks == 0


def test_files_carry_their_metadata():
    made = Filesystem.new(6)
    made.write("f", "x")
    node = made.stat("f")
    assert (node.type, node.mode, node.uid, node.gid) == (
        L["T_FILE"],
        L["MODE_FILE"],
        0,
        0,
    )
    assert node.btime == node.mtime == node.ctime
    made.chmod("f", 0o600)
    made.chown("f", 5, 7)
    made.utimes("f", 1000, 2000)
    node = made.stat("f")
    assert (node.mode, node.uid, node.gid) == (0o600, 5, 7)
    assert (node.atime.secs, node.mtime.secs) == (1000, 2000)
    assert node.ctime.secs > 2000  # now: the change itself


def test_a_big_file_is_one_extent():
    made = Filesystem.new(12)
    text = "z" * (5 * PAGE + 7)
    made.write("big", text)
    node = made.stat("big")
    first = node.data[0]
    assert node.data == list(range(first, first + 6))  # side by side
    assert made.read("big") == text
    free = len(made.free_blocks())
    made.remove("big")
    assert len(made.free_blocks()) == free + 6


def test_put_of_a_small_file_makes_it_inline():
    # A file of at most INLINE_MAX trytes is kept in its leaf, with no
    # data block, and reads back whole.
    made = Filesystem.new(7)
    free = len(made.free_blocks())
    trytes = [(i * 37) % 200 - 100 for i in range(100)]
    made.write_trytes("small", trytes)
    node = made.stat("small")
    assert (node.size, node.blocks, node.data) == (100, 0, [])
    assert made.read_trytes("small") == trytes
    # Only the leaf's copy is in use beyond what was free, held until the
    # next commit: no block for the data.
    assert len(made.free_blocks()) == free


def test_replacing_and_removing_give_blocks_back():
    # Seven blocks: two superblocks and the leaf leave four. The first
    # write copies the leaf and takes two; the second needs the leaf's
    # copy and a block while the first's two are in use until its commit.
    made = Filesystem.new(7)
    free = len(made.free_blocks())
    made.write("a", "x" * (2 * PAGE))
    assert len(made.free_blocks()) == free - 2
    made.write("a", "y" * PAGE)
    assert len(made.free_blocks()) == free - 1
    assert made.read("a") == "y" * PAGE
    made.write("a", "short")  # inline: no block at all
    assert len(made.free_blocks()) == free
    assert made.read("a") == "short"
    made.remove("a")
    assert len(made.free_blocks()) == free
    assert made.listdir() == []


def test_a_full_disk_refuses_without_losing_the_old_file():
    made = Filesystem.new(5)
    made.write("a", "first")
    with pytest.raises(FsError, match="no space left"):
        made.write("b", "x" * (4 * PAGE))
    assert made.read("a") == "first"
    assert [n for n, _ in made.listdir()] == ["a"]
    made.check()


def test_the_host_fills_an_image_only_to_its_reserve():
    made = Filesystem.new(243)
    reserve = made.info()["reserve"]
    assert reserve == 243 // fs.L["RESERVE_SHARE"] == 9
    made.write("keep", "kept")
    # Big files first, then one block at a time, to keep the process count low.
    n = 0
    for size in (20 * PAGE, PAGE):
        with pytest.raises(FsError, match="no space left"):
            while True:
                made.write(f"f{n:03}", "x" * size)
                n += 1
    info = made.info()
    free = len(info["free"]) - len(info["held"])
    # A one-block put needs its block and a copy of the one leaf, and
    # commit_both frees the old leaf again: so it stops with the reserve
    # and at most one more block free.
    assert reserve <= free <= reserve + 1
    made.remove("f000")
    made.write("again", "x" * PAGE)
    assert made.read("keep") == "kept"
    made.check()


def test_a_directory_holds_many_entries():
    # Entries are the tree's items, so a directory grows past a block,
    # the tree splitting its leaves.
    made = Filesystem.new(12)
    names = [f"file-{i:03}" for i in range(400)]
    for name in names:
        made.write_trytes(name, [])
    assert [n for n, _ in made.listdir()] == names
    assert made.inode(L["ROOT_INO"]).size == 2 + 400
    made.check()


def test_removing_a_directory_needs_it_empty():
    made = Filesystem.new(6)
    free = len(made.free_blocks())
    made.mkdir("d")
    made.write("d/f", "x")
    with pytest.raises(FsError, match="not empty"):
        made.remove("d")
    made.remove("d/f")
    made.remove("d")
    assert len(made.free_blocks()) == free
    assert made.inode(L["ROOT_INO"]).links == 2


def test_renaming_moves_a_name():
    made = Filesystem.new(6)
    made.mkdir("d")
    made.write("f", "x")
    made.rename("f", "d/g")
    assert made.lookup("f") is None
    assert made.read("d/g") == "x"
    made.rename("d", "e")
    assert made.read("e/g") == "x"
    assert made.stat("e").parent == L["ROOT_INO"]


def test_paths_must_lead_somewhere():
    made = Filesystem.new(6)
    made.write("f", "x")
    with pytest.raises(FsError, match="no such file or directory"):
        made.write("nope/g", "y")
    with pytest.raises(FsError, match="not a directory"):
        made.write("f/g", "y")
    with pytest.raises(FsError, match="exists"):
        made.mkdir("f")
    with pytest.raises(FsError, match="name too long"):
        made.mkdir("/".join(["d" * 17] * 14))  # 251 characters: past PATH_MAX
    assert made.lookup("f/x") is None
    assert made.lookup("/./f") == made.lookup("f")


@pytest.mark.parametrize(
    "name", ["x" * (L["NAME_MAX"] + 1), "two words", "tab\t", ".", ".."]
)
def test_names_are_checked(name):
    made = Filesystem.new(3)
    with pytest.raises(FsError):
        made.write(name, "")


def test_a_name_may_use_all_its_room():
    made = Filesystem.new(5)  # two superblocks, the leaf, its copy and the file's block
    name = "x" * L["NAME_MAX"]
    made.write(name, "full")
    assert made.read(name) == "full"
    assert made.listdir()[0][0] == name


def test_a_blank_disk_is_not_a_filesystem(tmp_path):
    image = tmp_path / "blank.img"
    image.write_bytes(bytes(4 * PAGE * 2))
    with pytest.raises(FsError, match="no filesystem"):
        Filesystem.load(image)


def test_the_tool_refuses_a_file_that_is_not_trytes(tmp_path):
    image = tmp_path / "disk.img"
    Filesystem.new(8).save(image)
    bad = tmp_path / "bad"
    bad.write_bytes(struct.pack("<h", HALF + 1))
    tool = [fs.tryfs_binary(), "put", str(image), "/bad", str(bad)]
    done = subprocess.run(tool, capture_output=True, text=True)
    assert done.returncode == 1
    assert "not a file of trytes" in done.stderr


def test_the_tool_refuses_a_name_past_a_tryte(tmp_path):
    image = tmp_path / "disk.img"
    Filesystem.new(8).save(image)
    tool = [fs.tryfs_binary(), "mkdir", str(image), chr(HALF + 1)]
    done = subprocess.run(tool, capture_output=True, text=True)
    assert done.returncode == 1
    assert "invalid" in done.stderr


def test_damage_is_noticed(tmp_path):
    made = Filesystem.new(6)
    made.write("a", "x" * (2 * PAGE))
    image = tmp_path / "disk.img"
    made.save(image)
    good = made.raw()
    root = made.info()["root"]

    # A node whose sum does not match what it holds.
    blocks = made.raw()
    word = L["BLOCK_W0"] + 3 * (L["N_ITEMS"] + 2)  # the first item's key
    blocks[root].set_word(word, blocks[root].word(word) + 1)
    made.set_raw(blocks)
    made.save(image)
    with pytest.raises(FsError, match="damaged"):
        Filesystem.load(image)

    # A superblock whose sum does not match: block 0 alone mounts from
    # block 1, and the check names it; both, and nothing mounts.
    blocks = [fs.Block(list(b.trytes)) for b in good]
    at = L["BLOCK_W0"] + 3 * L["SB_NEXT_INO"]
    blocks[0].set_word(at, blocks[0].word(at) + 1)
    made.set_raw(blocks)
    made.save(image)
    with pytest.raises(FsError, match="superblock 0: damaged"):
        Filesystem.load(image)
    blocks[1].set_word(at, blocks[1].word(at) + 1)
    made.set_raw(blocks)
    made.save(image)
    with pytest.raises(FsError, match="damaged"):
        Filesystem.load(image)


def test_get_of_a_damaged_data_block_fails():
    made = Filesystem.new(7)
    made.write("a", "x" * (2 * PAGE))
    first, second = made.stat("a").data
    assert made.read("a") == "x" * (2 * PAGE), "precondition: the file reads whole"
    blocks = made.raw()
    blocks[second].set_tryte(0, blocks[second].tryte(0) + 1)  # data, not a node
    made.set_raw(blocks)
    # The mount reads no data: only the read of the block finds it.
    with pytest.raises(FsError, match="damaged"):
        made.read_trytes("a")
    # Damage to the first block is found as well, the second one mended.
    blocks[second].set_tryte(0, blocks[second].tryte(0) - 1)
    blocks[first].set_tryte(0, blocks[first].tryte(0) + 1)
    made.set_raw(blocks)
    with pytest.raises(FsError, match="damaged"):
        made.read_trytes("a")


def test_the_command_line(tmp_path, capsys):
    note = tmp_path / "note"
    note.write_text("hello, disk\n")
    image = tmp_path / "disk.img"
    assert fs.main(["new", str(image), "8", str(note)]) == 0
    assert fs.main(["mkdir", str(image), "docs"]) == 0
    assert fs.main(["put", str(image), str(note), "docs"]) == 0
    assert fs.main(["put", str(image), str(note), "/docs/copy"]) == 0
    assert fs.main(["rm", str(image), "note"]) == 0
    assert fs.main(["check", str(image)]) == 0
    capsys.readouterr()
    assert fs.main(["ls", str(image)]) == 0
    assert capsys.readouterr().out == "         docs/\n"
    assert fs.main(["ls", str(image), "docs"]) == 0
    assert capsys.readouterr().out == "      12 copy\n      12 note\n"
    assert fs.main(["cat", str(image), "docs/copy"]) == 0
    assert capsys.readouterr().out == "hello, disk\n"
    assert fs.main(["cat", str(image), "note"]) == 1
    assert "no such file or directory" in capsys.readouterr().err
    assert fs.main(["rm", str(image), "docs"]) == 1
    assert "not empty" in capsys.readouterr().err


# --- the kernel to boot (block 0's boot record) ------------------------------


def pages(*numbers: int) -> list[fs.Block]:
    """Blocks standing for kernel pages, each filled with its number. The
    tests give them the entry PAGE, page 1's centre, which they load."""
    return [fs.Block([n] * PAGE) for n in numbers]


def test_a_kernel_goes_in_free_blocks_that_the_boot_record_names(tmp_path):
    made = Filesystem.new(12)
    made.write("a", "x")
    made.set_boot(pages(1, 2, 3), PAGE)
    boot = made.boot_blocks()
    assert len(boot) == 3
    head = made.raw()[0]
    assert head.word(L["FS_HEAD_BOOT"]) == L["BOOT_MAGIC"]
    assert [head.word(L[k]) for k in ("BOOT_PAGE", "BOOT_ENTRY")] == [1, PAGE]
    assert [made.raw()[b].trytes[0] for b in boot] == [1, 2, 3]
    made.write("b", "y" * (3 * PAGE))  # files go around it
    assert not set(made.stat("b").data) & set(boot)
    image = tmp_path / "disk.img"
    made.save(image)
    assert Filesystem.load(image).boot_blocks() == boot  # and the check passes


def test_a_kernel_never_goes_in_block_1():
    made = Filesystem.new(12)
    made.set_boot(pages(1), PAGE)
    assert made.boot_blocks() == range(2, 3)
    heads = [made.raw()[b].word(L["FS_HEAD_BOOT"]) for b in (0, 1)]
    assert heads == [L["BOOT_MAGIC"]] * 2


def test_the_record_sits_between_the_header_and_the_superblock():
    words = [L[k] for k in ("FS_HEAD_BOOT", "BOOT_FIRST", "BOOT_COUNT", "BOOT_PAGE")]
    words.append(L["BOOT_ENTRY"])
    # detrytus docs/platform.md, Booting from a disk: words 3 to 7 of block 0
    assert words == [L["BLOCK_W0"] + 3 * w for w in range(3, 8)]
    assert L["FS_HEAD_BLOCKS"] < L["FS_HEAD_BOOT"]


def test_a_new_kernel_replaces_the_old_one():
    made = Filesystem.new(12)
    free = len(made.free_blocks())
    made.set_boot(pages(1, 2), PAGE)
    assert len(made.free_blocks()) == free - 2
    made.set_boot(pages(1, 2, 3, 4), PAGE)
    assert len(made.boot_blocks()) == 4
    assert len(made.free_blocks()) == free - 4  # the old blocks were free again
    made.set_boot(pages(1), PAGE)
    assert len(made.free_blocks()) == free - 1


def test_a_kernel_needs_a_free_run_of_blocks():
    made = Filesystem.new(6)
    made.write("a", "x")
    made.write("b", "x")
    made.remove("a")
    free = made.free_blocks()
    run = max(
        len(range(i, j))
        for i in free
        for j in range(i + 1, 7)
        if all(b in free for b in range(i, j))
    )
    with pytest.raises(FsError, match="no space left"):
        made.set_boot(pages(*range(1, run + 2)), PAGE)
    made.set_boot(pages(*range(1, run + 1)), PAGE)
    assert len(made.boot_blocks()) == run


def test_a_kernel_leaves_the_reserve_and_says_the_disk_is_full():
    made = Filesystem.new(243)
    reserve = 243 // fs.L["RESERVE_SHARE"]
    free = made.free_blocks()
    run = longest = 0
    for i, b in enumerate(free):
        run = run + 1 if i and b == free[i - 1] + 1 else 1
        longest = max(longest, run)
    fits = len(free) - reserve
    assert longest > fits  # a run is there: only the reserve refuses it
    with pytest.raises(FsError, match="no space left"):
        made.set_boot(pages(*range(1, fits + 2)), PAGE)
    made.set_boot(pages(*range(1, fits + 1)), PAGE)
    assert len(made.boot_blocks()) == fits
    made.check()


def test_a_kernel_image_is_its_ram_pages_from_page_1():
    image = build("li a1, 0\n        li a0, SYS_EXIT\n        sys")
    blocks = fs.boot_image(image.path.read_bytes())
    last = max((a + PAGE // 2) // PAGE for a in image.trytes)
    assert len(blocks) == last
    filled = {a for a in image.trytes if a > PAGE // 2}  # the boot page stays out
    in_blocks = {
        p * PAGE + i - PAGE // 2
        for p, block in enumerate(blocks, 1)
        for i, t in enumerate(block.trytes)
        if t
    }
    assert in_blocks <= filled
    # A device page is refused.
    with pytest.raises(FsError, match="device page -1"):
        fs.boot_image(fake_dti(-PAGE, [5]))


def test_a_kernel_boots_at_its_own_entry_not_the_tools(tmp_path, capsys):
    # An image built with another layout (an older NKCODE) has its own
    # FW_BOOT: the boot record takes that, and an image that names none
    # is refused rather than given the tools' FW_BOOT, where it would trap.
    disk = tmp_path / "disk.img"
    Filesystem.new(12).save(disk)
    entry = L["FW_BOOT"] - 3 * PAGE
    old = tmp_path / "old.dti"
    old.write_bytes(fake_dti(entry, [7], {"FW_BOOT": entry}))
    assert fs.main(["boot", str(disk), str(old)]) == 0
    head = Filesystem.load(disk).raw()[0]
    assert head.word(L["BOOT_ENTRY"]) == entry
    bare = tmp_path / "bare.dti"
    bare.write_bytes(fake_dti(PAGE, [7]))
    assert fs.main(["boot", str(disk), str(bare)]) == 1
    assert "names no FW_BOOT" in capsys.readouterr().err
    assert Filesystem.load(disk).raw()[0].word(L["BOOT_ENTRY"]) == entry  # kept


def test_an_entry_outside_the_kernels_own_pages_is_refused_and_the_disk_kept(tmp_path):
    # One page is loaded (page 1); FW_BOOT names page 7, which the boot ROM
    # never loads, so the disk would trap on its first instruction.
    disk = tmp_path / "disk.img"
    Filesystem.new(12).save(disk)
    before = hashlib.sha256(disk.read_bytes()).hexdigest()
    image = tmp_path / "elsewhere.dti"
    image.write_bytes(fake_dti(PAGE, [7], {"FW_BOOT": L["FW_BOOT"]}))
    assert fs.main(["boot", str(disk), str(image)]) == 1
    assert hashlib.sha256(disk.read_bytes()).hexdigest() == before


def test_an_entry_beyond_a_word_does_not_damage_the_disk(tmp_path):
    disk = tmp_path / "disk.img"
    Filesystem.new(12).save(disk)
    image = tmp_path / "huge.dti"
    image.write_bytes(fake_dti(PAGE, [7], {"FW_BOOT": 10**15}))
    fs.main(["boot", str(disk), str(image)])  # refused or not,
    Filesystem.load(disk)  # the disk still mounts


def test_new_boot_takes_the_images_own_entry_and_refuses_one_without(tmp_path):
    entry = L["FW_BOOT"] - 3 * PAGE
    old = tmp_path / "old.dti"
    old.write_bytes(fake_dti(entry, [7], {"FW_BOOT": entry}))
    disk = tmp_path / "disk.img"
    assert fs.main(["new", str(disk), "12", "--boot", str(old)]) == 0
    assert Filesystem.load(disk).raw()[0].word(L["BOOT_ENTRY"]) == entry
    bare = tmp_path / "bare.dti"
    bare.write_bytes(fake_dti(PAGE, [7]))
    other = tmp_path / "other.img"
    assert fs.main(["new", str(other), "12", "--boot", str(bare)]) == 1
    assert not other.exists()


def test_an_entry_at_the_edges_of_the_loaded_pages_is_taken(tmp_path):
    # The boot ROM loads one page here, page 1: PAGE - HALF to PAGE + HALF.
    disk = tmp_path / "disk.img"
    Filesystem.new(12).save(disk)
    image = tmp_path / "edge.dti"
    for entry, ok in ((PAGE - HALF, 0), (PAGE + HALF, 0), (PAGE - HALF - 1, 1)):
        image.write_bytes(fake_dti(PAGE, [7], {"FW_BOOT": entry}))
        assert fs.main(["boot", str(disk), str(image)]) == ok, entry
    image.write_bytes(fake_dti(PAGE, [7], {"FW_BOOT": PAGE + HALF + 1}))
    assert fs.main(["boot", str(disk), str(image)]) == 1
    image.write_bytes(fake_dti(PAGE, [7], {"FW_BOOT": "9842"}))
    assert fs.main(["boot", str(disk), str(image)]) == 1


def test_a_damaged_image_is_not_a_detrytus_image(tmp_path, capsys):
    disk = tmp_path / "disk.img"
    Filesystem.new(12).save(disk)
    good = fake_dti(PAGE, [7], {"FW_BOOT": PAGE})
    (meta_len,) = struct.unpack_from("<I", good, 4)
    image = tmp_path / "bad.dti"
    corrupt = good[:8] + b"{" * meta_len + good[8 + meta_len :]
    truncated = good[: 8 + meta_len + 2]
    for data in (corrupt, truncated):
        image.write_bytes(data)
        assert fs.main(["boot", str(disk), str(image)]) == 1
        assert capsys.readouterr().err.startswith("fs: not a detrytus image: ")


def fake_dti(start: int, trytes: list[int], symbols: dict | None = None) -> bytes:
    """A .dti image of one segment, its metadata empty or naming symbols."""
    import json
    import struct

    trits = []
    for t in trytes:
        for _ in range(9):
            r = (t + 1) % 3 - 1
            trits.append(r)
            t = (t - r) // 3
    trits += [0] * (-len(trits) % 5)
    data = bytes(
        sum((trits[i + k] + 1) * 3**k for k in range(5))
        for i in range(0, len(trits), 5)
    )
    meta = json.dumps({"symbols": symbols} if symbols else {}).encode()
    return (
        fs.DTI_MAGIC
        + struct.pack("<I", len(meta))
        + meta
        + struct.pack("<I", 1)
        + struct.pack("<qI", start, len(trytes))
        + data
    )
