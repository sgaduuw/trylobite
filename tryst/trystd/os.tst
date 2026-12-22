// What the kernel reports about the machine, as crates/trystd's os has it.

use io::Out;
use layout::SI_RELEASE;
use layout::SYSINFO;
use layout::SYS_INFO;
use sys::tst_sys;

// Add the kernel's version, such as 0.1.0.
pub fn release(inout o: Out) {
    let mut info: [Word; SYSINFO / 3] = [0; SYSINFO / 3];
    // SAFETY: the kernel writes SYSINFO trytes, from the first of the word
    // at this address: all of info, which is this call's alone. It fails
    // only for a bad address.
    let at = unsafe { builtin::addr_mut(info[0]) as Word };
    unsafe { tst_sys(SYS_INFO, at, 0, 0, 0, 0) };
    // A string of at most RELEASE_MAX code points and its 0.
    o.arg(at + SI_RELEASE);
}
