// The network server: the network device's driver, as a process, built as
// a section of the kernel image (tools/server.py). Its entry is
// netd_main, which servers/netd/netd.s calls. It drives source SRC_NET
// (SYS_DRIVE), so the device's registers are mapped into it and its
// interrupts come to it as notices, and registers as "net", protocol
// NET_PROTOCOL, before it takes its first call.
//
// Who may call it: anyone may ask its address (NT_ADDRESS), but frames go
// only to a holder of its one descriptor, which NT_OPEN gives to its
// parent and to no other process. The parent is init, which lets only the
// IP server inherit it (include/layout.s, docs/kernel.md The network), so
// a program cannot send frames under the IP server's name or read its
// traffic, however it finds the server: any other plain call, and NT_OPEN
// from another process, is E_PERM. A descriptor call cannot be forged
// (SYS_CALL refuses IO_ operations), which is what makes this the
// kernel's check rather than a convention.
//
// Frames move by descriptor calls (SYS_IOCALL): IO_WRITE sends, IO_READ
// receives and IO_LISTEN listens (include/layout.s), which reach the
// server as a1 to a4: the operation, the handle, then the frame or buffer
// and its length. Frames pass through two block windows of the server's:
// window 0 holds the frame being sent and window 1 the receive buffer the
// device fills, each told to the device once, by physical address. Only
// the server's windows are ever given to the device, so a client that
// ends cannot have its freed page written.
//
// Sending: a send waits in a queue (queue.tst), and the next is started
// when the device is free: its frame is copied into window 0 and the
// device takes it at once, failing it there if it is no frame; otherwise
// the caller is answered when the device has finished sending
// (flight.tst).
//
// Receiving: window 1 is given to the device whenever it holds no frame
// for a reader, and the device keeps up to nine more while it is full. A
// receive waits in a queue of its own until a frame is there; a frame
// that arrives while nobody reads waits in window 1 (arrival.tst).
//
// Listening: a network stack cannot wait in a receive and take calls at
// once, so it calls IO_LISTEN instead, and the server notifies it
// (SYS_NOTIFY) once for each frame that waits with nobody reading; its
// receive then takes the frame at once.
//
// The server arms the device's interrupt only while it waits on the
// device for somebody: a send in flight, or a reader or listener with no
// frame to give. An armed device keeps the machine on only while some
// process waits on something, so a listener alone does not.

mod arrival;
mod flight;
mod queue;
mod sys;

use arrival::Arrival;
use flight::Flight;
use queue::Call;
use queue::Queue;
use layout::BLOCK_T0;
use layout::E_BADF;
use layout::E_FAULT;
use layout::E_INVAL;
use layout::E_IO;
use layout::E_PERM;
use layout::FRAME_MAX;
use layout::FRAME_MIN;
use layout::FROM_KERNEL;
use layout::IO_LISTEN;
use layout::IO_READ;
use layout::IO_WRITE;
use layout::NET_BUSY;
use layout::NET_FAILED;
use layout::NET_HANDLE;
use layout::NET_LINK;
use layout::NET_MAC_HI;
use layout::NET_MAC_LO;
use layout::NET_PROTOCOL;
use layout::NET_RECEIVE;
use layout::NET_RX_ACK;
use layout::NET_RX_ADDR;
use layout::NET_RX_COMMAND;
use layout::NET_RX_LEN;
use layout::NET_RX_SIZE;
use layout::NET_RX_STATUS;
use layout::NET_SEND;
use layout::NET_TX_ACK;
use layout::NET_TX_ADDR;
use layout::NET_TX_COMMAND;
use layout::NET_TX_LEN;
use layout::NET_TX_STATUS;
use layout::NOTE_ENDED;
use layout::NOTE_IRQ;
use layout::NT_ADDRESS;
use layout::NT_OPEN;
use layout::PAGE;
use layout::PI_PARENT;
use layout::V_BLOCK;

// The first tryte of window 0, the frame being sent, and of window 1, the
// receive buffer.
const TX_FRAME: Word = V_BLOCK + BLOCK_T0;
const RX_FRAME: Word = V_BLOCK + PAGE + BLOCK_T0;

struct Server {
    parent: Word, // the process NT_OPEN serves: init
    sends: Queue,
    reads: Queue,
    flight: Flight,
    arrival: Arrival,
}

pub fn netd_main() {
    trysrv::set_name("netd\0"); // for ps: a program of the image has no argv[0]
    match set_up() {
        Ok(parent) => serve(parent),
        Err(why) => trysrv::exit(why),
    }
}

// The answer of a system call, a failure if it is negative.
fn tried(answer: Word) -> Result[Word, Word] {
    if answer < 0 { Err(answer) } else { Ok(answer) }
}

// Make window `k`: the physical address of its first tryte.
fn window(k: Word) -> Result[Word, Word] {
    tried(sys::window(k))?;
    Ok(tried(trysrv::physical(V_BLOCK + PAGE * k))? + BLOCK_T0)
}

// Drive the device, tell it where frames go, and register: the parent, or
// why it cannot serve.
fn set_up() -> Result[Word, Word] {
    tried(sys::drive())?;
    sys::set_register(NET_TX_ADDR, window(0)?);
    sys::set_register(NET_RX_ADDR, window(1)?);
    sys::set_register(NET_RX_SIZE, FRAME_MAX);
    sys::command(NET_RX_COMMAND, NET_RECEIVE);
    // The parent, read into window 0 before any frame is sent: from the
    // centre of its middle word, and a record is well under half a page.
    let failed = trysrv::procinfo(trysrv::getpid(), V_BLOCK);
    if failed != 0 {
        return Err(failed);
    }
    // SAFETY: the kernel has just written the record there, a word at
    // PI_PARENT among it.
    let parent = unsafe { *((V_BLOCK + PI_PARENT) as *const Word) };
    tried(trysrv::register_as("net\0", NET_PROTOCOL))?;
    Ok(parent)
}

fn serve(parent: Word) {
    let mut server = Server {
        parent: parent,
        sends: Queue::new(),
        reads: Queue::new(),
        flight: Flight::none(),
        arrival: Arrival::none(),
    };
    let mut words: [Word; 5] = [0; 5];
    loop {
        let sender = sys::receive(inout words);
        let op = words[0];
        if sender == FROM_KERNEL {
            server.notice(op, words[1]);
        } else if op < 0 {
            // A descriptor call: the handle, the frame or buffer, and its
            // length.
            let call = Call { length: words[3], buffer: words[2] };
            server.frame_call(sender, op, words[1], call);
        } else if op == NT_ADDRESS {
            trysrv::reply_with(sender, sys::register(NET_MAC_HI), sys::register(NET_MAC_LO));
        } else if words[4] == server.parent && op == NT_OPEN {
            trysrv::reply(sender, trysrv::give(sender, NET_HANDLE));
        } else {
            trysrv::reply(sender, E_PERM);
        }
    }
}

// What is wrong with a call on `handle`, 0 if nothing is. A receive must
// have room for any frame, so that none is too long to give.
fn refused(op: Word, handle: Word, length: Word) -> Word {
    if handle != NET_HANDLE {
        return E_BADF;
    }
    if op == IO_LISTEN {
        return 0;
    }
    let fits = if op == IO_WRITE {
        length >= FRAME_MIN && length <= FRAME_MAX
    } else {
        op == IO_READ && length >= FRAME_MAX
    };
    if !fits {
        E_INVAL
    } else if sys::register(NET_LINK) <= 0 {
        E_IO // nothing moves without a link
    } else {
        0
    }
}

impl Server {
    // Process `who`'s call: refused, or kept, and what can move moved.
    fn frame_call(inout self, who: Word, op: Word, handle: Word, call: Call) {
        let why = refused(op, handle, call.length);
        if why != 0 {
            trysrv::reply(who, why);
            return;
        }
        if op == IO_LISTEN {
            self.arrival.listen(who);
            trysrv::reply(who, 0);
        } else if op == IO_WRITE {
            self.sends.put(who, call);
        } else {
            self.reads.put(who, call);
        }
        self.poll();
    }

    // Any notice but these two is not for the network server.
    fn notice(inout self, what: Word, who: Word) {
        if what == NOTE_IRQ {
            self.poll();
        } else if what == NOTE_ENDED {
            // What it waited for goes with it.
            self.sends.forget(who);
            self.reads.forget(who);
            self.arrival.ended(who);
            self.flight.ended(who);
        }
    }

    // Move everything the device lets move: finish a send, start the
    // next, and give a frame that has come to a reader; then arm the
    // interrupt if somebody still waits on the device. It is
    // level-triggered, so one that came first is not lost.
    fn poll(inout self) {
        self.finish_send();
        self.start_sends();
        self.give_frames();
        let frame_wanted = !self.arrival.held
            && (self.arrival.has_listener() || !self.reads.is_empty());
        if self.flight.busy || frame_wanted {
            sys::arm();
        }
    }

    // The send in flight, if the device is done with it: tell its caller
    // how it went.
    fn finish_send(inout self) {
        if !self.flight.busy {
            return;
        }
        let status = sys::status(NET_TX_STATUS);
        if status == NET_BUSY {
            return;
        }
        sys::set_register(NET_TX_ACK, 0);
        self.flight.busy = false;
        if !self.flight.gone {
            trysrv::reply(self.flight.who, sent(status));
        }
    }

    // Give the device the next send that waits. One whose frame cannot be
    // copied in, or that the device refuses at once, is answered: try the
    // next.
    fn start_sends(inout self) {
        while !self.flight.busy {
            match self.sends.next() {
                Some((who, call)) => self.start_send(who, call),
                None => return,
            }
        }
    }

    fn start_send(inout self, who: Word, call: Call) {
        // Window 0, which no Tryst value is in: refused saw to it that the
        // length is at most FRAME_MAX, the window's room.
        if trysrv::copy_in(who, call.buffer, TX_FRAME, call.length) != 0 {
            trysrv::reply(who, E_FAULT);
            return;
        }
        sys::set_register(NET_TX_LEN, call.length);
        sys::command(NET_TX_COMMAND, NET_SEND);
        let status = sys::status(NET_TX_STATUS);
        if status == NET_BUSY {
            self.flight.begin(who);
        } else {
            sys::set_register(NET_TX_ACK, 0);
            trysrv::reply(who, sent(status));
        }
    }

    // Give the frames that have come to the readers that wait, one each,
    // and tell the listener of one that nobody reads.
    fn give_frames(inout self) {
        while self.arrival.held || self.take_frame() {
            match self.reads.next() {
                Some((who, call)) => self.give_frame(who, call.buffer),
                None => {
                    if let Some(listener) = self.arrival.to_tell() {
                        sys::notify(listener);
                    }
                    return;
                }
            }
        }
    }

    // Take the frame the device has put in window 1: whether there is one.
    fn take_frame(inout self) -> bool {
        loop {
            let status = sys::status(NET_RX_STATUS);
            if status == NET_BUSY {
                return false; // nothing yet
            }
            sys::set_register(NET_RX_ACK, 0);
            if status != NET_FAILED {
                self.arrival.held = true;
                return true;
            }
            self.free_window(); // cannot happen: window 1 is RAM
        }
    }

    // Give the frame in window 1 to process `who`, which has it once it is
    // copied out and answered. A copy that fails answers E_FAULT, and a
    // reply that fails (the reader has ended) finds nobody; either way the
    // frame stays for the next reader.
    fn give_frame(inout self, who: Word, buffer: Word) {
        let length = sys::register(NET_RX_LEN); // fits: refused saw to it
        if trysrv::copy_out(who, RX_FRAME, buffer, length) != 0 {
            trysrv::reply(who, E_FAULT);
            self.arrival.kept();
        } else if trysrv::reply(who, length) != 0 {
            self.arrival.kept();
        } else {
            self.free_window();
        }
    }

    // Window 1 to the device again.
    fn free_window(inout self) {
        self.arrival.given();
        sys::command(NET_RX_COMMAND, NET_RECEIVE);
    }
}

// The answer to a send the device finished with `status`.
fn sent(status: Word) -> Word {
    if status == NET_FAILED { E_IO } else { 0 }
}
