# 2026-11-29 · Removing the per-checkout Rust directories

The directories `work_dir` names (the programs', the kernel's, the file
server's, a slot each for test workers and prebuild processes) are about
1.9 GB for a checkout and are never removed. `make clean-rust`
(`tools/clean-rust`, over `toolchain.checkout_dirs`) removes every one
of this checkout's and no one else's, and AGENTS.md says to run it
before removing a worktree. The older directories without a digest in
the name are unused and can be deleted by hand; nothing here deletes
them.
