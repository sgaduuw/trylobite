"""What trystd's main! makes of run's result (tests/rexit.rs, #223): a
Word exit code reaches sh as it is while an i32 holds it, and as 1,
failure, past one, never cut to 0; an io::Error or a Message is said
on standard error as "rexit: ERROR", whole, and an io::Error with its
number when it has no name."""

import re

from tests.kernel import ROOT, assemble_file, bin_disk, run_image

REXIT = ROOT / "tests" / "rexit.rs"

CASES = {
    "zero": "",
    "three": "sh: exit 3\n",
    "top": "sh: exit 2147483647\n",
    "low": "sh: exit -2147483648\n",
    "past": "sh: exit 1\n",
    "big": "sh: exit 1\n",
    "max": "sh: exit 1\n",
    "noent": "rexit: no such file or directory\nsh: exit 1\n",
    "odd": "rexit: system error -77\nsh: exit 1\n",
    "custom": "rexit: custom why\nsh: exit 1\n",
    "message": "rexit: only a message\nsh: exit 1\n",
    "long": f"rexit: {'m' * 600}\nsh: exit 1\n",
}


def test_exit_codes_and_errors_reach_the_shell():
    typed = "".join(f"rexit {arg}\n" for arg in CASES)
    result = run_image(
        assemble_file(ROOT / "shell.s"),
        input=typed,
        disk=bin_disk(programs=(REXIT,)),
        max_steps=40_000_000,
    )
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    want = "".join(f"$ rexit {arg}\n{said}" for arg, said in CASES.items()) + "$ \n"
    assert out == want


def test_reports_go_to_standard_error():
    typed = "rexit odd > out\nrexit message > out\nrexit noent 2> err\ncat err\n"
    result = run_image(
        assemble_file(ROOT / "shell.s"),
        input=typed,
        disk=bin_disk(programs=(REXIT,)),
        max_steps=20_000_000,
    )
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert out == (
        "$ rexit odd > out\nrexit: system error -77\nsh: exit 1\n"
        "$ rexit message > out\nrexit: only a message\nsh: exit 1\n"
        "$ rexit noent 2> err\nsh: exit 1\n"
        "$ cat err\nrexit: no such file or directory\n"
        "$ \n"
    )
