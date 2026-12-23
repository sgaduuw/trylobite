// The disk server: the block device's driver, as a process, built as a
// section of the kernel image (tools/server.py). Its entry is
// diskd_main, which servers/diskd/diskd.s calls. It drives source
// SRC_DISK (SYS_DRIVE), so the device's registers are mapped into it and
// its interrupts come to it as notices, and registers as "disk", protocol
// DISK_PROTOCOL, before it takes its first call.
//
// Who may call it: only a holder of its one descriptor, which DK_OPEN
// gives to its parent and to no other process. The parent is init, which
// lets only the file server inherit it (include/layout.s, docs/kernel.md
// The disk), so a program cannot read or write the disk under the file
// server's permissions, however it finds the server: a plain call, or
// DK_OPEN from another process, is E_PERM. A descriptor call cannot be
// forged (SYS_CALL refuses IO_ operations), which is what makes this the
// kernel's check rather than a convention.
//
// A disk call is a descriptor call (SYS_IOCALL) with IO_READ or IO_WRITE,
// the block as x and the centre of a page-sized buffer as y
// (include/layout.s), which reach the server as a1 to a4: the operation,
// the handle, the block and the buffer. The disk moves one block at a
// time, through the server's block window 0: a write copies the caller's
// buffer in, then gives the disk the command; a read gives the command,
// then copies the block out. The server arms the disk's interrupt after
// each command and goes back to receive, so it takes calls while the disk
// works; each waits in the queue (queue.tst), and the next is started
// when the one in flight is done. The disk is idle only when none waits.

mod queue;
mod sys;

use queue::Call;
use queue::Queue;
use layout::BLOCK_FAILED;
use layout::BLOCK_READ;
use layout::BLOCK_T0;
use layout::BLOCK_WRITE;
use layout::DISK_ACK;
use layout::DISK_BLOCK;
use layout::DISK_BLOCKS;
use layout::DISK_COMMAND;
use layout::DISK_HANDLE;
use layout::DISK_LIST;
use layout::DISK_PROTOCOL;
use layout::DISK_STATUS;
use layout::DK_OPEN;
use layout::E_BADF;
use layout::E_FAULT;
use layout::E_INVAL;
use layout::E_IO;
use layout::E_NOBLOCK;
use layout::E_PERM;
use layout::FROM_KERNEL;
use layout::IO_READ;
use layout::IO_WRITE;
use layout::NOTE_ENDED;
use layout::NOTE_IRQ;
use layout::PAGE;
use layout::PI_PARENT;
use layout::V_BLOCK;

// The disk's list of where blocks go, which it reads by DMA: one word,
// the physical page of window 0. Every command moves one block (COUNT, 1
// at reset), so once it is told, only BLOCK and COMMAND change.
static mut LIST: Word = 0;

struct Server {
    parent: Word, // the process DK_OPEN serves: init
    queue: Queue,
    // The command in flight.
    busy: bool, // there is one
    who: Word, // whose it is
    gone: bool, // that process has ended since, and it is nobody's
    op: Word,
    buffer: Word,
}

pub fn diskd_main() {
    sys::set_name("diskd\0"); // for ps: a program of the image has no argv[0]
    match set_up() {
        Ok(parent) => serve(parent),
        Err(why) => sys::exit(why),
    }
}

// The answer of a system call, a failure if it is negative.
fn tried(answer: Word) -> Result[Word, Word] {
    if answer < 0 { Err(answer) } else { Ok(answer) }
}

// Drive the disk, tell it where blocks go, and register: the parent, or
// why it cannot serve.
fn set_up() -> Result[Word, Word] {
    tried(sys::drive())?;
    tried(sys::window())?;
    // The parent, read into the window before any block is.
    let failed = sys::procinfo(sys::getpid(), V_BLOCK);
    if failed != 0 {
        return Err(failed);
    }
    // SAFETY: the kernel has just written the record there, a word at
    // PI_PARENT among it.
    let parent = unsafe { *((V_BLOCK + PI_PARENT) as *const Word) };
    let window = tried(sys::physical(V_BLOCK))?;
    // SAFETY: one thread, and the disk reads LIST only for a command.
    let list = unsafe {
        LIST = window / PAGE; // the window's centre: its page number
        builtin::addr(LIST) as Word
    };
    sys::set_register(DISK_LIST, tried(sys::physical(list))?);
    tried(sys::register_as("disk\0", DISK_PROTOCOL))?;
    Ok(parent)
}

fn serve(parent: Word) {
    let mut server = Server {
        parent: parent,
        queue: Queue::new(),
        busy: false,
        who: 0,
        gone: false,
        op: 0,
        buffer: 0,
    };
    let mut words: [Word; 5] = [0; 5];
    loop {
        let sender = sys::receive(inout words);
        let op = words[0];
        if sender == FROM_KERNEL {
            server.notice(op, words[1]);
        } else if op < 0 {
            // A descriptor call: the handle, the block and the buffer.
            let call = Call { op: op, block: words[2], buffer: words[3] };
            server.disk_call(sender, words[1], call);
        } else if words[4] == server.parent && op == DK_OPEN {
            sys::reply(sender, sys::give(sender, DISK_HANDLE));
        } else {
            sys::reply(sender, E_PERM);
        }
    }
}

// What is wrong with a call on `handle`, 0 if nothing is.
fn refused(handle: Word, call: Call) -> Word {
    if call.op != IO_READ && call.op != IO_WRITE {
        E_INVAL
    } else if handle != DISK_HANDLE {
        E_BADF
    } else if call.block < 0 || call.block >= sys::register(DISK_BLOCKS) {
        E_NOBLOCK // past the end, or no disk at all
    } else {
        0
    }
}

impl Server {
    // Process `who`'s call: refused, started, or kept until the disk is
    // free.
    fn disk_call(inout self, who: Word, handle: Word, call: Call) {
        let why = refused(handle, call);
        if why != 0 {
            sys::reply(who, why);
        } else if self.busy {
            self.queue.put(who, call);
        } else {
            self.queue.started(who);
            self.start(who, call);
        }
    }

    // Any notice but these two is not for the disk server. Taken for
    // NOTE_ENDED, one naming a live process would drop its call, and the
    // caller would wait for ever (docs/kernel.md, Messages for servers).
    fn notice(inout self, what: Word, who: Word) {
        if what == NOTE_IRQ {
            self.finish();
        } else if what == NOTE_ENDED {
            self.queue.forget(who); // its waiting call failed with it
            if self.busy && who == self.who {
                self.gone = true; // and the number may come back
            }
        }
    }

    // The command in flight has finished. Tell its caller how it went,
    // copying a block it read out to it, then start the next.
    fn finish(inout self) {
        if !self.busy {
            return; // nothing was asked of it
        }
        let status = sys::register(DISK_STATUS);
        sys::set_register(DISK_ACK, 0);
        self.busy = false;
        if !self.gone {
            let mut answer = 0;
            if status == BLOCK_FAILED {
                answer = E_IO;
            } else if self.op == IO_READ
                && sys::copy_out(self.who, V_BLOCK + BLOCK_T0, self.buffer + BLOCK_T0, PAGE) != 0
            {
                answer = E_FAULT;
            }
            sys::reply(self.who, answer);
        }
        // A call that cannot be started is answered: try the next.
        while !self.busy {
            match self.queue.next() {
                Some((who, call)) => self.start(who, call),
                None => return,
            }
        }
    }

    // Give the disk process `who`'s call. A write first copies the
    // caller's buffer in; one that cannot be has nothing to write, and is
    // answered here, with the disk still idle.
    fn start(inout self, who: Word, call: Call) {
        let mut command = BLOCK_READ;
        if call.op == IO_WRITE {
            command = BLOCK_WRITE;
            if sys::copy_in(who, call.buffer + BLOCK_T0, V_BLOCK + BLOCK_T0, PAGE) != 0 {
                sys::reply(who, E_FAULT);
                return;
            }
        }
        self.busy = true;
        self.who = who;
        self.gone = false;
        self.op = call.op;
        self.buffer = call.buffer;
        sys::set_register(DISK_BLOCK, call.block);
        sys::set_register(DISK_COMMAND, command);
        // After the command: the interrupt is level-triggered, so one that
        // came first is not lost.
        sys::arm();
    }
}
