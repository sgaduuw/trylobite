// Calls between processes (docs/kernel.md, Names): asking sbin/ntpd for its
// report, and being a server.

use layout::FROM_KERNEL;
use layout::ALARM_NOTICE;
use layout::NTP_PROTOCOL;
use layout::NTP_STATUS;
use layout::SYS_ALARM;
use layout::SYS_CALL;
use layout::SYS_COPYOUT;
use layout::SYS_RECEIVE;
use layout::SYS_REGISTER;
use layout::SYS_REPLY;
use sys::halves;
use sys::server;
use sys::tst_sys;
use sys::tst_sys2;

// Have sbin/ntpd write its state into `buf`, which is not empty: how much of
// `buf` that is. E_NOPROC if it is not there. There is no such function for
// any server and operation, as what those write, and where, only they say.
pub fn ntp_status(inout buf: [Tryte]) -> Result[Word, Word] {
    let pid = server("ntp\0", NTP_PROTOCOL)?;
    let most = buf.len();
    // SAFETY: NTP_STATUS writes at most that many trytes from buf's first,
    // and buf is this call's alone.
    let got = unsafe {
        tst_sys(SYS_CALL, pid, NTP_STATUS, builtin::addr_mut(buf[0]) as Word, most, 0)
    };
    if got < 0 { Err(got) } else { Ok(got.min(most)) }
}

// Take `name`, a string ended by a 0, for a server of protocol `version`:
// this process, to which clients' calls then come.
pub fn register(name: [Tryte], version: Word) -> Result[(), Word] {
    // SAFETY: the kernel reads the string, which the borrow keeps in place.
    let got = unsafe { tst_sys(SYS_REGISTER, builtin::addr(name[0]) as Word, version, 0, 0, 0) };
    if got < 0 { Err(got) } else { Ok(()) }
}

// What came: a call, of the process to answer and the first three of its
// words, the operation and two arguments; or a notice of the kernel's, a
// NOTE_ number.
pub enum Received { Call(Word, [Word; 3]), Notice(Word) }

// Wait for the next call or notice.
pub fn receive() -> Received {
    let mut words: [Word; 3] = [0; 3];
    // SAFETY: the call takes nothing, and the rest of its answer goes to all
    // words of words, which is this call's alone.
    let who = unsafe { tst_sys2(SYS_RECEIVE, 0, 0, 0, builtin::addr_mut(words[0]) as Word) };
    if who == FROM_KERNEL { Received::Notice(words[0]) } else { Received::Call(who, words) }
}

// Answer the call of process `who`. One that has gone needs none, so its
// error is dropped.
pub fn reply(who: Word, answer: Word) {
    // SAFETY: the call names no memory.
    unsafe { tst_sys(SYS_REPLY, who, answer, 0, 0, 0) };
}

// Answer the call of process `who` for a report: write as much of `text`,
// which is not empty, as fits the `size` trytes at `at` in its memory. The
// answer is how much, or why it could not.
pub fn reply_text(who: Word, text: [Tryte], at: Word, size: Word) {
    let n = size.max(0).min(text.len());
    // SAFETY: the kernel reads n trytes of text, which has them and which the
    // borrow keeps in place, and checks the other process's side.
    let got = unsafe { tst_sys(SYS_COPYOUT, who, builtin::addr(text[0]) as Word, at, n, 0) };
    reply(who, if got < 0 { got } else { n });
}

// Have `receive` give a NOTE_ALARM notice once the machine's clock reaches
// `until` (time::ticks), in place of any alarm set before.
pub fn alarm_until(until: DWord) {
    let (low, high) = halves(until);
    // SAFETY: the call names no memory.
    unsafe { tst_sys(SYS_ALARM, low, high, ALARM_NOTICE, 0, 0) };
}
