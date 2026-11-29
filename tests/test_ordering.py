"""The order tests/conftest.py runs the slow modules in."""

from pathlib import Path
from types import SimpleNamespace

from tests import conftest

HERE = Path(__file__).parent


def item(module: str, name: str) -> SimpleNamespace:
    return SimpleNamespace(path=HERE / f"{module}.py", name=name)


def test_slow_modules_come_first_in_their_order():
    items = [
        item("test_pipes", "a"),
        item("test_crypto", "b"),
        item("test_ssh", "c"),
        item("test_boot", "d"),
        item("test_ssh", "e"),
        item("test_login", "f"),
    ]
    before = list(items)
    conftest.slow_first(items)
    assert [i.name for i in items] == ["c", "e", "f", "b", "a", "d"]
    assert sorted(i.name for i in items) == sorted(i.name for i in before)


def test_every_slow_module_exists():
    for name in conftest.SLOW_FIRST:
        assert (HERE / f"{name}.py").is_file(), name
