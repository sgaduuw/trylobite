// Calls between processes (docs/kernel.md, Names): asking sbin/ntpd and
// sbin/svcd, and being a server.

use layout::FROM_KERNEL;
use layout::ALARM_NOTICE;
use layout::NTP_PROTOCOL;
use layout::NTP_STATUS;
use layout::SYS_ALARM;
use layout::SVC_PROTOCOL;
use layout::SVC_REREAD;
use layout::SVC_STATUS;
use layout::SYS_CALL;
use layout::SYS_COPYIN;
use layout::SYS_COPYOUT;
use layout::SYS_REGISTER;
use layout::SYS_REPLY;
use sys::halves;
use sys::server;
use sys::tst_sys;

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

// Have sbin/svcd write its services' state into `buf`, which is not empty: how
// much there is of it, more than `buf` holds if that has only the start.
// E_NOPROC if it is not there.
pub fn svc_status(inout buf: [Tryte]) -> Result[Word, Word] {
    let most = buf.len();
    // SAFETY: svcd writes at most that many trytes from buf's first, and buf is
    // this call's alone.
    svc(SVC_STATUS, unsafe { builtin::addr_mut(buf[0]) as Word }, most)
}

// Have it do `op`, SVC_START to SVC_RELOAD, to service `name`, which is not
// empty.
pub fn svc_change(op: Word, name: [Tryte]) -> Result[(), Word] {
    // SAFETY: svcd reads the trytes of name, which the borrow keeps in place.
    svc(op, unsafe { builtin::addr(name[0]) as Word }, name.len())?;
    Ok(())
}

// Have it read the service files again.
pub fn svc_reread() -> Result[(), Word] {
    svc(SVC_REREAD, 0, 0)?;
    Ok(())
}

fn svc(op: Word, at: Word, n: Word) -> Result[Word, Word] {
    let pid = server("svc\0", SVC_PROTOCOL)?;
    // SAFETY: the callers' promise above of the n trytes at `at`.
    let got = unsafe { tst_sys(SYS_CALL, pid, op, at, n, 0) };
    if got < 0 { Err(got) } else { Ok(got) }
}

// Take `name`, a string ended by a 0, for a server of protocol `version`:
// this process, to which clients' calls then come.
pub fn register(name: [Tryte], version: Word) -> Result[(), Word] {
    // SAFETY: the kernel reads the string, which the borrow keeps in place.
    let got = unsafe { tst_sys(SYS_REGISTER, builtin::addr(name[0]) as Word, version, 0, 0, 0) };
    if got < 0 { Err(got) } else { Ok(()) }
}

// What came: a call, of the process or thread to answer, the process that is
// (its own number, but for a thread), and its four words, the operation first;
// or a notice of the kernel's, a NOTE_ number and what it is about, such as
// the process that ended.
pub enum Received { Call(Word, Word, [Word; 4]), Notice(Word, Word) }

// lib/tryst-receive.s: whose call came, its words and then its process left in
// the five at `at`.
extern fn tst_receive(at: Word) -> Word;

// Wait for the next call or notice.
pub fn receive() -> Received {
    let mut got: [Word; 5] = [0; 5];
    // SAFETY: it writes all of got, which is this call's alone.
    let who = unsafe { tst_receive(builtin::addr_mut(got[0]) as Word) };
    if who == FROM_KERNEL {
        Received::Notice(got[0], got[1])
    } else {
        Received::Call(who, got[4], [got[0], got[1], got[2], got[3]])
    }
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
    reply(who, match copy_out(who, text[..n], at) { Ok(_) => n, Err(e) => e });
}

// Write `text` at `at` in the memory of process `who`, whose call this is.
pub fn copy_out(who: Word, text: [Tryte], at: Word) -> Result[(), Word] {
    if text.len() == 0 {
        return Ok(());
    }
    // SAFETY: the kernel reads the trytes of text, which the borrow keeps in
    // place, and checks the other process's side.
    let got = unsafe {
        tst_sys(SYS_COPYOUT, who, builtin::addr(text[0]) as Word, at, text.len(), 0)
    };
    if got < 0 { Err(got) } else { Ok(()) }
}

// Fill `buf`, which is not empty, from `at` in the memory of process `who`,
// whose call this is.
pub fn copy_in(who: Word, at: Word, inout buf: [Tryte]) -> Result[(), Word] {
    let n = buf.len();
    // SAFETY: the kernel writes n trytes from buf's first, and buf is this
    // call's alone; it checks the other process's side.
    let got = unsafe { tst_sys(SYS_COPYIN, who, at, builtin::addr_mut(buf[0]) as Word, n, 0) };
    if got < 0 { Err(got) } else { Ok(()) }
}

// The same for words, such as a call's table of them, `at` the address of the
// first.
pub fn copy_in_words(who: Word, at: Word, inout words: [Word]) -> Result[(), Word] {
    let n = words.len() * 3;
    // SAFETY: as in copy_in. A word's address is its middle tryte's, so on
    // both sides the trytes start one before it.
    let got = unsafe {
        tst_sys(SYS_COPYIN, who, at - 1, builtin::addr_mut(words[0]) as Word - 1, n, 0)
    };
    if got < 0 { Err(got) } else { Ok(()) }
}

// Have `receive` give a NOTE_ALARM notice once the machine's clock reaches
// `until` (time::ticks), in place of any alarm set before; NO_ALARM for none.
pub fn alarm_until(until: DWord) {
    let (low, high) = halves(until);
    // SAFETY: the call names no memory.
    unsafe { tst_sys(SYS_ALARM, low, high, ALARM_NOTICE, 0, 0) };
}
