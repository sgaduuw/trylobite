"""Scripting in the shell: lists (; && ||), if, while, until, for, case,
functions, test and [, read, $((...)), $(...), patterns, background
jobs, and scripts run as `sh FILE`, `sh -c`, `.` or by their #! line."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image

MAX = 29074868501520029845195084  # a double word's largest, (3^54 - 1) / 2


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def said(shell, typed: str, disk=None, max_steps=60_000_000) -> str:
    """What the shell said to typed, the kernel's messages left out."""
    result = run_image(shell, input=typed, disk=disk or bin_disk(), max_steps=max_steps)
    assert result.exit_code == 0, result.console
    return re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)


def outputs(shell, typed: str, disk=None) -> list[str]:
    """What each command printed, the prompts and echoed lines left out."""
    out = said(shell, typed, disk)
    lines = []
    for line in out.splitlines():
        if line.startswith("$ ") or line.startswith("> ") or line in ("$", ">"):
            continue
        lines.append(line)
    return lines


def test_every_built_in_is_one_that_call_runs():
    # any_name's list says what is a built-in, and call finds it: a name of
    # the list alone would run as `.`, the last of call's chain.
    source = (ROOT / "bin/sh/builtins.tst").read_text()
    listed = re.search(r'let names = "([^"]+)"', source)[1].split()
    called = re.search(r"pub fn call\(.*?\n}\n", source, re.S)[0]
    run = [*re.findall(r'name\.same\("([^"]+)"\)', called), ".", "source"]
    assert len(listed) == 32 and sorted(listed) == sorted(run)


def test_lists_run_in_turn_and_on_status(shell):
    typed = (
        "echo a; echo b\n"
        "true && echo yes || echo no\n"
        "false && echo yes || echo no\n"
        "false || false || echo third\n"
        "! false && echo negated\n"
    )
    assert outputs(shell, typed) == ["a", "b", "yes", "no", "third", "negated"]


def test_if_elif_else(shell):
    typed = (
        "for n in 1 2 3; do\n"
        "if [ $n -eq 1 ]; then echo one; elif [ $n = 2 ]; then echo two\n"
        "else echo many; fi\n"
        "done\n"
    )
    assert outputs(shell, typed) == ["one", "two", "many"]


def test_while_until_break_and_continue(shell):
    typed = (
        "i=0; while [ $i -lt 5 ]; do i=$((i + 1)); "
        "if [ $i = 2 ]; then continue; fi; if [ $i = 4 ]; then break; fi; "
        "echo i$i; done\n"
        "until [ $i -le 0 ]; do i=$((i - 2)); echo u$i; done\n"
        "for a in 1 2; do for b in x y; do "
        "if [ $b = y ]; then continue 2; fi; echo $a$b; done; done\n"
    )
    assert outputs(shell, typed) == ["i1", "i3", "u2", "u0", "1x", "2x"]


def test_case_patterns(shell):
    typed = (
        "for w in apple b42 '*' zz; do case $w in\n"
        "a*) echo fruit;;\n"
        "b[0-9]*|c) echo code;;\n"
        "'*') echo star;;\n"
        "*) echo other $w\n"
        "esac; done\n"
    )
    assert outputs(shell, typed) == ["fruit", "code", "star", "other zz"]


def test_functions_parameters_and_return(shell):
    typed = (
        'greet() { echo "hi $1 ($#: $@)"; return 3; }\n'
        "greet bob 'ann lee'; echo $?\n"
        'each() { for a in "$@"; do echo "[$a]"; done; }\n'
        "each 'a b' c\n"
        "fact() { if [ $1 -le 1 ]; then echo 1; "
        "else echo $(( $1 * $(fact $(( $1 - 1 ))) )); fi; }\n"
        "fact 5\n"
        "deep() { deep; }\ndeep\necho $?\n"
    )
    assert outputs(shell, typed) == [
        "hi bob (2: bob ann lee)",
        "3",
        "[a b]",
        "[c]",
        "120",
        "sh: functions call each other too deep",
        "1",
    ]


def test_functions_nest_to_the_limit_through_compound_commands(shell):
    # Each call goes through { }, while and if, with a redirection: three
    # compound commands, each a pipeline's frames on the shell's stack.
    # MAX_DEPTH (sh/shell.tst, 40) calls must fit in the stack the kernel
    # grows and end with the limit's message.
    typed = (
        "echo > o\n"
        "g() { while true; do if [ $1 -lt 99 ]; then "
        "echo x$1; g $(($1 + 1)) < o; fi; break; done; }\n"
        "g 1\necho $?\n"
    )
    assert outputs(shell, typed) == [f"x{i}" for i in range(1, 41)] + [
        "sh: functions call each other too deep",
        "0",
    ]


def test_deep_calls_leave_what_the_shell_holds_alone(shell):
    # #308: the shell's stack was once 177,147 trytes (9 pages) of its heap,
    # and calls deeper than that wrote over its variables and its own code
    # without a fault. Four compound commands a call pass that size before
    # MAX_DEPTH calls: free shows they did, at the first and the last call.
    typed = (
        "kept=safe\n"
        "h() { echo $kept; }\n"
        "g() { while true; do if true; then while true; do "
        "if [ $1 = 1 -o $1 = 40 ]; then free; fi; g $(($1 + 1)); "
        "break; done; fi; break; done; }\n"
        "g 1\nh\n"
    )
    out = outputs(shell, typed)
    first, last = (int(line.split()[2]) for line in out if line.startswith("pages:"))
    assert last - first > 9, out
    assert out[-2:] == ["sh: functions call each other too deep", "safe"]


def test_a_running_function_outlives_its_redefinition(shell):
    # f redefines itself while it runs: the rest of the old body still
    # runs, and the next call runs the new one. Then a function called
    # in a loop, whose steps PR 5 of #223 measures, since a call there
    # copies the body (decision 7 of its plan).
    typed = (
        'f() { echo "a$1"; f() { echo "b$1"; }; echo "c$1"; }\n'
        "for i in 1 2 3; do f $i; done\n"
        'g() { n=$((n + $1)); echo "g$1"; }\n'
        "n=0; i=0; while [ $i -lt 20 ]; do g $i; i=$((i + 1)); done; echo $n\n"
    )
    assert outputs(shell, typed) == [
        "a1",
        "c1",
        "b2",
        "b3",
        *[f"g{i}" for i in range(20)],
        "190",
    ]


def test_arithmetic(shell):
    typed = (
        "x=7\n"
        "echo $((x * 2 + 1)) $(( (x + 1) / 3 )) $((x % 4)) $((-x)) $((x > 5))\n"
        "echo $((y = x << 2)) $y $((1 && 0 || 1)) $((x == 7 ? 1 : 0))\n"
        "echo $((5 / 0))\n"
    )
    assert outputs(shell, typed) == [
        "15 2 3 -7 1",
        "sh: $((x == 7 ? 1 : 0)): not a sum",
        "63 63 1 0",
        "sh: $((5 / 0)): division by 0",
        "0",
    ]


def test_arithmetic_works_on_trits(shell):
    # The trit operators work trit by trit on balanced ternary, as
    # docs/kernel.md's worked examples show: 7 is +-+ and 2 is 0+-. One
    # line per operator. Then values past 64 bits, up to a double word.
    typed = (
        "echo $((7 & 2)) $((5 & 3))\n"
        "echo $((7 | 2)) $((5 | 3))\n"
        "echo $((7 ^ 2)) $((5 ^ 3)) $((7 ^ 2 ^ 2))\n"
        # 9464 is +++000--- and 6056 is +0-+0-+0-: every pair of trits.
        "echo $((9464 & 6056)) $((9464 | 6056)) $((9464 ^ 6056))\n"
        "echo $((~7)) $((~-2))\n"
        "echo $((7 << 2)) $((7 << -1)) $((1 << 54))\n"
        "echo $((7 >> 1)) $((7 >> 2)) $((8 >> 1)) $((-7 >> 1))\n"
        "echo $((9223372036854775807 + 1))\n"
        "[ 10000000000000000000 -gt 9223372036854775807 ] && echo bigger\n"
    )
    assert outputs(shell, typed) == [
        "-4 -4",
        "13 12",
        "4 3 -2",
        "5792 9728 -5824",
        "-7 2",
        "63 2 0",
        "2 1 3 -2",
        "9223372036854775808",
        "bigger",
    ]


def test_shift_counts_at_the_edges(shell):
    # Counts past a word (3^30 and its negative) and past an i32 leave 0,
    # as a count past a double word's 54 trits does. Expected values from
    # a balanced-ternary model, not from the shell.
    typed = (
        "echo $((1 << 53)) $((2 << 53)) $((1 << 27)) $((5 << 30))\n"
        "echo $((1 << 205891132094649)) $((1 << -205891132094649))\n"
        "echo $((7 >> 205891132094649)) $((7 >> -205891132094649))\n"
        "echo $((1 << 4294967295)) $((1 << 4294967296))\n"
        f"m={MAX}; echo $((m >> 27)) $((-m >> 53)) $((m >> 30))\n"
    )
    assert outputs(shell, typed) == [
        "19383245667680019896796723 -19383245667680019896796723"
        " 7625597484987 1029455660473245",
        "0 0",
        "0 0",
        "0 0",
        "3812798742493 -1 141214768240",
    ]


def test_double_words_wrap_and_divide_as_c(shell):
    typed = (
        f"m={MAX}; echo $((m + 1)) $((-m - 1)) $((m * m))\n"
        "echo $((29074868501520029845195085)) $((100000000000000000000000000))\n"
        "echo $((-7 / 2)) $((7 % -2)) $((-7 % 2))\n"
        f"m={MAX}; echo $((m & -m)) $((m ^ 1))\n"
        "x=29074868501520029845195085; echo $((x))\n"
    )
    assert outputs(shell, typed) == [
        f"{-MAX} {MAX} -14537434250760014922597542",
        f"{-MAX} -16299474006080119380780338",
        "-3 1 -1",
        f"{-MAX} -1",
        "sh: $((x)): a variable is not a number",
        "0",
    ]


def test_counts_and_statuses_keep_their_i32_range(shell):
    # exit, return, shift, wait and kill take an i32, as they did before
    # the double words; test compares double words.
    typed = (
        "exit 2147483648\n"
        "echo $?\n"
        "f() { return -2147483648; }; f; echo $?\n"
        "g() { return 2147483648; }; g; echo $?\n"
        "shift 2147483648; echo $?\n"
        "shift -1; echo $?\n"
        "wait 99999999999; echo $?\n"
        "kill -99999999999 1; echo $?\n"
        "kill -31 1; echo $?\n"
        "[ 1000000000000000000 -lt 1000000000000000001 ] && echo dword\n"
        f"[ {MAX} -gt -{MAX} ] && echo ends\n"
        f"[ {MAX}0 -eq 1 ]; echo $?\n"
    )
    assert outputs(shell, typed) == [
        "sh: exit: not a number: 2147483648",
        "2",
        "-2147483648",
        "sh: return: not a number: 2147483648",
        "2",
        "sh: shift: not a count: 2147483648",
        "2",
        "sh: shift: not a count: -1",
        "2",
        "sh: wait: not a job: 99999999999",
        "2",
        "sh: kill: no such signal: -99999999999",
        "2",
        "sh: kill: no such signal: -31",
        "2",
        "dword",
        "ends",
        "sh: test: not a number",
        "sh: test: not an expression",
        "2",
    ]


def test_command_substitution(shell):
    typed = (
        "here=$(pwd); echo at $here\n"
        'echo "[$(echo a; echo b)]"\n'
        "echo $(echo one two) $(hello | upper)\n"
    )
    out = outputs(shell, typed)
    assert out[:3] == ["at /", "[a", "b]"]
    assert out[-1] == "one two HELLO FROM A BALANCED-TERNARY MACHINE"


def test_test_and_brackets(shell):
    on = bin_disk(notes="some words\n", empty="")
    typed = (
        "test -f notes && echo file\n"
        "[ -d bin ] && echo dir\n"
        "[ -s empty ] || echo empty\n"
        "[ -e nope ] || echo missing\n"
        '[ -z "" -a -n x ] && echo strings\n'
        "[ abc != abd ] && echo differ\n"
        "[ 3 -gt 10 ] || echo numbers\n"
        "[ ! 1 = 2 ] && echo not\n"
        "[ 1 = 1\necho $?\n"
    )
    assert outputs(shell, typed, on) == [
        "file",
        "dir",
        "empty",
        "missing",
        "strings",
        "differ",
        "numbers",
        "not",
        "sh: [: no ] at the end",
        "2",
    ]


def test_read_splits_lines_into_variables(shell):
    on = bin_disk(people="ann  lee 30\nbob\n")
    typed = (
        'while read first rest; do echo "<$first|$rest>"; done < people\n'
        "read a b < people; echo $a.$b\n"
    )
    assert outputs(shell, typed, on) == ["<ann|lee 30>", "<bob|>", "ann.lee 30"]


def test_patterns_match_files(shell):
    on = bin_disk(a1="", a2="", b1="", **{".hid": ""})
    typed = "echo a*\necho ?1\necho [ab]2 b[!1]\necho 'a*' a\\*\necho bin/e*\necho *d\n"
    assert outputs(shell, typed, on) == [
        "a1 a2",
        "a1 b1",
        "a2 b[!1]",
        "a* a*",
        "bin/echo",
        "*d",
    ]


def test_a_bracket_with_no_closing_bracket_is_not_a_pattern(shell):
    # `[ ... ]` and `a[b` have no bracket expression, so no directory is
    # read for them (#206): twenty `[` lines cost the same in a directory
    # of 60 names as in an empty one. Before, each read the directory.
    from tools.fs import Filesystem

    disk = bin_disk(blocks=200)
    made = Filesystem.load(disk[0])
    for d in ("e", "m"):
        made.mkdir(d)
    for i in range(60):
        made.write(f"m/f{i:03d}", "")
    made.save(disk[0])
    lines = "[ -n x ] && echo a[b ]\n" * 20

    def steps(where: str) -> int:
        typed = f"cd /{where}\n{lines}"
        result = run_image(shell, input=typed, disk=disk, max_steps=200_000_000)
        assert result.exit_code == 0, result.console
        said = result.console.splitlines()
        assert said.count("a[b ]") == 20, result.console  # echoed lines aside
        return result.steps

    empty, full = steps("e"), steps("m")
    # 2026-12-14: 14M to 19M steps apart before (about 700,000 a line,
    # one read of /m each), 87,000 after: cd and the disks' layout, not a
    # line's cost. Under one line's read either way.
    assert abs(full - empty) < 200_000, (empty, full)


def test_patterns_still_glob_and_a_quoted_bracket_does_not_close(shell):
    on = bin_disk(a1="", a2="", b1="", x="", **{"a]": ""})
    typed = "echo [ab]1 x[!y] [a-b]*\necho a[']'1 a[\\]]\necho a[1\n"
    assert outputs(shell, typed, on) == [
        "a1 b1 x[!y] a1 a2 a] b1 bin",
        "a[]1 a]",
        "a[1",
    ]


def test_redirections_on_compound_commands_and_descriptors(shell):
    typed = (
        "{ echo one; echo two; } > out\ncat out\n"
        "for x in a b; do echo $x; done | wc\n"
        "if true; then echo inner; fi >> out\ncat out\n"
        "echo oops 2>e2 >&2\ncat e2\n"
        "nope 2> err\ncat err\n"
    )
    assert outputs(shell, typed) == [
        "one",
        "two",
        "2 2 4",
        "one",
        "two",
        "inner",
        "oops",
        "sh: no such program: nope",
    ]


def test_comments_and_continued_lines(shell):
    typed = (
        "echo a # not this\n"
        "# a whole line\n"
        "if true\nthen\n  echo b\nfi\n"
        "echo c \\\n d\n"
        "echo 'e\nf'\n"
        "for x in 1 2\ndo echo $x\ndone\n"
    )
    out = said(shell, typed)
    assert "> then\n> " in out
    assert outputs(shell, typed) == ["a", "b", "c d", "e", "f", "1", "2"]


def test_syntax_errors_are_said(shell):
    typed = "fi\necho $?\n| hello\nif true; then; fi\necho after\n"
    assert outputs(shell, typed) == [
        "sh: unexpected fi",
        "2",
        "sh: unexpected |",
        "sh: unexpected ;",
        "after",
    ]


SCRIPT = """#!/bin/sh
# a script
echo "$0 has $# arguments: $@"
total=0
for n in "$@"; do total=$((total + n)); done
echo total $total
shift
echo then $1
exit 4
"""


def test_scripts_from_files_and_strings(shell):
    on = bin_disk(add=SCRIPT, lib="hello_from() { echo hello from $1; }\nx=set\n")
    typed = (
        "sh add 1 2 3\necho $?\n"
        "chmod 755 add\n./add 5 5\n"
        "sh -c 'echo $0 got $1' me it\n"
        ". lib\nhello_from lib; echo $x\n"
        "sh nope\necho $?\n"
    )
    assert outputs(shell, typed, on) == [
        "add has 3 arguments: 1 2 3",
        "total 6",
        "then 2",
        "sh: exit 4",
        "4",
        "./add has 2 arguments: 5 5",
        "total 10",
        "then 5",
        "sh: exit 4",
        "me got it",
        "hello from lib",
        "set",
        "sh: nope: no such file or directory",
        "sh: exit 127",
        "127",
    ]


def test_a_script_with_an_error_says_its_line(shell):
    on = bin_disk(bad="echo fine\n\nif then\necho never\n")
    assert outputs(shell, "sh bad\necho $?\n", on) == [
        "fine",
        "sh: bad: line 3: unexpected then",
        "sh: exit 2",
        "2",
    ]


def test_background_jobs_and_wait(shell):
    typed = (
        "sleep 9000000 &\njobs\nwait %1\necho waited $?\nhello &\nwait\necho $! > pid\n"
    )
    out = said(shell, typed)
    assert "[1] " in out
    assert "[1]+ running  sleep 9000000\n" in out
    assert "waited 0\n" in out
    assert "hello from a balanced-ternary machine\n" in out


def test_background_needs_programs(shell):
    assert outputs(shell, "cd / &\ntrue && hello &\n") == [
        "sh: only programs run in the background",
        "sh: only a pipeline of programs runs in the background",
    ]


def test_a_call_gives_the_parameters_back(shell):
    typed = "f() { echo $1 $#; }\ng() { f x y; echo $1 $#; }\ng a\necho $# [$1]\n"
    assert outputs(shell, typed) == ["x 2", "a 1", "0 []"]


def test_how_a_value_splits_into_arguments(shell):
    # "$@" with no parameters is no argument, "" is one; blanks around a
    # value end arguments, and quotes keep them.
    typed = (
        'n() { echo $#; }\nV=\' a  b \'\nn "$@"; n ""; n $V; n "$V"; n x$V; n x"$V"$V\n'
    )
    assert outputs(shell, typed) == ["0", "1", "2", "1", "3", "3"]


def test_defaults_tell_an_empty_variable_from_an_unset_one(shell):
    typed = "E=\necho [${E-d}] [${E:-d}] [${U-d}] [${U:-d}] [${E+p}] [${E:+p}]\n"
    assert outputs(shell, typed) == ["[] [d] [d] [d] [p] []"]


def test_a_bracket_first_in_a_set_is_one_of_it(shell):
    typed = (
        "case ']' in []]) echo in;; *) echo out;; esac\n"
        "case x in [!]]) echo in;; *) echo out;; esac\n"
    )
    assert outputs(shell, typed) == ["in", "in"]


def test_a_tested_command_does_not_say_how_it_ended(shell):
    typed = (
        "fail && echo no\nfail || echo or\n! fail\nif fail; then echo no; fi\nfail\n"
    )
    assert outputs(shell, typed) == ["or", "sh: exit 3"]


def test_an_exported_variable_is_in_the_environment_once(shell):
    typed = (
        "export A=1; A=2; export A=3\n/bin/printenv A; env | grep A=\n"
        "A=4 A=5 printenv A; printenv A\n"
    )
    assert outputs(shell, typed) == ["3", "A=3", "5", "3"]


def test_a_full_environment_is_said_and_left_as_it_was(shell):
    # 65,610 trytes, past ENV_MAX.
    typed = "A=0123456789\n" + "A=$A$A$A$A$A$A$A$A$A\n" * 4
    typed += "B=1; export B; echo ${#A}\nexport A; echo $?\nprintenv A; printenv B\n"
    assert outputs(shell, typed) == [
        "65610",
        "sh: A: the environment is full",
        "1",
        "sh: exit 1",
        "1",
    ]


def test_a_built_in_outlives_the_reader_of_its_pipe(shell):
    # SIGPIPE, caught: the shell goes on, and says nothing.
    assert outputs(shell, "cat /bin/sh | fail\necho $?\n") == [
        "sh: exit 3",
        "3",
    ]


def test_a_writer_holds_no_read_end_of_its_pipe(shell):
    # sort's output fills the pipe, which only SIGPIPE ends once hello has ended.
    lines = "".join(f"{k:040}\n" for k in range(800))
    out = outputs(shell, "sort big | hello\necho $?\n", bin_disk(big=lines))
    assert out[-1] == "0"


def test_kill_cont_sets_a_stopped_job_running(shell):
    typed = (
        "spin &\nkill -STOP %1\njobs\nkill -CONT %1\njobs\n"
        "kill -STOP %1\nbg\njobs\nkill %1\nwait\n"
    )
    said_jobs = re.findall(r"^\[1\]\+ (\w+)  spin$", said(shell, typed), re.M)
    assert [s for s in said_jobs if s in ("stopped", "running")] == [
        "stopped",
        "running",
        "running",
    ]


def test_a_pipeline_stopped_before_its_last_command_leaves_that_status(shell):
    assert "148\n" in said(shell, "spin | X=1\n\x1aecho $?\nkill %1\n")


def test_waiting_for_one_job_does_not_wait_for_the_next(shell):
    # In one line, as the shell drops a job that is done at its next prompt.
    typed = "sleep 0 & spin & wait %1; echo waited; kill %2\n"
    assert "waited\n" in said(shell, typed)


def test_waiting_for_one_job_leaves_the_next_ones_status(shell):
    # The next is stopped, reading the console.
    out = said(shell, "spin &\nupper &\nkill %1; wait %1; echo $?\nkill -9 %%\n")
    assert "\n143\n" in out


def test_a_job_set_going_can_be_waited_for_in_the_same_line(shell):
    out = said(
        shell, "spin &\nkill -STOP %1\nkill -CONT %1; kill %1; wait %1; echo $?\n"
    )
    assert "\n143\n" in out


def test_wait_takes_a_number_for_the_process_that_has_it_now(shell):
    # hello's number, which the first job had, comes round again.
    typed = (
        "hello | hello | spin &\nkill -STOP %1; wait %1\n"
        "k=0; while [ $k -lt 300 ]; do fail & wait $!; s=$?; "
        "[ $s = 3 ] || echo wrong $s; k=$((k+1)); done 2> e\n"
        "echo $k\nkill -9 %1\n"
    )
    out = said(shell, typed, max_steps=120_000_000)
    assert "\n300\n" in out
    assert not re.search(r"^wrong", out, re.M)
