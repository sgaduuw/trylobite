# 2026-12-23 · The assembly servers go straight to Tryst

**Decision (owner).** `init`, `consd`, `piped`, `netd` and `diskd` are
ported from assembly to Tryst, with no Rust version between (#226). This
replaces the part of the language tiers (2026-12-06) that sent them to Rust
first.

**Why.** The Rust step was chosen when Tryst could not hold a server and
ipd's port had shown that Rust could. The file server is Tryst now, smaller
and faster than its Rust was, so a Rust port of these five would be about
2,200 lines written to be replaced.

**What does not change.** One server for each pull request, smallest first
(`diskd`, `netd`, `piped`, `consd`, `init`), and each keeps its protocol
exactly: the messages, the error answers and the signals, held by the tests
that cover it today. The IP server moves to Tryst from its Rust, once
Tryst has an octet layer to read its frames with (#371). What only
assembly can do in a server's start stays assembly, as in `servers/fsd`.
