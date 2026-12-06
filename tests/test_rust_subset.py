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
    assert "kernel/rust/trykern/src/word.rs" in files and "bin/sh/glob.rs" in files
    assert not [
        f
        for f in files
        if f.startswith("tools/")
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
