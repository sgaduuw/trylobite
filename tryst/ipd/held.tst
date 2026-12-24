// Held calls on connections: a stub until servers/ipd/src/held.rs is
// ported. lib.tst and frame.tst take nothing of it, so it declares
// nothing yet; tcp.tst's port is what reaches it.
//
// The port provides, from held.rs: enum Held (pub: Read, Write, Accept)
// with its dead; the function deadline (pub); struct Calls (pub) with
// Calls::new (as an `init` written in place, as udp.tst says of Udp),
// hold, forget and earliest (pub); and the functions serve and expire
// (pub), and answer, read, write and accept.
//
// The Rust's Calls held its table of NPROC Option<Held>s through a
// `&'static mut` into the heap, which Tryst cannot store: the table is a
// field of Calls, `[Option[Held]; NP]`, inside Tcp, inside the server's
// record in the heap (lib.tst).
//
// As every module here: what the Rust held as B32 is octets::u32::U32,
// a usize is a Word, and a function on the server takes `inout srv:
// Server`.
