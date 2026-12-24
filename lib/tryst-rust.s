# What Rust linked into a Tryst program calls and the program has not:
# the memory routines and abort. No system calls, whose words at tp a
# Tryst program does not set up (lib/rust-sys.s). tools/fs.py adds this
# with the Rust (TRYST_RUST).

        .include "rust-mem.s"

# abort(): what a panic does, and LLVM's abort.
abort:  li    a1, RUST_PANIC
        li    a0, SYS_EXIT
        sys
