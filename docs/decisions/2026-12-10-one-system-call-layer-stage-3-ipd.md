# 2026-12-10 · One system-call layer, stage 3: ipd (#241)

ipd takes the road fsd and trystd took
(`docs/superpowers/plans/2026-12-09-trysys.md`, stage 3), which closes
#241:

- **Seven stubs went from `servers/ipd/ipd.s`**: `ip_sys`, `ip_more`,
  `ip_receive`, `ip_reply`, `ip_alarm`, `ip_exit` and `ip$abort`.
  `ip_main` points `tp` at six words; `receive`, `reply` and `alarm`,
  which went through memory to carry whole words, are plain calls.
- **No `trysys::receive` or `reply`, for good.** ipd's own wrappers
  each make one `call`, as trystd's `receive_w` and `reply_w` do, so a
  trysys wrapper would only pass through (the step 1 Ponytail cut).
  This replaces the design comment on #241 and stage 2's "wait for
  ipd": trysys has `call`, `more`, `exit` and `abort`, and no more.
- **A panic exits with `RUST_PANIC` (101)**, the shared `abort`, not
  `E_IO`, as fsd's does.
- **The address guards went.** `copyin` and `copyout` refused an
  address past an i32 themselves, since the stub cut it: cut, 2^32 past
  a good buffer is that buffer, and a write from there read it
  (`tests/test_ip.py`, seen with the guard gone and the old stub). The
  kernel now gets the address whole and refuses it, `E_FAULT`.
- **Every server has trysys**, so `tools/server.py` puts the entry
  ahead of each translation without asking.
- **Numbers** against b0a9e3d: `make benchmark` 191,748,805 to
  191,528,663 steps (-0.11%); ipd 22,344 to 22,248 trytes (7,276 spare
  under its two pages); fsd and every program unchanged; ipd's `sys.rs`
  lowers the subset baseline (int-binary 79 to 62, unsafe-no-safety 18
  to 11).
