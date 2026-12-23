"""docs/decisions/ holds a file a decision, and CONTEXT.md only the glossary.

A branch from before the split still adds its entry to CONTEXT.md, and a
conflict resolved by keeping both sides leaves it there.
"""

import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).parent.parent
DECISIONS = ROOT / "docs" / "decisions"
NAME = r"\d{4}-\d\d-\d\d-[\w-]+\.md"


def test_context_holds_only_the_glossary():
    headings = re.findall(r"^#+ .*", (ROOT / "CONTEXT.md").read_text(), re.M)
    assert headings == ["# CONTEXT.md", "## Glossary"], (
        "a decision goes in docs/decisions/ (CONTEXT.md says how)"
    )


def test_a_decision_is_named_and_titled_by_its_date():
    files = sorted(DECISIONS.glob("[!.]*"))
    assert files
    for path in files:
        assert re.fullmatch(r"[a-z0-9-]+\.md", path.name), path.name
        assert re.fullmatch(NAME, path.name), path.name
        title = path.read_text().split("\n", 1)[0]
        assert title.startswith(f"# {path.name[:10]} · "), path.name


def test_every_decision_referred_to_exists():
    """By name anywhere, and by link from where the link is. The plans and
    specs are history: they are not read, and a path to one (detrytus' too,
    and broken over two lines) is no decision's."""
    dated = r"[0-9]{4}-[0-9]{2}-[0-9]{2}-[A-Za-z0-9_-]+\.md"
    listed = subprocess.run(
        ["git", "grep", "-lE", dated, "--", ":!docs/superpowers"],
        cwd=ROOT,
        capture_output=True,
        text=True,
        check=True,
    ).stdout.splitlines()
    decisions = {path.name for path in DECISIONS.iterdir()}
    missing = []
    for file in listed:
        path = ROOT / file
        text = re.sub(rf"superpowers/\w+/[\s/!#]*{NAME}", "", path.read_text())
        names = re.findall(NAME, text)
        missing += [(file, n) for n in names if n not in decisions]
        if path.suffix == ".md":
            links = re.findall(rf"\]\(([\w./-]*{NAME})[)#]", text)
            missing += [(file, x) for x in links if not (path.parent / x).exists()]
    assert missing == []
