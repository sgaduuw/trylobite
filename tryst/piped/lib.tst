// The pipe server: pipes, as a process, built as a section of the kernel
// image (tools/server.py). Its entry is piped_main, which
// servers/piped/piped.s calls. It registers as "pipe", protocol
// PIPE_PROTOCOL, before it takes its first call; clients find it by that
// name (SYS_LOOKUP).
//
// PP_PIPE gives the caller two descriptors: a pipe's read end and its
// write end. What is written on one is read from the other, in order,
// through a buffer of SIZE trytes here (pipe.tst). Both ends are handles
// of this server, pipe k's read end 2k and its write end 2k + 1, and reach
// it as descriptor calls, IO_READ and IO_WRITE, from whoever holds a copy:
// the shell starts each program of a pipeline with one end as its standard
// input or output.
//
// A read waits while the pipe is empty and a write end is still open, then
// gives what there is, up to n; once every write end has closed it gives
// 0, the end. A write waits until all n trytes have gone into the buffer,
// so a writer sees a partial count only when it cannot finish after some
// went in, which a reader may have had already: a copy from its buffer
// fails (E_FAULT if none of it went in), or every read end closes (E_PIPE
// if none went in: nobody would read it). The writer is sent SIGPIPE then,
// as Unix sends it; its next write is E_PIPE. The kernel says when the
// last descriptor for an end goes (NOTE_CLOSED); a pipe whose two ends are
// gone is free again. A caught signal to a caller whose call waits
// (NOTE_INTR) ends the call as it stands.
//
// A waiting call is held, unanswered (held.tst). After each one, and each
// end closing that leaves the other open, the server moves what it can for
// every held call, in process order, again until nothing moves.

mod held;
mod pipe;
mod sys;

use held::Call;
use held::Held;
use pipe::Pipe;
use pipe::SIZE;
use layout::E_BADF;
use layout::E_FAULT;
use layout::E_INTR;
use layout::E_INVAL;
use layout::E_NOSPC;
use layout::E_PIPE;
use layout::FROM_KERNEL;
use layout::IO_READ;
use layout::IO_WRITE;
use layout::NHANDLE;
use layout::NOTE_CLOSED;
use layout::NOTE_ENDED;
use layout::NOTE_INTR;
use layout::PIPE_PROTOCOL;
use layout::PP_PIPE;

const NPIPE: Word = NHANDLE / 2; // pipes, two handles each
const CHUNK: Word = 243; // trytes moved at a time

struct Server {
    // The pipes' buffers, SIZE trytes each, in the heap. No Tryst value is
    // in them: only the kernel's copies touch them.
    buffers: Word,
    pipes: [Pipe; NPIPE],
    held: Held,
}

pub fn piped_main() {
    trysrv::set_name("piped\0"); // for ps: a program of the image has no argv[0]
    match set_up() {
        Ok(buffers) => serve(buffers),
        Err(why) => trysrv::exit(why),
    }
}

// The answer of a system call, a failure if it is negative.
fn tried(answer: Word) -> Result[Word, Word] {
    if answer < 0 { Err(answer) } else { Ok(answer) }
}

// Make the buffers and register: where the buffers are, or why it cannot
// serve.
fn set_up() -> Result[Word, Word] {
    let buffers = trysrv::heap();
    tried(trysrv::grow(buffers + NPIPE * SIZE))?;
    tried(trysrv::register_as("pipe\0", PIPE_PROTOCOL))?;
    Ok(buffers)
}

fn serve(buffers: Word) {
    let mut server = Server {
        buffers: buffers,
        pipes: [Pipe::unused(); NPIPE],
        held: Held::new(),
    };
    let mut words: [Word; 5] = [0; 5];
    loop {
        let sender = sys::receive(inout words);
        let op = words[0];
        if sender == FROM_KERNEL {
            server.notice(op, words[1]);
        } else if op == IO_READ || op == IO_WRITE {
            server.end_call(sender, op == IO_WRITE, words[1], words[2], words[3]);
        } else if op == PP_PIPE {
            server.make_pipe(sender);
        } else {
            trysrv::reply(sender, E_INVAL);
        }
    }
}

fn is_write_end(handle: Word) -> bool {
    handle % 2 != 0
}

// What a write that ends early says: how much of it went in, which a reader
// may have had already, or `why` if none did.
fn done_or(done: Word, why: Word) -> Word {
    if done != 0 { done } else { why }
}

impl Server {
    // pipe(): a free pipe, its two ends given to process `who`. Both
    // descriptors are reserved before anything changes, so E_MFILE gives
    // nothing and takes no pipe: the reply frees what was reserved.
    fn make_pipe(inout self, who: Word) {
        let mut k = 0;
        while self.pipes[k].used {
            k += 1;
            if k == NPIPE {
                trysrv::reply(who, E_NOSPC);
                return;
            }
        }
        let read_end = sys::reserve(who);
        if read_end < 0 {
            trysrv::reply(who, read_end);
            return;
        }
        let write_end = sys::reserve(who);
        if write_end < 0 {
            trysrv::reply(who, write_end);
            return;
        }
        // A fill fails only once the caller's process has ended.
        let failed = sys::fill(who, read_end, 2 * k);
        if failed < 0 {
            trysrv::reply(who, failed); // nobody has either end
            return;
        }
        self.pipes[k] = Pipe::open();
        let failed = sys::fill(who, write_end, 2 * k + 1);
        if failed < 0 {
            // Nobody will write: the pipe goes once the read end closes
            // with the caller's process.
            self.pipes[k].close(true);
            trysrv::reply(who, failed);
            return;
        }
        sys::reply_with(who, read_end, write_end);
    }

    // Process `who`'s read or write on an end: refused, or held, and what
    // can move moved.
    fn end_call(inout self, who: Word, writes: bool, handle: Word, buffer: Word, length: Word) {
        if is_write_end(handle) != writes {
            trysrv::reply(who, E_BADF);
        } else if length < 0 {
            trysrv::reply(who, E_INVAL);
        } else if length == 0 {
            trysrv::reply(who, 0); // nothing asked: nothing to wait for
        } else {
            let pipe = handle / 2;
            self.held.hold(
                who,
                Call { length: length, writes: writes, pipe: pipe, buffer: buffer, done: 0 },
            );
            self.move_all();
        }
    }

    // Any notice but these three is not for the pipe server.
    fn notice(inout self, what: Word, about: Word) {
        if what == NOTE_CLOSED {
            let k = about / 2;
            self.pipes[k].close(is_write_end(about));
            if self.pipes[k].used {
                self.move_all(); // one end is left: held calls may finish
            }
        } else if what == NOTE_INTR {
            self.interrupt(about);
        } else if what == NOTE_ENDED {
            self.held.forget(about);
        }
    }

    // Process `who`, whose call is held, has a caught signal waiting:
    // answer the call as it stands. A held read has taken nothing, since a
    // read is held only while its pipe has nothing for it. A caller that
    // holds nothing any more (answered since) is left alone; the kernel
    // names only a caller still held, so that is a guard.
    fn interrupt(inout self, who: Word) {
        if self.held.calls[who].length != 0 {
            let why = done_or(self.held.calls[who].done, E_INTR);
            answer(who, inout self.held.calls[who], why);
        }
    }

    // For each held call, in process order, move what can be moved; then
    // again, while anything moved.
    fn move_all(inout self) {
        let mut moved = true;
        while moved {
            moved = false;
            let lowest = self.held.lowest;
            let highest = self.held.highest;
            self.held.begin();
            for who in lowest..highest + 1 {
                match go_on(who, inout self.held.calls[who], inout self.pipes, self.buffers) {
                    Went::NoCall => {}
                    Went::Nowhere => self.held.keep(who),
                    Went::Partly => {
                        self.held.keep(who);
                        moved = true;
                    }
                    Went::Over => moved = true,
                }
            }
        }
    }
}

// How far a slot's call got in a pass.
enum Went {
    NoCall, // there was none
    Nowhere, // it waits, as before
    Partly, // it waits, with more of it done
    Over, // answered
}

// Process `who`'s held call is over: 0, or a failure if the process has
// gone.
fn answer(who: Word, inout call: Call, answer: Word) -> Word {
    call.length = 0;
    trysrv::reply(who, answer)
}

// Go on with slot `who`'s call, if it has one: a write with room for some
// of it, or with nobody to read it, and a read with something to give, or
// the end.
fn go_on(who: Word, inout call: Call, inout pipes: [Pipe; NPIPE], buffers: Word) -> Went {
    if call.length == 0 {
        return Went::NoCall;
    }
    let k = call.pipe;
    if call.writes {
        return write(who, inout call, inout pipes[k], buffers + k * SIZE);
    }
    if pipes[k].count != 0 {
        read(who, inout call, inout pipes[k], buffers + k * SIZE);
        return Went::Over;
    }
    if !pipes[k].writer_gone {
        return Went::Nowhere;
    }
    answer(who, inout call, 0);
    Went::Over
}

// Give a held read some of what its pipe has, whose buffer is at `ring`.
//
// Straight from the buffer to the caller, then the answer, and only then
// out of the pipe: the answer reaching the caller is the point the read
// happens. A copy that fails (a buffer the caller does not have, or a
// caller killed since it was held) takes nothing, nor does an answer that
// finds the caller killed after its copy: the next read gets it.
fn read(who: Word, inout call: Call, inout pipe: Pipe, ring: Word) {
    let n = call.length.min(pipe.count).min(CHUNK);
    let held = pipe.held(n);
    let mut failed = trysrv::copy_out(who, ring + held.at, call.buffer, held.first);
    if failed == 0 && held.first < n {
        failed = trysrv::copy_out(who, ring, call.buffer + held.first, n - held.first);
    }
    if failed != 0 {
        answer(who, inout call, E_FAULT);
    } else if answer(who, inout call, n) == 0 {
        pipe.take(n);
    }
}

// Put what there is room for of a held write into its pipe, whose
// buffer is at `ring`, and answer it once all of it is in or no more can
// go.
//
// Straight into the buffer's free part, which counts for nothing until
// `add`: a copy that fails changes nothing in the pipe.
fn write(who: Word, inout call: Call, inout pipe: Pipe, ring: Word) -> Went {
    if pipe.reader_gone {
        sys::broken_pipe(who);
        let why = done_or(call.done, E_PIPE);
        answer(who, inout call, why);
        return Went::Over;
    }
    let n = (call.length - call.done).min(pipe.room()).min(CHUNK);
    if n == 0 {
        return Went::Nowhere;
    }
    let free = pipe.free(n);
    let source = call.buffer + call.done;
    let mut failed = trysrv::copy_in(who, source, ring + free.at, free.first);
    if failed == 0 && free.first < n {
        failed = trysrv::copy_in(who, source + free.first, ring, n - free.first);
    }
    if failed != 0 {
        let why = done_or(call.done, E_FAULT);
        answer(who, inout call, why);
        return Went::Over;
    }
    pipe.add(n);
    call.done += n;
    if call.done < call.length {
        return Went::Partly;
    }
    let all = call.length;
    answer(who, inout call, all);
    Went::Over
}
