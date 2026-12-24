# 2026-12-09 · One system-call layer, stage 2: trystd (#241)

trystd's word calls take the same road as fsd's
(`docs/superpowers/plans/2026-12-09-trysys.md`, stage 2):

- **Programs carry `lib/rust-sys.s`.** `lib/rust-start.s` includes it,
  and its `abort` replaces the start code's. Each thread's words at
  `tp` grow from three to six: `rt$more` for the first, the block
  `thread::spawn` gives each other. The old `sys` keeps a1 to a3 in
  the first three until #223 retires it with the i32 forms.
- **`call_w` is `trysys::call`.** A call's number and arguments reach
  the kernel whole, so `call_w` no longer refuses one past an i32 with
  `E_INVAL`: the kernel or server answers for it. A seek to 2^31 works;
  a descriptor past an i32 is `E_BADF`; a call number past an i32 is
  `E_NOCALL`. `sysw` and its split of the
  result into limbs went. `receive_w` and `reply_w` stay on `call_w`:
  nothing outside trystd calls them, so trysys's `receive` and `reply`
  wait for ipd (stage 3). No call pairs the old `more` with `call_w`, nor
  `more_w` with an old call: the two layouts at `tp` overlap.
- **Ids stay at i32 until #223.** Whole words let root set an id past
  an i32, but trystd's readers cut a word to 32 bits (`word_at`), so a
  uid of 2^32 would read back as root's 0 (passwd, su and login check
  `getuid` or `geteuid` for root). `setresuid_w`, `setresgid_w`, `chown_w` and
  `setgroups_w` refuse an id outside 0 to i32::MAX with `E_INVAL`
  (`users::check_id`; `KEEP_ID` still keeps one); `setgroups_w`, which
  took groups whole since #221, checks each before the call. #223 widens
  ids together with the readers (Eelco's decision). *Done in #223's ids
  PR (2026-12-12): trystd reads and sets ids whole, and the refusal is
  gone.*
- **A signal handler calls on words of its own.** The words hold the
  call a signal cut short, for `syscall` to make again; a handler's own
  call wrote over them, so a recv came back as the handler's last call
  and lost its message. trystd's entry now calls `signal_words` (start
  code), which points `tp` six words below `sp` and jumps to the Rust
  `run`; sigreturn restores `tp` with every other register. Passing
  `run` from Rust keeps it in the translation, which keeps only what
  `main` reaches. `tests/rsig.rs`'s `call` mode is the check; Granny's
  assembly test stays a strict xfail, showing why the entry must.
- **Numbers** against 8560644: `make benchmark` 191,909,337 to
  191,748,805 steps (-0.08%); programs 40 to 64 trytes larger, none
  changed page (ssh 160 spare, from 224); fsd and ipd unchanged.
