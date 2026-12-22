// The file server in Tryst, built as a section of the kernel image
// (tools/server.py --tryst, FSD_IMPL=tryst) in place of servers/fsd's
// Rust. Its entry is fsd_main, which servers/fsd/fsd.s calls as it calls
// the Rust one's. A stub until the port is written: it stops at once, as
// a panic does, so a build that chooses it boots no file server.

pub fn fsd_main() {
    panic("the file server is not ported to Tryst yet");
}
