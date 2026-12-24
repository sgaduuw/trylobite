"""Which tests tests/conftest.py runs, and the order of the slow modules."""

from pathlib import Path
from types import SimpleNamespace

import pytest

from tests import conftest

HERE = Path(__file__).parent


@pytest.fixture(autouse=True)
def whole_suite(monkeypatch):
    """CI runs this module in a shard itself: each test names its own."""
    monkeypatch.delenv("TRYLOBITE_SHARD", raising=False)


def item(module: str, name: str) -> SimpleNamespace:
    return SimpleNamespace(path=HERE / f"{module}.py", name=name)


def test_slow_modules_come_first_in_their_order():
    first, second, third = conftest.SLOW_FIRST[:3]
    items = [
        item("test_pipes", "a"),
        item(third, "b"),
        item(first, "c"),
        item("test_nothing_slow", "d"),
        item(first, "e"),
        item(second, "f"),
    ]
    before = list(items)
    conftest.slow_first(items)
    assert [i.name for i in items] == ["c", "e", "f", "b", "a", "d"]
    assert sorted(i.name for i in items) == sorted(i.name for i in before)


def test_every_slow_module_exists():
    for name in conftest.SLOW_FIRST:
        assert (HERE / f"{name}.py").is_file(), name


def collected():
    return [
        item("test_pipes", "a"),
        item(conftest.SLOW_FIRST[0], "b"),
        item("test_x", "c"),
    ]


def test_a_plain_run_keeps_the_files_order():
    items = collected()
    conftest.pytest_collection_modifyitems(SimpleNamespace(), items)
    assert [i.name for i in items] == ["a", "b", "c"]


def test_an_xdist_worker_starts_the_slow_modules_first():
    items = collected()
    conftest.pytest_collection_modifyitems(SimpleNamespace(workerinput={}), items)
    assert [i.name for i in items] == ["b", "a", "c"]


def test_the_shards_run_every_test_once(monkeypatch):
    ran = []
    for shard in ("1/3", "2/3", "3/3"):
        items = [item("test_x", str(n)) for n in range(10)]
        monkeypatch.setenv("TRYLOBITE_SHARD", shard)
        conftest.pytest_collection_modifyitems(SimpleNamespace(), items)
        ran.append([i.name for i in items])
    assert ran == [["0", "3", "6", "9"], ["1", "4", "7"], ["2", "5", "8"]]


@pytest.mark.parametrize("shard", ["0/3", "4/3", "1/0", "3", "a/b", "-1/3", "1/3/3"])
def test_a_shard_that_is_not_one_is_refused(monkeypatch, shard):
    monkeypatch.setenv("TRYLOBITE_SHARD", shard)
    with pytest.raises(pytest.UsageError, match="TRYLOBITE_SHARD"):
        conftest.this_shard()
