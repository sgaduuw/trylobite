"""docs/decisions/ holds a file a decision, and CONTEXT.md only the glossary.

A branch from before the split still adds its entry to CONTEXT.md, and git
merges that without a conflict; the first test is what notices.
"""

import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).parent.parent
DECISIONS = ROOT / "docs" / "decisions"
NAME = r"\d{4}-\d\d-\d\d-[a-z0-9-]+\.md"


def test_context_holds_only_the_glossary():
    headings = re.findall(r"^#+ .*", (ROOT / "CONTEXT.md").read_text(), re.M)
    assert headings == ["# CONTEXT.md", "## Glossary"], (
        "a decision goes in docs/decisions/ (CONTEXT.md says how)"
    )


def test_a_decision_is_named_and_titled_by_its_date():
    files = sorted(DECISIONS.iterdir())
    assert files
    for path in files:
        assert re.fullmatch(NAME, path.name), path.name
        title = path.read_text().split("\n", 1)[0]
        assert title.startswith(f"# {path.name[:10]} · "), path.name


def test_every_decision_referred_to_exists():
    listed = subprocess.run(
        ["git", "grep", "-hoE", rf"(decisions/|\]\(){NAME}".replace(r"\d", "[0-9]")],
        cwd=ROOT,
        capture_output=True,
        text=True,
        check=True,
    ).stdout
    names = set(re.findall(NAME, listed))
    assert names
    assert sorted(n for n in names if not (DECISIONS / n).exists()) == []
