// The send ring: the frames TCP sends, built by the server's thread and
// put on the wire by the sender thread (`send`), so that the server goes
// on serving while the network server sends one. The network server
// answers a send only when the device has sent the frame (tryst/netd), and
// the device sends one at a time, so a send waited for costs the server
// the device's whole time for it; this way it costs a slot.
//
// The ring is SLOTS frames, block windows 3 on (frame.tst), and a
// `Tx` record in the heap. Only these are shared between the two threads:
// the server's thread alone touches the `Server` record, every other
// window and every connection, and the sender only the slots the server's
// thread has queued and the `Tx`. One writer and one reader each way, so
// no lock: the server's thread alone moves `tail`, after the slot's frame
// and length are written, and the sender alone moves `head`, after the
// network server has answered for the frame, when its slot may be built
// in again. Every access to the record's atomic words is SeqCst, so that
// a thread that says it sleeps (`idle`, `full`) and then looks again
// cannot miss the other's move made before it looked (as Dekker's two
// flags); a slot's `len` is a plain word, published by the `tail` store
// after it, and `sender` is the server's thread's alone.
//
// How each sleeps. The sender, with nothing queued, sleeps in `receive`
// and the server's thread wakes it with a notice (`notify`): the kernel
// powers the machine off only once every thread left is asleep in
// `receive` (down.tst, idle), so a sender asleep anywhere else would keep
// it on. A notice sent before the sender receives waits for it, so the
// wake cannot be lost. The server's thread, with every slot queued, sleeps
// on `head` in a futex: the sender is then always in a send, which the
// network server answers, so it is never asleep for long, nor idle.
//
// Only TCP's frames come here: TCP looks at no send's result, since what
// is lost is sent again. ARP's, ICMP's and UDP's are sent from window 0 by
// the server's thread and waited for, as before (frame::send), so a ping
// still answers with the network server's failure. Those may leave before
// TCP frames queued earlier; nothing depends on the order between them.

use frame;
use frame::Frame;
use layout::E_INVAL;
use layout::FROM_KERNEL;
use layout::FUTEX_WAIT_WORD;
use layout::FUTEX_WAKE;
use layout::SYS_FUTEX;
use layout::SYS_NOTIFY;
use sys;

// The ring's frames, in windows 3 on, after the three of frame.tst: a page
// each. Two let the server's thread build one while the sender sends the
// other, which is the overlap the ring is for; more would let a burst of
// segments queue, for a page of memory each.
pub const SLOTS: Word = 2;

pub struct Tx {
    tail: AtomicWord, // frames queued, ever: the server's thread's to move
    head: AtomicWord, // frames sent, ever: the sender's to move
    idle: AtomicWord, // 1 while the sender may sleep in receive
    full: AtomicWord, // 1 while the server's thread may sleep on `head`
    len: [Word; SLOTS], // each slot's frame's length, written before `tail` passes it
    sender: Word, // the sender thread's number, which the server's thread notifies
}

// The ring's record, made new at `at`, the heap's room for a `Tx`, before
// the sender starts.
pub fn init(at: Word) -> *mut Tx {
    let tx = at as *mut Tx;
    // SAFETY: at is room for a Tx, the server's alone until the sender
    // starts, after this.
    unsafe {
        (*tx).tail = AtomicWord::new(0);
        (*tx).head = AtomicWord::new(0);
        (*tx).idle = AtomicWord::new(0);
        (*tx).full = AtomicWord::new(0);
        (*tx).len = [0; SLOTS];
        (*tx).sender = 0;
    }
    tx
}

// The sender has started as thread `tid`: the server's thread notifies it
// there. Before anything is queued, and only the server's thread reads it.
pub fn started(tx: *mut Tx, tid: Word) {
    // SAFETY: as init's; the sender never reads this word.
    unsafe { (*tx).sender = tid };
}

// The slot the server's thread builds its next frame in, once one is free:
// it sleeps while all SLOTS are queued. Only it moves `tail`, so the one
// it read stays.
pub fn next(tx: *mut Tx) -> Frame {
    // SAFETY: tx is the ring's record (init), which lives for ever.
    unsafe {
        let t = (*tx).tail.load(Order::SeqCst);
        loop {
            let h = (*tx).head.load(Order::SeqCst);
            if t - h < SLOTS {
                return Frame::slot(t % SLOTS);
            }
            (*tx).full.store(1, Order::SeqCst);
            if (*tx).head.load(Order::SeqCst) == h {
                futex(builtin::addr((*tx).head) as Word, FUTEX_WAIT_WORD, h);
            }
            (*tx).full.store(0, Order::SeqCst);
        }
    }
}

// Queue the frame next() gave, its first `n` octets, waking the sender if
// it sleeps.
pub fn put(tx: *mut Tx, n: Word) {
    // SAFETY: as next's; the slot at tail is the server's thread's until
    // tail passes it, so nobody reads its length yet.
    unsafe {
        let t = (*tx).tail.load(Order::SeqCst);
        (*tx).len[t % SLOTS] = n;
        (*tx).tail.store(t + 1, Order::SeqCst);
        if (*tx).idle.load(Order::SeqCst) == 1 {
            // SAFETY: names no memory; a thread of this process.
            let _ = unsafe { builtin::sys(SYS_NOTIFY, (*tx).sender) };
        }
    }
}

// The sender thread: put each queued frame on the wire, in order, for
// ever. It ends only with the server (exit, from the other thread).
pub fn send(tx: *mut Tx) {
    let mut h = 0;
    loop {
        // SAFETY: as next's; the slot at head is queued, so the server's
        // thread does not write it until head passes it.
        unsafe {
            if (*tx).tail.load(Order::SeqCst) == h {
                (*tx).idle.store(1, Order::SeqCst);
                if (*tx).tail.load(Order::SeqCst) == h {
                    sleep();
                }
                (*tx).idle.store(0, Order::SeqCst);
            } else {
                // What the send said is not looked at: TCP sends again what
                // is lost (the module's head).
                let _ = frame::write(Frame::slot(h % SLOTS), (*tx).len[h % SLOTS]);
                h += 1;
                (*tx).head.store(h, Order::SeqCst);
                if (*tx).full.load(Order::SeqCst) == 1 {
                    futex(builtin::addr((*tx).head) as Word, FUTEX_WAKE, 1);
                }
            }
        }
    }
}

// The sender's sleep: one receive, which the server's thread's notice
// ends. Anything else that comes is answered or passed over, and the
// sender looks at the ring again either way: a call (whoever names the
// thread's number may make one) is E_INVAL, as the server answers what it
// does not serve, and any other notice is not for it.
fn sleep() {
    let m = sys::receive();
    if m.who != FROM_KERNEL {
        sys::reply(m.who, [E_INVAL, 0, 0, 0]);
    }
}

// SYS_FUTEX on the ring's word at `at`. E_AGAIN, the word moved first, and
// a wake that finds nobody only mean another look, which every caller
// takes.
fn futex(at: Word, op: Word, value: Word) {
    // SAFETY: at is one of the record's words, aligned and the server's.
    let _ = unsafe { builtin::sys(SYS_FUTEX, at, op, value) };
}
