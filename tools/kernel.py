#!/usr/bin/env python3
"""Build the compiled parts of the kernel (docs/kernel.md, "Rust in the
kernel" and "Tryst in the kernel").

    tools/kernel.py [-o FILE]    kernel/trykern.s, from kernel/rust/trykern
    tools/kernel.py --tryst [--checks] [-o FILE]
                                 kernel/kernel-tryst.s, from tryst/kernel

cargo builds the crate and core for detrytus's Rust target, and `detrytus
ll` (with $DETRYTUS, or detrytus on the PATH) translates their LLVM IR
into assembly that include/kernel.s includes: its code in the kernel's
section, its data in the kernel's data section, its pointers signed so
that it reaches the kernel's addresses below 0, and only the functions
named rk_* and what they call (detrytus docs/rust.md). Building needs a
Rust toolchain with rust-src and the riscv32imac-unknown-none-elf target.

--tryst builds the kernel's Tryst section, its names under `k$`
(tools/build.py), with its debug asserts if --checks, and then checks the
kernel's stack: the build fails if a chain of calls through both parts, as
the Tryst calls the Rust, could take more than the stack has (check_stack). So
kernel/trykern.s must be built first.
"""

from __future__ import annotations

import argparse
import re
import shutil
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from tools import stack, toolchain
from tools.build import BuildError, detrytus, run, section

ROOT = Path(__file__).resolve().parent.parent
CRATE = ROOT / "kernel" / "rust" / "trykern"
OUT = ROOT / "kernel" / "trykern.s"
RUST_TARGET = "riscv32imac-unknown-none-elf"
SECTIONS = "kernel,kdata"  # include/kernel.s and kernel/data.s place them
# What build-std builds beside core, which the kernel does not take.
TOOLCHAIN_CRATES = ("compiler_builtins", "rustc_std_workspace_core")

TRYST = Path("tryst/kernel/lib.tst")
LAYOUT = Path("tryst/tryfs/layout.tst")  # include/layout.s's numbers
TRYST_OUT = ROOT / "kernel" / "kernel-tryst.s"
# The kernel's assembly: what calls the compiled code, and what it calls.
ASSEMBLY = sorted({*(ROOT / "kernel").glob("*.s")} - {OUT, TRYST_OUT})
# A signal that stops a process sends its parent SIGCHLD, which stops
# nobody: post is entered twice at most (signal.tst, jobs.tst).
BOUNDS: stack.Bounds = {("k$signal.post", "k$signal.stop", "k$jobs.stopped"): 2}


def work_dir() -> Path:
    """This checkout's directory for the crate's cargo target."""
    return toolchain.work_dir("kernel", root=ROOT)


def rust_ir() -> list[Path]:
    """The LLVM IR of the crate and of core, the crate's first."""
    cargo = shutil.which("cargo")
    if cargo is None:
        raise BuildError("no cargo to build the kernel's Rust with")
    env, target = toolchain.cargo_env(CRATE, work_dir())
    args = ["--release", "--target", RUST_TARGET]
    # Cleaned first, so its IR is written afresh: a build cargo thinks is
    # up to date writes none.
    run([cargo, "clean", "--quiet", "-p", "trykern", *args], cwd=CRATE, env=env)
    started = time.time() - 1  # file times may be coarse
    messages = run(
        [cargo, "build", "--quiet", "-Zbuild-std=core", "--message-format=json", *args],
        cwd=CRATE,
        env=env,
    )
    release = target / RUST_TARGET / "release"
    return pick_ir(release, messages, started)


def pick_ir(release: Path, messages: str, started: float) -> list[Path]:
    """The IR to translate, from what cargo left in release: trykern's,
    core's, then the crates trykern depends on (Cargo.lock: chacha20 and
    sha2, and theirs). Each crate's of the hash cargo's messages name for
    this build, never the newest of its name: another rustc of the same
    release (Homebrew's and rustup's) hashes core differently, and when
    ours is up to date it writes no IR, so theirs can be newer (#198).
    trykern, a staticlib, has no hash in the messages: its IR is the one
    written since `started` (it was cleaned first)."""
    hashes = toolchain.crate_hashes(messages)
    crate = toolchain.find_ir(release, "trykern", hashes, started)
    core = toolchain.find_ir(release, "core", hashes, started)
    if crate is None or core is None:
        raise BuildError(f"cargo left no LLVM IR for trykern in {release}")
    skip = {"trykern", "core", *TOOLCHAIN_CRATES}
    found = (toolchain.find_ir(release, c, hashes) for c in set(hashes) - skip)
    return [crate, core, *sorted(filter(None, found))]


def roots(ir: Path) -> list[str]:
    """The functions the Tryst calls: every rk_* the crate defines."""
    return sorted(set(re.findall(r"^define [^@]*@(rk_\w+)\(", ir.read_text(), re.M)))


def build(out: Path = OUT) -> Path:
    binary = detrytus()
    with toolchain.locked(work_dir()):
        ir = rust_ir()
        names = roots(ir[0])
        if not names:
            raise BuildError("trykern defines no rk_* function")
        command = [binary, "ll", "--signed-pointers", "--no-binary-float"]
        command += ["--sections", SECTIONS]
        for name in names:
            command += ["--root", name]
        run([*command, *map(str, ir), "-o", str(out)])
    return out


def entries(text: str) -> list[str]:
    """The compiled functions the kernel's assembly names."""
    code = "\n".join(
        line.split("#")[0] for p in ASSEMBLY for line in p.read_text().splitlines()
    )
    return sorted(
        stack.function_labels(text, by_header=True) & set(stack.NAME.findall(code))
    )


def stack_budget() -> int:
    """The trytes of stack the compiled code has. Each hart's stack is
    KSTACK_ROOM trytes, below the next one's (kernel/data.s), and a word is
    centred on its address, so the lowest one takes a tryte more. Of that, the
    assembly's largest frame twice: once above the compiled code, as log_init
    calls it from one, and once below."""
    data = (ROOT / "kernel" / "data.s").read_text()
    room = int(re.search(r"\.equ\s+KSTACK_ROOM, (\d+)", data)[1])
    return room - 1 - 2 * stack.asm_leaf([p.read_text() for p in ASSEMBLY])


def check_stack(text: str) -> int:
    """The deepest chain of calls in the kernel's compiled code, Rust and
    Tryst as one text, in trytes; a BuildError naming it if it could take
    more stack than there is."""
    depth, chain = stack.stack_depth(
        text, entries(text), ASSEMBLY, BOUNDS, "the kernel"
    )
    if depth > stack_budget():
        raise BuildError(
            f"the kernel may take {depth} trytes of stack, more than "
            f"{stack_budget()}: {' -> '.join(chain)}"
        )
    return depth


def tryst_section(checks: bool = False, **kwargs) -> str:
    """The kernel's Tryst section's text (kwargs as tools/build.py's
    section takes them). The assembly's own checks (kernel/lock.s) go with
    the Tryst's debug asserts: the assembler has no conditional assembly,
    so kernel/checks.s picks a routine's checked entry or the one past its
    checks by KCHECKS, which this defines."""
    text = section(TRYST, "k$", {"layout": LAYOUT}, checks=checks, **kwargs)
    return f"{text}\n        .equ  KCHECKS, {int(checks)}\n"


def build_tryst(out: Path = TRYST_OUT, checks: bool = False, rust: Path = OUT) -> Path:
    """The kernel's Tryst section, written to out, the stack checked with
    the Rust part's."""
    if not rust.exists():
        raise BuildError(f"{rust} is not built: build the Rust part first")
    text = tryst_section(checks)
    check_stack(f"{rust.read_text()}\n{text}")
    out.write_text(text)
    return out


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--tryst", action="store_true", help="the Tryst section")
    parser.add_argument("--checks", action="store_true", help="with its debug asserts")
    parser.add_argument("-o", type=Path, help="where (default: in kernel/)")
    args = parser.parse_args()
    try:
        if args.tryst:
            build_tryst(args.o or TRYST_OUT, args.checks)
        else:
            build(args.o or OUT)
    except BuildError as e:
        print(f"tools/kernel.py: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
