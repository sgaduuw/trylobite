"""The file server in Tryst, as a build (tools/server.py --tryst, the
Makefile's FSD_IMPL): the Tryst translation gets the stack check the Rust
one has, and FSD_IMPL says which of the two servers/fsd/fsd.s includes."""

import os
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

from tools import fs, server
from tools.kernel import BuildError

ROOT = server.ROOT
FSD = server.SERVERS["fsd"]
SERVER_PY = ROOT / "tools" / "server.py"


@pytest.fixture
def harts() -> int:
    """Overrides tests/conftest.py's: a build has nothing to do with the
    machine's harts, so a second run would only repeat the first."""
    return 1


def run_tool(*args: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        [sys.executable, str(SERVER_PY), *args],
        capture_output=True,
        text=True,
        timeout=300,
    )


def scratch(tmp_path: Path, source: str) -> Path:
    """A source root with tryst/fsd/lib.tst the given source, for the tool's
    --tryst-root: a fsd that is not the repository's."""
    root = tmp_path / "root"
    (root / "tryst" / "fsd").mkdir(parents=True)
    (root / "tryst" / "fsd" / "lib.tst").write_text(source)
    return root


def test_the_tryst_fsd_builds_with_its_stack_checked(tmp_path):
    out = tmp_path / "fsd-tryst.s"
    done = run_tool("--tryst", "-o", str(out))
    assert done.returncode == 0, done.stderr
    text = out.read_text()
    # A section (no start code), its entry under the server's prefix.
    assert "\nfs$fsd_main:\n" in text
    assert "\n_start:" not in text
    # The tool's default is the file servers/fsd/fsd.s includes.
    assert FSD.tryst.out == ROOT / "servers" / "fsd" / "fsd-tryst.s"


def test_the_stack_check_fails_a_deep_tryst_fsd(tmp_path):
    # One local of more than the stack mapped at boot, under fsd_main.
    over = server.stack_budget(FSD) // 3 + 1
    root = scratch(
        tmp_path,
        f"""
fn deep(n: Word) -> Word {{
    let buf: [Word; {over}] = [n; {over}];
    buf[n]
}}

pub fn fsd_main() -> Word {{
    deep(3)
}}
""",
    )
    done = run_tool("--tryst", "--tryst-root", str(root), "-o", str(tmp_path / "x.s"))
    assert done.returncode == 1
    assert "may take" in done.stderr
    assert "fs$fsd_main -> fs$deep" in done.stderr
    assert not (tmp_path / "x.s").exists()


def test_a_tryst_fsd_that_recurses_without_a_bound_fails_the_build(tmp_path):
    root = scratch(
        tmp_path,
        """
fn down(n: Word) -> Word {
    if n < 1 { return 0; }
    down(n - 1) + 1
}

pub fn fsd_main() -> Word {
    down(3)
}
""",
    )
    done = run_tool("--tryst", "--tryst-root", str(root), "-o", str(tmp_path / "x.s"))
    assert done.returncode == 1
    assert "recurses without a bound: fs$down" in done.stderr


def test_the_stack_walk_reads_what_tryst_writes(tmp_path):
    # A function's own labels (loops, branches, its return) are not
    # functions: a call after one is still the function's, and a jump to
    # one is no call. The chain runs through f, past its loop, to g.
    root = scratch(
        tmp_path,
        """
fn g(n: Word) -> Word {
    let buf: [Word; 100] = [n; 100];
    buf[n]
}

fn f(n: Word) -> Word {
    let mut s = 0;
    for i in 0..n {
        if i > 3 { s = s + i; } else { s = s - 1; }
    }
    s + g(n)
}

pub fn fsd_main() -> Word {
    f(3)
}
""",
    )
    out = tmp_path / "x.s"
    server.build_tryst("fsd", out, root=root)
    depth, chain = server.stack_depth(out.read_text(), server.tryst_checked(FSD))
    assert chain == ["fs$fsd_main", "fs$f", "fs$g"]
    assert depth > 300  # g's hundred words alone


def test_a_tryst_label_is_a_function_only_after_its_header():
    # Tryst's own labels are the function's name and $1, $oob, $ret: the
    # same shape as an instance's mangled name, so the header, not the
    # label, says where a function begins.
    text = """# Compiled by detrytus tryst from x.tst: docs/tryst.md, docs/abi.md.

# fn a, x.tst:1
fs$a:
        addi  sp, sp, -9
fs$a$1:
        call  fs$b
        j     fs$a$1
fs$a$ret:
        ret

# fn b, x.tst:2
fs$b:
        addi  sp, sp, -6
        ret

.fs$tryst$str$1:.tryte 1, 2
        .nocompress
"""
    frames, calls = server.functions(text, by_header=True)
    assert frames == {"fs$a": 9, "fs$b": 6}
    assert calls["fs$a"] == {"fs$b"}
    # The Rust translation has no such headers: every label but its local
    # ones is a function, as before.
    frames, _ = server.functions("a:\n        addi  sp, sp, -9\nb:\n        ret\n")
    assert frames == {"a": 9, "b": 0}


def unheaded(header_of_b: str) -> str:
    """fsd_main calls b, whose frame alone is past the budget; c, which
    nobody calls, sits above b in the text."""
    over = server.stack_budget(server.tryst_checked(FSD)) + 3
    return f"""# fn fsd_main, x.tst:1
fs$fsd_main:
        addi  sp, sp, -6
        call  fs$b
        ret

# fn c, x.tst:3
fs$c:
        addi  sp, sp, -6
        ret

{header_of_b}
fs$b:
        addi  sp, sp, -{over}
        ret
"""


def test_a_callee_under_a_known_header_is_counted():
    with pytest.raises(BuildError, match="may take"):
        server.check_stack(unheaded("# fn b, x.tst:2"), server.tryst_checked(FSD))


def test_a_callee_under_a_header_the_walk_does_not_know_fails_the_build():
    # A kind of function a later compiler might head differently: its frame
    # must not be folded into the function above it, and its call dropped.
    with pytest.raises(BuildError, match="fs\\$b"):
        server.check_stack(unheaded("# method b, x.tst:2"), server.tryst_checked(FSD))


def test_a_call_to_the_hosts_assembly_is_no_unknown_callee():
    host = server.tryst_checked(FSD)
    text = unheaded("# fn b, x.tst:2").replace("call  fs$b", "call  fs_syscall")
    server.check_stack(text, host)  # fs_syscall is fs_tryst.s's: no error


HOST = server.tryst_checked(FSD)
OVER = server.stack_budget(HOST) + 3
BIG = f"""
# fn big, x.tst:9
fs$big:
        addi  sp, sp, -{OVER}
        ret
"""


def test_an_entry_under_no_known_header_fails_the_build():
    text = f"""# entry fsd_main, x.tst:1
fs$fsd_main:
        addi  sp, sp, -6
        call  fs$big
        ret
{BIG}"""
    with pytest.raises(BuildError):
        server.check_stack(text, HOST)


def test_a_call_through_a_register_with_no_table_fails_the_build():
    text = f"""# fn fsd_main, x.tst:1
fs$fsd_main:
        addi  sp, sp, -6
        la    t0, fs$big
        jalr  ra, 0(t0)
        ret
{BIG}"""
    with pytest.raises(BuildError):
        server.check_stack(text, HOST)


def test_a_branch_to_another_function_fails_the_build():
    text = f"""# fn fsd_main, x.tst:1
fs$fsd_main:
        addi  sp, sp, -6
        beqz  a0, fs$big
        ret
{BIG}"""
    with pytest.raises(BuildError):
        server.check_stack(text, HOST)


def callers_of(text: str, callee: str) -> set[str]:
    external = frozenset(n for p in HOST.asm for n in server.assembly_labels(p))
    _, calls = server.functions(text, True, external)
    return {f for f, called in calls.items() if any(callee in c for c in called)}


def test_the_server_does_not_count_the_block_sets(tmp_path):
    # The Rust checks Fs::settle's counts in debug builds only: the server
    # must not pay for the walk on every changing call.
    out = tmp_path / "fsd-tryst.s"
    server.build_tryst("fsd", out)
    text = out.read_text()
    assert "fs$tryfs$fs.Fs.settle" in text
    assert callers_of(text, "bits.Bits.count") == set()


def test_the_tryst_server_is_checked_by_its_own_symbols():
    t = server.tryst_checked(FSD)
    assert t.entry == "fs$fsd_main"
    assert t.by_header
    assert FSD.by_header is False  # the Rust translation's checks are as they were
    # The panic hook the section calls is assembly the stack leaves room for.
    assert set(FSD.tryst.asm) <= set(t.asm)
    assert server.stack_budget(t) <= server.stack_budget(FSD)


def test_the_ip_server_has_no_tryst_build():
    assert server.SERVERS["ipd"].tryst is None
    done = run_tool("--server", "ipd", "--tryst")
    assert done.returncode != 0
    assert "ipd" in done.stderr


def test_a_crate_is_named_to_the_compiler_when_the_source_names_it(tmp_path):
    root = scratch(tmp_path, "pub fn fsd_main() {}\n")
    assert server.named_crates(FSD.tryst, root) == {}
    (root / "tryst" / "fsd" / "more.tst").write_text("use tryfs::fs::Fs;\n")
    assert server.named_crates(FSD.tryst, root) == {
        "tryfs": Path("tryst/tryfs/lib.tst")
    }


# tryst/tryfs/layout.tst is generated (tools/layout-tst) and git ignores it,
# so a build that starts from a clean tree has to write it.


def layout_scratch(tmp_path: Path) -> Path:
    """A source root whose fsd names a tryfs crate that has the generated
    layout module and nothing else, so that only the build's writing of
    layout.tst is under test."""
    root = scratch(tmp_path, "pub fn fsd_main() -> Word { tryfs::layout::PAGE }\n")
    (root / "tryst" / "tryfs").mkdir()
    (root / "tryst" / "tryfs" / "lib.tst").write_text("pub mod layout;\n")
    return root


def test_a_tryst_fsd_build_writes_the_layout_it_needs(tmp_path):
    root = layout_scratch(tmp_path)
    layout = root / "tryst" / "tryfs" / "layout.tst"
    assert not layout.exists()
    server.build_tryst("fsd", tmp_path / "x.s", root=root)
    assert "pub const PAGE: Word = " in layout.read_text()


def test_a_layout_older_than_what_it_is_written_from_is_written_again(tmp_path):
    root = layout_scratch(tmp_path)
    layout = root / "tryst" / "tryfs" / "layout.tst"
    layout.write_text("pub const PAGE: Word = 1;\n")
    os.utime(layout, (1, 1))
    server.build_tryst("fsd", tmp_path / "x.s", root=root)
    assert "pub const PAGE: Word = 1;\n" not in layout.read_text()
    # A layout that is current is left as it is: make's rule is the same.
    layout.write_text("pub const PAGE: Word = 1;\n")
    server.build_tryst("fsd", tmp_path / "x.s", root=root)
    assert layout.read_text() == "pub const PAGE: Word = 1;\n"


# What servers/fsd/fsd.s includes: the generated servers/fsd/fsd-impl.s.


def test_fsd_impl_selects_the_include(tmp_path):
    rust = tmp_path / "rust.s"
    tryst = tmp_path / "tryst.s"
    server.write_impl("fsd", "rust", rust)
    server.write_impl("fsd", "tryst", tryst)
    assert rust.read_text() == '        .include "fsd-rust.s"\n'
    # The Tryst server's host assembly goes with it, and only with it.
    assert tryst.read_text() == (
        '        .include "fs_tryst.s"\n'
        '        .include "fs_tcopy.s"\n'
        '        .include "fsd-tryst.s"\n'
    )


def test_fsd_impl_is_tryst_unless_the_environment_says_rust():
    assert server.impl_of({}) == "tryst"
    assert server.impl_of({"FSD_IMPL": ""}) == "tryst"
    assert server.impl_of({"FSD_IMPL": "rust"}) == "rust"
    with pytest.raises(BuildError, match=r"FSD_IMPL.*nope"):
        server.impl_of({"FSD_IMPL": "nope"})


def test_the_include_is_written_only_when_it_changes(tmp_path):
    # The disk depends on it: rewriting it would rebuild the disk.
    path = tmp_path / "fsd-impl.s"
    server.write_impl("fsd", "rust", path)
    os.utime(path, (1, 1))
    server.write_impl("fsd", "rust", path)
    assert path.stat().st_mtime == 1
    server.write_impl("fsd", "tryst", path)
    assert path.stat().st_mtime > 1


def test_the_tool_writes_the_include(tmp_path):
    path = tmp_path / "fsd-impl.s"
    done = run_tool("--include", "tryst", "-o", str(path))
    assert done.returncode == 0, done.stderr
    assert "fsd-tryst.s" in path.read_text()
    assert run_tool("--include", "nope").returncode != 0


def make(*args: str) -> str:
    """What make would run, with FSD_IMPL only as args say: the suite may
    itself run with FSD_IMPL=rust, and these check the Makefile's default."""
    env = {k: v for k, v in os.environ.items() if k != "FSD_IMPL"}
    done = subprocess.run(
        ["make", "-n", *args],
        cwd=ROOT,
        capture_output=True,
        text=True,
        timeout=120,
        env=env,
    )
    assert done.returncode == 0, done.stderr
    return done.stdout


def test_make_builds_both_servers_and_names_the_chosen_one():
    # -n -B: what a build would run, the files out of date or not.
    everything = make("-B", "kernel")
    assert "tools/server.py --server fsd -o servers/fsd/fsd-rust.s" in everything
    assert (
        "tools/server.py --server fsd --tryst -o servers/fsd/fsd-tryst.s" in everything
    )
    # FSD_IMPL's default, which is also where pytest's own build starts
    # (tests/conftest.py), so the two are one.
    chosen = server.impl_of({})
    assert f"--include {chosen}" in everything
    other = "rust" if chosen == "tryst" else "tryst"
    assert f"--include {other}" in make("-B", "kernel", f"FSD_IMPL={other}")
    assert f"--include {chosen}" not in make("-B", "kernel", f"FSD_IMPL={other}")


def test_the_disk_is_rebuilt_when_the_include_changes():
    # A prerequisite of the disk, as the servers' Rust is: building it
    # first is part of building the disk.
    include = f"tools/server.py --server fsd --include {server.impl_of({})}"
    assert include in make("-B", "disk.img")


# What the include does to the image: an image of the kernel (shell.s) with
# each include, assembled in a copy of what shell.s reads.

SHELL_NEEDS = ("firmware", "include", "kernel", "servers", "lib", "examples")


@pytest.fixture(scope="module")
def tree(tmp_path_factory):
    where = tmp_path_factory.mktemp("image")
    for name in SHELL_NEEDS:
        shutil.copytree(
            ROOT / name, where / name, ignore=shutil.ignore_patterns("target")
        )
    shutil.copy(ROOT / "shell.s", where / "shell.s")
    return where


def assemble(tree: Path, impl: str | None = None) -> subprocess.CompletedProcess:
    """shell.s as an image; impl names which include servers/fsd/fsd.s has
    (None: fsd.s with the Rust translation named directly, as it was)."""
    fsd = tree / "servers" / "fsd"
    if impl is None:
        text = (ROOT / "servers" / "fsd" / "fsd.s").read_text()
        (fsd / "fsd.s").write_text(
            text.replace('.include "fsd-impl.s"', '.include "fsd-rust.s"')
        )
    else:
        (fsd / "fsd.s").write_text((ROOT / "servers" / "fsd" / "fsd.s").read_text())
        server.write_impl("fsd", impl, fsd / "fsd-impl.s")
    image = tree / f"{impl}.dti"
    done = subprocess.run(
        ["detrytus", "asm", "shell.s", "-o", str(image)],
        cwd=tree,
        capture_output=True,
        text=True,
        timeout=300,
    )
    done.image = image  # type: ignore[attr-defined]
    return done


def test_the_rust_image_is_the_same_whichever_way_fsd_s_names_it(tree):
    server.build_tryst("fsd", tree / "servers" / "fsd" / "fsd-tryst.s")
    before = assemble(tree, None)
    after = assemble(tree, "rust")
    assert before.returncode == 0, before.stderr
    assert after.returncode == 0, after.stderr
    assert before.image.read_bytes() == after.image.read_bytes()


def test_the_tryst_fsd_links_into_the_kernel_image(tree):
    server.build_tryst("fsd", tree / "servers" / "fsd" / "fsd-tryst.s")
    done = assemble(tree, "tryst")
    assert done.returncode == 0, done.stderr
    assert (tree / "tryst.dti").stat().st_size > 0
    labels = fs.dti_metadata((tree / "tryst.dti").read_bytes())["labels"]
    assert "fs$fsd_main" in labels and "tryst_panic" in labels


def main_with(*body: str) -> str:
    lines = "".join(f"        {line}\n" for line in body)
    return (
        "# fn fsd_main, x.tst:1\nfs$fsd_main:\n        addi  sp, sp, -6\n"
        f"{lines}fs$fsd_main$1:\n        ret\n{BIG}"
    )


@pytest.mark.parametrize(
    "branch",
    [
        "br3   t1, fs$big, fs$fsd_main$1",
        "br3   t1, fs$fsd_main$1, fs$big",
        "br3.likely t1, fs$fsd_main$1, fs$big",
    ],
)
def test_a_three_way_branch_to_another_function_fails_the_build(branch):
    with pytest.raises(BuildError):
        server.check_stack(main_with(branch), HOST)


def test_a_three_way_branch_to_its_own_labels_is_no_error():
    server.check_stack(main_with("br3   t1, fs$fsd_main$1, fs$fsd_main$1"), HOST)


def test_a_tail_call_through_a_register_fails_the_build():
    with pytest.raises(BuildError):
        server.check_stack(main_with("la    t0, fs$big", "jalr  zero, 0(t0)"), HOST)
