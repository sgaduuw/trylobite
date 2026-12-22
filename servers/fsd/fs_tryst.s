# What the Tryst file server (tryst/fsd, built into fsd-tryst.s by
# tools/server.py --tryst) takes of its host: the section is code and
# data with no start code, and calls tryst_panic where a Tryst panic or a
# failed check stops it (detrytus docs/tryst.md, section 28). The
# Rust server has its own, abort, in lib/rust-sys.s. Included by
# fsd-impl.s only when FSD_IMPL is tryst, so the Rust build has none of
# it.
#
# tryst_panic(message, length): ends the server as a Rust panic does,
# with the same exit code, which init reads as a fault to start it
# again. The message has nowhere to go: the server has no console.
# Takes no stack.

        .compress

tryst_panic:
        li    a1, RUST_PANIC
        li    a0, SYS_EXIT
        sys

        .nocompress
