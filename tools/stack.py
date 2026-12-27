"""How much stack compiled code can take: a walk of the frames and calls in
the assembly that `detrytus tryst` and `detrytus ll` write. tools/server.py
checks a server's section with it, and tools/kernel.py the kernel's, whose
Tryst calls its Rust, so the two are walked as one text."""

from __future__ import annotations

import re
from collections.abc import Iterable, Mapping
from functools import cache
from itertools import pairwise, takewhile
from pathlib import Path

from tools.build import BuildError

LABEL = re.compile(r"^([A-Za-z_$.][\w$.]*):", re.M)
NAME = re.compile(r"[A-Za-z_$.][\w$.]*")


def asm_leaf(texts: list[str]) -> int:
    """The largest frame any function of the assembly takes, each label a
    function (functions(), not by_header): the walk sees only the compiled
    code, and these functions are its leaves (check_assembly)."""
    return max((n for t in texts for n in functions(t)[0].values()), default=0)


# What the compilers write above each function: Tryst `# fn NAME, file:line`
# and `# closure SYMBOL, ...`, and its division helpers; `detrytus ll`, which
# translates the kernel's Rust, `# @NAME, file:line`.
HEADER = re.compile(r"# (?:fn |closure |@|\S+: DWord )")
# A call or a jump through a register. A match with many arms jumps so, by a
# table of the function's own labels right after it: a label, then `.word` lines.
REGISTER = re.compile(r"\s*jalr\s+(ra|zero),")
TABLE_WORDS = re.compile(r"\s*\.word\s+(.*)$")
# What the compilers write that moves the stack pointer: a frame made or
# given back, and a return to the frame pointer.
SP_KNOWN = re.compile(r"\s*(?:addi\s+sp, sp, -?\d+|mv\s+sp, s\d+)\s*(?:#|$)")
SP_MOVED = re.compile(r"\s*(?!s[wht]\b|b)[\w.]+\s+sp,")
# This hart's kernel stack (kernel/data.s), these three lines in a row, no
# label between them: hart 0's top, and tp times 2187 added to it.
NEW_STACK = (
    re.compile(r"li\s+sp, kstack_mid$"),
    re.compile(r"shi\s+t0, tp, 7$"),
    re.compile(r"add\s+sp, sp, t0$"),
)
# Any label, a numbered one too, which a branch can reach mid-sequence.
ANY_LABEL = re.compile(r"^\s*[\w.$]+\s*:")
# The instructions after which the next label is not fallen into.
LEAVES = re.compile(r"\s*(?:ret|j|jr|tail|sret)\b|\s*jalr\s+zero,")
# A name for a value: kernel/checks.s names each checked routine by one of
# its two entries, so a call by the name goes to the labels the value names.
EQU = re.compile(r"\s*\.(?:equ|set)\s+([\w$.]+)\s*,(.*)")
# A conditional branch (not band, bor and the other binary ops), its operands.
BRANCH = re.compile(r"\s*(?:c\.)?b(?:eq|ne|lt|ge|le|gt)z?(?:\.\w+)?\s+(.*)$")
# The three-way branch a match on a Trit writes: its last two are labels.
BRANCH3 = re.compile(r"\s*br3(?:\.\w+)?\s+(.*)$")


def function_labels(text: str, by_header: bool) -> set[str]:
    """The labels that begin a function. In hand-written assembly, each label
    (asm_leaf). Tryst names a function's own labels (loops, branches, its
    return) by its symbol and a suffix ($1, $oob, $ret), which an
    instance's symbol, mangled with its types, can look like too: there a
    function is the label under a header comment."""
    if not by_header:
        return set(LABEL.findall(text))
    lines = text.splitlines()
    under = (
        LABEL.match(line) for above, line in pairwise(lines) if HEADER.match(above)
    )
    return {m[1] for m in under if m}


def own_labels(text: str, names: set[str]) -> dict[str, set[str]]:
    """The labels each function holds: those between its own and the next
    function's (its loops and its return, and the copies of what the
    compiler inlined into it, which keep their callee's names)."""
    held: dict[str, set[str]] = {}
    current = None
    for m in LABEL.finditer(text):
        if m[1] in names:
            current = m[1]
            held[current] = set()
        elif current is not None:
            held[current].add(m[1])
    return held


def placed(
    line: str,
    call: re.Match | None,
    current: str,
    own: set[str],
    external: frozenset[str],
) -> None:
    """In Tryst's output, a transfer that reaches no function must be to
    the host's assembly or, for a jump or branch, to a label the function
    holds; anything else is a BuildError, since the walk would not count what
    it reaches."""
    if call and call[2] not in external and not (call[1] == "j" and call[2] in own):
        raise BuildError(
            f"{current} {call[1]}s {call[2]}, which is under no header the walk "
            "knows and is no label of the assembly it calls"
        )
    two, three = BRANCH.match(line), BRANCH3.match(line)
    operands = (two or three) and (two or three)[1].split("#")[0].split(",")
    for where in (o.strip() for o in (operands or [])[-2 if three else -1 :]):
        if where not in external and where not in own:
            raise BuildError(
                f"{current} branches to {where}, which is none of its own "
                "labels and none of the assembly it calls"
            )


def by_register(line: str, after: list[str], current: str, own: set[str]) -> bool:
    """Whether a line of a compiler's output goes to another function through
    a register: a call or a tail call through a pointer, but not a jump by
    the table that begins at after's first line, whose labels must all be the
    function's own."""
    m = REGISTER.match(line)
    if not m or m[1] == "ra" or not after or not LABEL.match(after[0]):
        return bool(m)
    rows = [row[1] for row in takewhile(bool, map(TABLE_WORDS.match, after[1:]))]
    reached = {word.strip() for row in rows for word in row.split("#")[0].split(",")}
    if reached - own:
        raise BuildError(
            f"{current} jumps by a table to {', '.join(sorted(reached - own))}, "
            "none of its own labels"
        )
    return not reached


def pointer_calls(
    text: str,
    frames: dict[str, int],
    calls: dict[str, set[str]],
    pointers: set[str],
    by_header: bool,
) -> None:
    # A call through a pointer may reach any function whose address the
    # section writes as data (every entry of a `.tryte` line) or takes with
    # `la`: count each as its callee.
    taken = {
        name
        for line in re.findall(r"^\s*\.tryte\b.*$", text, re.M)
        for name in re.findall(r"\(([\w$.]+)\)", line)
    }
    taken |= set(re.findall(r"^\s*la\s+\w+, ([\w$.]+)", text, re.M))
    taken &= set(frames)
    if by_header and pointers and not taken:
        # Tryst writes no function pointer today: a call through a register
        # that no table names would reach a function the walk cannot find.
        raise BuildError(
            f"{', '.join(sorted(pointers))} call through a register, and no "
            "function's address is written as data for it to reach"
        )
    for f in pointers:
        calls[f] |= taken


def functions(
    text: str, by_header: bool = False, external: frozenset[str] = frozenset()
) -> tuple[dict[str, int], dict[str, set[str]]]:
    """Each function's frame in trytes, and the functions it calls (by_header:
    Tryst's, whose jumps to its own labels are no calls). There a call or jump
    to anything else must be a label of the assembly it calls (external), or
    a jump to the function's own label: a function the headers do not name
    would otherwise drop out of the walk, and its frame with it."""
    frames: dict[str, int] = {}
    first: dict[str, int] = {}
    pushed: dict[str, int] = {}
    calls: dict[str, set[str]] = {}
    pointers: set[str] = set()
    names = function_labels(text, by_header)
    held = own_labels(text, names) if by_header else {}
    current = None
    lines = text.splitlines()
    for at, line in enumerate(lines):
        m = LABEL.match(line)
        if m and m[1] in names:
            current = m[1]
            frames[current], calls[current] = 0, set()
            line = line[m.end() :]  # assembly may go on after its label
        if current is None:
            continue
        if by_header and SP_MOVED.match(line) and not SP_KNOWN.match(line):
            raise BuildError(
                f"{current} moves the stack pointer in a way the walk does not "
                f"count: {line.strip()}"
            )
        m = re.search(r"addi\s+sp, sp, -(\d+)", line)
        if m:  # the frame, then room for a call's arguments on the stack
            n = int(m[1])
            if current not in first:
                first[current] = n
            else:
                pushed[current] = max(pushed.get(current, 0), n)
            frames[current] = first[current] + pushed.get(current, 0)
        m = re.search(r"\b(call|tail|j)\s+([\w$.]+)", line)
        # A call or a jump to a function. Tryst's calls to the host's assembly
        # are left out: the stack leaves room for its largest frame (asm_leaf).
        if m and (not by_header or m[2] in names):
            calls[current].add(m[2])
        elif by_header:
            placed(line, m, current, held[current], external)
        # A call through a pointer, and in the compilers' output a tail call
        # through one too, which must also reach a function a table names
        # (what asm_leaf reads takes only frames from here).
        if by_header and by_register(line, lines[at + 1 :], current, held[current]):
            pointers.add(current)
    pointer_calls(text, frames, calls, pointers, by_header)
    return frames, calls


def assembly_labels(path: Path) -> set[str]:
    """The labels the host's assembly file defines."""
    return set(LABEL.findall(path.read_text()))


# A call or a jump by name, the register it links in left out.
GOES = re.compile(r"\s*(?:c\.)?(?:call|tail|j|jal)\s+(?:\w+\s*,)?(.*)")


def goes_to(code: str) -> set[str]:
    """What a line, its label and comment cut off, calls, jumps to or
    branches to, by name."""
    m = BRANCH.match(code) or BRANCH3.match(code) or GOES.match(code)
    return {name.strip() for name in m[1].split(",")} if m else set()


def read_assembly(texts: list[str]) -> tuple[dict[str, set[str]], dict[str, str]]:
    """What each function of hand-written assembly, each label one, goes to
    by a call, a jump, a branch or falling into the next label; and, for those
    that move the stack pointer in a way the walk does not count, how. A new
    stack is no frame: `la sp`, or `li sp, kstack_mid` moved to this hart's
    by `shi t0, tp, 7` and `add sp, sp, t0` (kernel/data.s), which every
    entry to the kernel takes and only a panic among the callees."""
    goes: dict[str, set[str]] = {}
    odd: dict[str, str] = {}
    current, last, run = "", "j", 0  # run: lines of NEW_STACK seen in a row
    for line in "\n".join(texts).splitlines():
        if m := EQU.match(line.split("#")[0]):
            goes.setdefault(m[1], set()).update(NAME.findall(m[2]))
            continue
        if ANY_LABEL.match(line):
            run = 0
        if m := LABEL.match(line):
            if not LEAVES.match(last):
                goes[current].add(m[1])
            current, last = m[1], ""
            goes[current] = set()
        code = re.sub(r"^(\s*[\w.$]+\s*:)+", "", line).split("#")[0].strip()
        if current and code and code[0] != ".":  # .align, .nocompress
            goes[current] |= goes_to(code)
            last = code
            if NEW_STACK[run].match(code):
                run += 1
            else:  # a li starts it again
                run = 1 if NEW_STACK[0].match(code) else 0
            # Its first and last lines move sp: the li, and the add only
            # after the other two.
            in_new_stack = run in (1, 3)
            if SP_MOVED.match(code) and not (
                re.match(f"{SP_KNOWN.pattern}|la ", code) or in_new_stack
            ):
                odd[current] = code
            if run == 3:
                run = 0
    return goes, odd


def check_assembly(text: str, asm: Iterable[Path], compiled: set[str]) -> None:
    """A BuildError if assembly that the compiled text calls is not what the
    budget takes it for (asm_leaf): if it can come to a compiled function; if
    its frames, with those of the assembly it calls, are more than the largest
    one, or go round in a ring; or if it moves the stack pointer in a way the
    walk does not count. Not seen: a call through a register in the assembly,
    or of an address handed across to it or from it."""
    texts = [p.read_text() for p in asm]
    goes, odd = read_assembly(texts)
    frames = {f: n for t in texts for f, n in functions(t)[0].items()}
    frames |= {f: 0 for f in goes.keys() - frames.keys()}  # an .equ's name
    calls = {f: to & {*goes, *compiled} for f, to in goes.items()}
    calls |= {f: set() for f in compiled}
    called = set().union(*(goes_to(line.split("#")[0]) for line in text.splitlines()))
    for f in sorted(called & set(goes)):
        below = reached([f], calls)
        if back := below & compiled:
            raise BuildError(
                f"{f}, assembly the compiled code calls, comes back to "
                f"{', '.join(sorted(back))}: the walk would not count it"
            )
        if g := min(below & set(odd), default=None):
            raise BuildError(
                f"{g} moves the stack pointer in a way the walk does not count: "
                f"{odd[g]}"
            )
        if ring := {g for g in below if frames[g] and g in reached(calls[g], calls)}:
            raise BuildError(
                f"{', '.join(sorted(ring))}, assembly with a frame, comes back to "
                "itself: the walk cannot bound it"
            )
        if (most := sum(frames[g] for g in below)) > asm_leaf(texts):
            raise BuildError(
                f"{f} and the assembly it calls may take {most} trytes of stack, "
                f"and the budget leaves room for one frame of {asm_leaf(texts)}"
            )


# Functions that call themselves, or each other in a ring, and how many times
# round they may go: each function of the ring has one of the names in its
# symbol.
Bounds = Mapping[tuple[str, ...], int]


def rounds(ring: frozenset[str], bounds: Bounds, who: str) -> int:
    """How many times round the ring may go; a BuildError if nobody said."""
    for names, times in bounds.items():
        if all(any(name in f for name in names) for f in ring):
            return times
    raise BuildError(f"{who} recurses without a bound: {', '.join(sorted(ring))}")


def reached(callees: Iterable[str], calls: Mapping[str, set[str]]) -> set[str]:
    """callees, and every function a call of one can come to."""
    found, look = set(), [*callees]
    while look:
        f = look.pop()
        if f not in found:
            found.add(f)
            look += calls[f]
    return found


def stack_depth(
    text: str, entries: Iterable[str], asm: Iterable[Path], bounds: Bounds, who: str
) -> tuple[int, list[str]]:
    """The most stack the compiled code can take from any of entries down,
    and the chain of calls that takes it: each function's frame (its first
    addi sp, sp, -N, and the largest after it, which makes room for a call's
    arguments), a jump to another function counted as a call, and a call
    through a pointer as a call to every function whose address the text
    writes as data or takes with `la`. Functions that call each other in a
    ring count all their frames as often as bounds says; any other recursion
    is a BuildError."""
    asm = list(asm)
    external = frozenset(name for path in asm for name in assembly_labels(path))
    frames, calls = functions(text, True, external)
    check_assembly(text, asm, set(frames))
    if lost := set(entries) - set(frames):
        raise BuildError(
            f"{', '.join(sorted(lost))}, an entry of {who}, is under no header "
            "the walk knows: it would count no frame and no call"
        )
    below = {f: reached(calls[f], calls) for f in reached(entries, calls)}

    @cache
    def deepest(ring: frozenset[str]) -> tuple[int, list[str]]:
        again = all(f in below[f] for f in ring)
        times = rounds(ring, bounds, who) if again else 1
        out = set().union(*(calls[f] for f in ring)) - ring
        depth, chain = max((deepest(ring_of(g)) for g in out), default=(0, []))
        return times * sum(frames[f] for f in ring) + depth, [*sorted(ring), *chain]

    def ring_of(f: str) -> frozenset[str]:
        return frozenset({f, *(g for g in below[f] if f in below[g])})

    return max(deepest(ring_of(f)) for f in entries)
