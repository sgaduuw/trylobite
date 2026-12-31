import re
import subprocess
from pathlib import Path

import pytest

from tools import subset


def test_the_tree_is_within_its_baseline():
    found = subset.violations(subset.scope_files())
    assert subset.compare(found, subset.read_baseline()) == []


def test_compare_reports_over_new_and_under():
    base = {("a.rs", "float"): 2, ("b.rs", "dyn-trait"): 1}
    found = {("a.rs", "float"): 3, ("c.rs", "async"): 1}
    msgs = subset.compare(found, base)
    assert msgs == [
        "a.rs: float: 3, baseline 2: outside the Rust subset (docs/rust-subset.md)",
        "b.rs: dyn-trait: 0, baseline 1: "
        "lower the baseline (uv run python tools/subset.py --update)",
        "c.rs: async: 1, baseline 0: outside the Rust subset (docs/rust-subset.md)",
    ]


def test_update_lowers_and_drops_but_never_raises():
    base = {("a.rs", "float"): 2, ("gone.rs", "dyn-trait"): 1}
    assert subset.update({("a.rs", "float"): 1}, base) == {("a.rs", "float"): 1}
    with pytest.raises(subset.SubsetError, match=r"a\.rs: float"):
        subset.update({("a.rs", "float"): 3}, base)
    with pytest.raises(subset.SubsetError, match=r"new\.rs: union"):
        subset.update({("new.rs", "union"): 1}, base)


def test_baseline_round_trips(tmp_path):
    counts = {("x.rs", "float"): 4, ("a/b.rs", "int-binary"): 12}
    subset.write_baseline(counts, tmp_path / "b.txt")
    assert subset.read_baseline(tmp_path / "b.txt") == counts


def test_scope():
    files = subset.scope_files()
    assert (
        "kernel/rust/trykern/src/word.rs" in files and "bin/rthreads/main.rs" in files
    )
    # tools/fsbench is a guest program (tools/subset.py, SCOPE_DIRS); the
    # rest of tools/ is host code.
    assert "tools/fsbench/main.rs" in files
    assert not [
        f
        for f in files
        if (f.startswith("tools/") and not f.startswith("tools/fsbench/"))
        or f.endswith("_tests.rs")
        or f.endswith("/tests.rs")
        or "/tests/" in f
    ]


def test_every_exemption_names_a_file_in_scope_and_a_reason():
    files = set(subset.scope_files())
    for path, (rules, reason) in subset.EXEMPT.items():
        assert path in files and rules and reason


def test_an_unparsable_file_fails_loudly(tmp_path):
    bad = tmp_path / "bad.rs"
    bad.write_text("fn (")
    with pytest.raises(subset.SubsetError, match=r"bad\.rs"):
        subset.violations([str(bad)], root=tmp_path)


def test_end_to_end_counts(tmp_path):
    f = tmp_path / "x.rs"
    f.write_text("fn f(a: &dyn T, b: u32) {}\n")
    assert subset.violations(["x.rs"], root=tmp_path) == {
        ("x.rs", "dyn-trait"): 1,
        ("x.rs", "int-binary"): 1,
    }


# Granny's reproductions from the final review: module files a `mod`
# declaration gates under a cfg.
_GATED_MOD = re.compile(
    r"#\[cfg\((?P<cond>[^\]]*)\)\]\s*(?:pub(?:\([a-z]+\))?\s+)?mod\s+(?P<name>\w+)\s*;"
)


def _gated_module_files():
    """(file, condition) for each module file declared under a cfg."""
    for path in subset.scope_files():
        src = (subset.ROOT / path).read_text()
        here = Path(path)
        base = (
            here.parent
            if here.name in ("lib.rs", "main.rs", "mod.rs")
            else here.with_suffix("")
        )
        for m in _GATED_MOD.finditer(src):
            for cand in (base / f"{m['name']}.rs", base / m["name"] / "mod.rs"):
                if (subset.ROOT / cand).exists():
                    yield cand.as_posix(), m["cond"]


def test_test_only_module_files_are_not_counted():
    found = subset.violations(subset.scope_files())
    counted = sorted(
        {
            f
            for f, cond in _gated_module_files()
            if re.search(r"\btest\b", cond) and "not(test" not in cond
        }
        & {f for f, _ in found}
    )
    assert counted == []


def test_std_only_module_files_skip_int_binary():
    found = subset.violations(subset.scope_files())
    counted = sorted(
        f
        for f, cond in _gated_module_files()
        if cond == 'feature = "std"' and (f, "int-binary") in found
    )
    assert counted == []


def test_guest_test_programs_are_in_scope():
    # The tests' own programs are built for detrytus and run inside the
    # system, so under the owner's rule they follow the subset.
    files = subset.scope_files()
    assert "tests/asuser.rs" in files and "tests/rpipe.rs" in files
    assert not [
        f
        for f in files
        if (f.startswith("tools/") and not f.startswith("tools/fsbench/"))
        or f.endswith("_tests.rs")
        or f.endswith("/tests.rs")
    ]


def test_host_only_test_files_stay_out(tmp_path):
    # Every tests/*.rs of the repository is a guest program today, so the
    # host-only cases are built on a synthetic tree: a crate's own tests/
    # directory runs under cargo test, and so do tests.rs and *_tests.rs.
    for name in (
        "tests/guest.rs",
        "tests/sub/deep.rs",
        "crates/x/tests/it.rs",
        "crates/x/src/tests.rs",
        "crates/x/src/io_tests.rs",
        "tools/rust/h/src/main.rs",
    ):
        path = tmp_path / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("")
    subprocess.run(["git", "init", "-q"], cwd=tmp_path, check=True)
    subprocess.run(["git", "add", "."], cwd=tmp_path, check=True)
    assert subset.scope_files(tmp_path) == ["tests/guest.rs"]


def test_guest_program_module_directory_is_in_scope(tmp_path):
    # tools/fs.py builds a guest test program, tests/NAME.rs, with the
    # modules in tests/NAME/ beside it (program_parts), so a guest
    # program's modules run inside the system and follow the subset like
    # the program itself.
    for name in ("tests/prog.rs", "tests/prog/part.rs"):
        path = tmp_path / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("mod part;\n" if name == "tests/prog.rs" else "")
    subprocess.run(["git", "init", "-q"], cwd=tmp_path, check=True)
    subprocess.run(["git", "add", "."], cwd=tmp_path, check=True)
    assert subset.scope_files(tmp_path) == ["tests/prog.rs", "tests/prog/part.rs"]


def test_scope_drops_module_files_gated_on_test(tmp_path):
    src = tmp_path / "crates" / "x" / "src"
    (src / "deep").mkdir(parents=True)
    (src / "lib.rs").write_text(
        '#[cfg(all(test, feature = "std"))]\nmod helper;\n'
        "#[cfg(test)]\n#[allow(dead_code)]\npub(crate) mod deep;\n"
        '#[cfg(any(test, feature = "std"))]\nmod both;\n'
        "#[cfg(not(test))]\nmod real;\n"
        '#[cfg(feature = "std")]\npub mod host;\n'
    )
    for name in ("helper", "both", "real", "host"):
        (src / f"{name}.rs").write_text("")
    (src / "deep" / "mod.rs").write_text("mod inner;\n")
    (src / "deep" / "inner.rs").write_text("")
    subprocess.run(["git", "init", "-q"], cwd=tmp_path, check=True)
    subprocess.run(["git", "add", "."], cwd=tmp_path, check=True)
    assert subset.scope_files(tmp_path) == [
        "crates/x/src/both.rs",
        "crates/x/src/host.rs",
        "crates/x/src/lib.rs",
        "crates/x/src/real.rs",
    ]


@pytest.fixture
def driver(tmp_path, monkeypatch):
    """main() on a temporary baseline, with a fixed set of violations."""
    monkeypatch.setattr(subset, "BASELINE", tmp_path / "baseline.txt")
    monkeypatch.setattr(subset, "scope_files", lambda: ["a.rs"])
    monkeypatch.setattr(subset, "violations", lambda _files: {("a.rs", "float"): 2})
    return subset.BASELINE


def test_main_init_check_and_refusal(driver, capsys):
    baseline = driver
    assert subset.main(["--init"]) == 0
    assert subset.read_baseline(baseline) == {("a.rs", "float"): 2}
    assert subset.main([]) == 0
    assert subset.main(["--init"]) == 2
    assert "exists" in capsys.readouterr().err
    assert subset.read_baseline(baseline) == {("a.rs", "float"): 2}
    assert subset.main(["--bogus"]) == 2


def test_main_fails_over_and_under(driver):
    baseline = driver
    subset.write_baseline({("a.rs", "float"): 1}, baseline)
    assert subset.main([]) == 1
    subset.write_baseline({("a.rs", "float"): 3}, baseline)
    assert subset.main([]) == 1


def test_main_update_writes_and_reports_old_and_new(driver, capsys):
    baseline = driver
    subset.write_baseline({("a.rs", "float"): 3, ("b.rs", "union"): 1}, baseline)
    assert subset.main(["--update"]) == 0
    assert subset.read_baseline(baseline) == {("a.rs", "float"): 2}
    out = capsys.readouterr().out
    assert out == "a.rs: float: 3 -> 2\nb.rs: union: 1 -> 0\n2 entries lowered\n"
    subset.write_baseline({("a.rs", "float"): 1}, baseline)
    assert subset.main(["--update"]) == 2
    assert subset.read_baseline(baseline) == {("a.rs", "float"): 1}


def test_main_malformed_or_missing_baseline_exits_2(driver, capsys):
    baseline = driver
    assert subset.main([]) == 2
    assert "baseline.txt" in capsys.readouterr().err
    baseline.write_text("a.rs\tfloat\t2\n<<<<<<< HEAD\n")
    assert subset.main([]) == 2
    assert "line 2" in capsys.readouterr().err
    baseline.write_text("a.rs\tfloat\ttwo\n")
    assert subset.main(["--update"]) == 2
    assert "line 1" in capsys.readouterr().err


def _manifest_tree(tmp_path, files):
    """A tracked synthetic tree: {path: Cargo.toml text}."""
    for name, text in files.items():
        path = tmp_path / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
    subprocess.run(["git", "init", "-q"], cwd=tmp_path, check=True)
    subprocess.run(["git", "add", "."], cwd=tmp_path, check=True)
    return tmp_path


DEBUG_UNDER = {
    "inline": '[dependencies]\ntrynum = { path = "../trynum", features = ["debug"] }\n',
    "table": '[dependencies.trynum]\npath = "../trynum"\nfeatures = ["debug"]\n',
    "target": (
        "[target.'cfg(unix)'.dependencies]\n"
        'trynum = { path = "../trynum", features = ["debug"] }\n'
    ),
    "renamed": (
        "[dependencies]\n"
        'num = { package = "trynum", path = "../trynum", features = ["debug"] }\n'
    ),
}


@pytest.mark.parametrize("name", DEBUG_UNDER)
def test_trynum_debug_under_dependencies_is_refused(tmp_path, name):
    root = _manifest_tree(tmp_path, {"crates/x/Cargo.toml": DEBUG_UNDER[name]})
    msgs = subset.trynum_debug(root)
    assert len(msgs) == 1 and msgs[0].startswith("crates/x/Cargo.toml: ")


def test_trynum_debug_allowed_under_dev_dependencies_or_absent(tmp_path):
    root = _manifest_tree(
        tmp_path,
        {
            "crates/dev/Cargo.toml": (
                '[dependencies]\ntrynum = { path = "../trynum" }\n'
                "[dev-dependencies]\n"
                'trynum = { path = "../trynum", features = ["debug"] }\n'
            ),
            "crates/plain/Cargo.toml": '[dependencies]\ntrynum = "1"\n',
            "crates/other/Cargo.toml": (
                '[dependencies]\nserde = { version = "1", features = ["debug"] }\n'
            ),
            # trynum's own manifest defines the feature; it depends on nothing.
            "crates/trynum/Cargo.toml": "[features]\ndebug = []\n",
            # host tools are outside the scope directories
            "tools/rust/h/Cargo.toml": DEBUG_UNDER["inline"],
        },
    )
    assert subset.trynum_debug(root) == []


def test_trynum_debug_on_the_real_tree():
    assert subset.trynum_debug() == []


def test_the_document_names_every_i32_signature():
    # docs/rust-subset.md lists what the exemption lets through, for a reader
    # to look at.
    doc = (subset.ROOT / "docs/rust-subset.md").read_text()
    found = {
        m[1]
        for f in (subset.ROOT / "kernel/rust/trykern/src").glob("*.rs")
        for m in re.finditer(r'extern "C" fn (\w+)\(([^{;]*?)\{', f.read_text())
        if re.search(r"\b[iu]32\b", m[2])
    }
    assert {name for name in found if f"`{name}`" not in doc} == set()
    said = int(re.search(r"These (\d+) definitions", doc)[1])
    assert said == len(found) + 2  # trystd's main and entry
