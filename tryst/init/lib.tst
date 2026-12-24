// Program 0 of shell.s: init, the one program the kernel starts, built as
// a section of the kernel image (tools/server.py). Its entry is init_main,
// which servers/init/init.s calls. It starts the servers, in the order of
// servers.tst, waiting for each to register its name before the next, then
// the programs /etc/init names, then the shell, /bin/sh, and looks after
// them: receive tells it of each of its children that ends.
//
// Which servers start, and which programs, is /etc/init's to say
// (table.tst). The console, disk and file servers always start, first,
// since init needs them to read it (servers::BOOT). A server it names
// starts with what that needs, in the order of servers.tst whatever the
// file's; a program starts through the file server, with the console as
// its standard output and error, in the file's order, after the servers.
// `login` has the console run /bin/login, which asks who you are and
// starts that user's shell, instead of the shell. Without /etc/init, or
// with no file server to read it, every server starts and no program.
//
// A program that serves a device of /dev (sbin/nulld and the rest, #297)
// is started holding at DEV_FD the grant for the device's name, which init
// asks the file server for through the devices descriptor. Init, the file
// server's parent, is the one process that descriptor is given to, and
// keeps it where no child inherits it (Server.keeps): only a program
// /etc/init names as a device's can register one.
//
// Started with `how` SINGLE (`boot -s` at detrytus' boot prompt), init
// starts the shell first, as root and whatever /etc/init says of login,
// with no servers but the first ones and the pipe server, so that
// /etc/init can be mended from there. When that shell exits, init goes on:
// it reads /etc/init and boots as it would have.
//
// - When the shell exits, so does init, with the shell's exit code, once
//   it has ended the programs; the servers left asleep in receive then let
//   the machine power off. A shell that faults or is killed is started
//   again.
// - When a server ends, init ends whatever needs it (the servers after it
//   that do, the programs and the shell), since they hold its old process
//   number or its handles, and starts them all again, the server first.
// - A program that exits is done and is not started again; one that faults
//   or is killed is.
// - Each program runs in a process group of its own, which its children
//   join unless they choose another, and init ends a program with its
//   group: when the shell exits, when a server ends, and when the program
//   itself ends, before it is reaped or started again. A program that
//   starts others (sbin/svcd starts the services of /etc/svc.d) so takes
//   them with it, rather than leaving them to run on as orphans beside the
//   copies its next start makes.
// - Each server, program and the shell may be started again a few times
//   (child::RETRIES). After that init gives up on it: a server stays down,
//   and so does every one that needs it, and the shell runs without them;
//   when init gives up on the shell, it exits with LOST.
//
// A server that cannot start, or does not register the protocol version
// init expects, is said on the kernel's log and left down, and so is every
// one that needs it; so is a program that cannot start. A server that ends
// before it registers is started again, as one that ends later is. Each
// server init starts is said with its process number once it has
// registered, each program once it has started, and the shell before it
// starts, since the shell prints at once: the end of the boot report.

mod child;
mod line;
mod servers;
mod sys;
mod table;

use child::Child;
use line::Line;
use servers::SERVERS;
use table::Said;
use table::Table;
use layout::CN_OPEN;
use layout::DEVICES_FD;
use layout::DEV_FD;
use layout::E_INVAL;
use layout::E_NOPROC;
use layout::FROM_KERNEL;
use layout::NOTE_ENDED;
use layout::STDERR;
use layout::STDOUT;
use layout::WAIT_EXITED;

const SINGLE: Word = 1; // how to boot: single-user
const LOST: Word = 1; // init's exit code once it gives up on the shell
const PROGRAMS: Word = 9; // the most programs /etc/init may name
const CHUNK: Word = 243; // trytes of it read at a time

// What runs on the console, by its path, and its name from NAME_AT on: the
// shell, or with `login` in /etc/init, the other.
const SH: Word = 0;
const LOGIN: Word = 1;
const NAME_AT: Word = 5;
static SHELLS: [[Tryte; 11]; 2] = [
    ['/', 'b', 'i', 'n', '/', 's', 'h', 0, 0, 0, 0],
    ['/', 'b', 'i', 'n', '/', 'l', 'o', 'g', 'i', 'n', 0],
];

// A program /etc/init names.
#[derive(Copy, Clone)]
struct Program {
    args: Word, // where in the table its arguments are, its path the first,
    n: Word, // and how many trytes they take
    device: Option[Word], // where the name is of the device it serves
    child: Child,
}

struct Init {
    single: bool, // until the single-user shell exits
    wanted: [bool; servers::COUNT],
    servers: [Child; servers::COUNT],
    table: Table,
    programs: [Program; PROGRAMS], // the first `named` are /etc/init's
    named: Word,
    runs: Word, // which of SHELLS
    shell: Child,
}

pub fn init_main(how: Word) {
    trysrv::set_name("init\0"); // for ps: a program of the image has no argv[0]
    let mut init = Init {
        single: how == SINGLE,
        wanted: [false; servers::COUNT],
        servers: [Child::new(); servers::COUNT],
        table: Table::new(),
        programs: [Program { args: 0, n: 0, device: None, child: Child::new() }; PROGRAMS],
        named: 0,
        runs: SH,
        shell: Child::new(),
    };
    for row in 0..servers::BOOT {
        init.wanted[row] = true;
    }
    init.start_servers(0);
    if init.single {
        init.wanted[servers::PIPE] = true; // for the shell's |
        init.start_servers(servers::BOOT);
        let mut line = Line::new();
        write(inout line, "single-user: exit the shell to go on with the boot");
        say(line);
    } else {
        init.boot();
    }
    init.start_shell();
    init.watch();
}

impl Init {
    // Read /etc/init and start all it names.
    fn boot(inout self) {
        self.read_table();
        self.start_servers(servers::BOOT);
        self.start_programs();
    }

    // Wait for something to end. Nobody has a reason to call init: a call
    // gets E_INVAL.
    fn watch(inout self) {
        loop {
            let (sender, what, about) = sys::receive();
            if sender != FROM_KERNEL {
                trysrv::reply(sender, E_INVAL);
            } else if what == NOTE_ENDED {
                self.ended(about);
            }
        }
    }

    // Process `who`, a child, has ended. It may be none that init looks
    // after, such as one it ended itself.
    fn ended(inout self, who: Word) {
        if who == self.shell.pid {
            self.shell_ended();
            return;
        }
        for row in 0..servers::COUNT {
            if who == self.servers[row].pid {
                self.server_ended(row);
                return;
            }
        }
        for k in 0..self.named {
            if who == self.programs[k].child.pid {
                self.program_ended(k);
                return;
            }
        }
    }

    // What needs a server that has ended goes too, and starts again after
    // it. The programs and the shell are taken to need them all.
    fn server_ended(inout self, row: Word) {
        sys::wait(self.servers[row].pid);
        self.servers[row].ended();
        say_ended(SERVERS[row].name[..], self.servers[row]);
        for other in row + 1..servers::COUNT {
            if self.servers[other].is_up() && self.lacks(other) {
                sys::stop(self.servers[other].pid);
                self.servers[other].stopped();
            }
        }
        self.stop_programs();
        sys::stop(self.shell.pid); // it runs whenever init is in watch
        self.start_servers(row);
        self.start_programs();
        self.start_shell();
    }

    // Whatever is left of the program's group goes first, while its zombie
    // still holds the group's number.
    fn program_ended(inout self, k: Word) {
        let pid = self.programs[k].child.pid;
        sys::kill_group(pid);
        let (how, _) = sys::wait(pid);
        if how == WAIT_EXITED {
            self.programs[k].child.finished();
            return;
        }
        self.programs[k].child.ended();
        say_ended(self.table.word(self.programs[k].args), self.programs[k].child);
        self.start_programs();
    }

    // A shell that exits ends init too, or single-user, goes on with the
    // boot.
    fn shell_ended(inout self) {
        let (how, code) = sys::wait(self.shell.pid);
        if how == WAIT_EXITED {
            if !self.single {
                self.quit(code);
            }
            self.single = false;
            self.shell = Child::new(); // the next shell has its own starts
            self.boot();
        } else {
            self.shell.ended();
            say_ended(SHELLS[self.runs][NAME_AT..], self.shell);
            if self.shell.given_up() {
                self.quit(LOST);
            }
        }
        self.start_shell();
    }

    // End the programs, then init: does not come back.
    fn quit(inout self, code: Word) {
        self.stop_programs();
        trysrv::exit(code);
    }

    // Whether server `row` needs one that is down.
    fn lacks(self, row: Word) -> bool {
        let need = SERVERS[row].need;
        need != servers::NONE && !self.servers[need].is_up()
    }

    // Start each server from `first` on that is wanted, down, not given up
    // on, and has what it needs.
    fn start_servers(inout self, first: Word) {
        for row in first..servers::COUNT {
            if !self.wanted[row] || !self.servers[row].may_start() {
                continue;
            }
            if self.lacks(row) {
                say_no_server(row);
                continue;
            }
            while self.servers[row].may_start() {
                self.start_server(row);
            }
        }
    }

    // Start server `row` and wait for it to register. One that cannot start
    // is given up on; one that ends before it registers counts a start, as
    // if it had ended later.
    fn start_server(inout self, row: Word) {
        let need = SERVERS[row].need;
        // The descriptor of the server it needs is for it alone.
        if need != servers::NONE {
            sys::inherited(SERVERS[need].keeps, true);
        }
        let pid = sys::spawn(sys::program(row));
        if need != servers::NONE {
            sys::inherited(SERVERS[need].keeps, false);
        }
        if pid < 0 {
            self.servers[row].give_up();
            say_no_server(row);
            return;
        }
        let (found, version) = sys::lookup_while(SERVERS[row].name[..], pid);
        if found == E_NOPROC {
            sys::wait(pid);
            self.servers[row].ended();
            say_ended(SERVERS[row].name[..], self.servers[row]);
            return;
        }
        if found < 0 || version != SERVERS[row].version {
            self.servers[row].give_up(); // calls to it would be misread
            say_no_server(row);
            return;
        }
        self.servers[row].pid = pid;
        if SERVERS[row].keeps != servers::NONE {
            keep(pid, SERVERS[row].open, SERVERS[row].keeps);
        }
        say_started(SERVERS[row].name[..], pid);
    }

    // Start each program that is down and neither done nor given up on,
    // each in a process group of its own. Init holds the console, as its
    // own standard output and error, only meanwhile. One that cannot start
    // is said and given up on.
    fn start_programs(inout self) {
        sys::children_lead(true);
        let mut console = false;
        for k in 0..self.named {
            let program = self.programs[k];
            if !program.child.may_start() {
                continue;
            }
            if !console {
                console = true;
                self.open_console();
            }
            sys::close(DEV_FD); // no grant but its own: the last one's goes
            if let Some(name) = program.device {
                // Refused, it starts without, and cannot register.
                let grant = sys::grant(DEVICES_FD, self.table.word(name));
                if grant >= 0 {
                    sys::move_to(grant, DEV_FD);
                }
            }
            let args = self.table.text[program.args..program.args + program.n];
            let pid = self.spawn_file(args, args);
            if pid < 0 {
                self.programs[k].child.give_up();
                say_cannot_start(args);
            } else {
                self.programs[k].child.pid = pid;
                say_started(args, pid);
            }
        }
        sys::close(DEV_FD);
        if console {
            sys::close(STDOUT);
            sys::close(STDERR);
        }
        sys::children_lead(false); // the servers and the shell stay in init's group
    }

    // Have the file server start the program at `path`, a string that ends
    // with 0, with `args`: its process, or a failure.
    fn spawn_file(self, path: [Tryte], args: [Tryte]) -> Word {
        sys::spawn_file(self.servers[servers::FS].pid, path, args)
    }

    // Make init's standard output and error the console, if its server is
    // up. What a program reads is the shell's, so it gets no input.
    fn open_console(self) {
        let console = self.servers[servers::CONSOLE].pid;
        let fd = sys::open(console, CN_OPEN); // STDIN: init has no other low one
        if fd >= 0 {
            sys::copy_to(fd, STDOUT);
            sys::move_to(fd, STDERR);
        }
    }

    // End each program that runs, with its group, and wait for it.
    fn stop_programs(inout self) {
        for k in 0..self.named {
            if self.programs[k].child.is_up() {
                sys::kill_group(self.programs[k].child.pid);
                sys::stop(self.programs[k].child.pid); // should it have left its group
                self.programs[k].child.stopped();
            }
        }
    }

    // Start the shell, with no descriptors (it opens the console itself)
    // and its name as its one argument, so that ps names it; or the program
    // of the image that a test has in its place. Without one init has
    // nothing left to look after.
    fn start_shell(inout self) {
        let path = SHELLS[self.runs][..];
        let mut line = Line::new();
        write(inout line, "starting {}", path[NAME_AT..]);
        say(line);
        let program = sys::program(servers::COUNT);
        let pid = if program != 0 {
            sys::spawn(program)
        } else {
            let end = path.position(fn(t) t == 0).unwrap_or(0) + 1;
            self.spawn_file(path, path[NAME_AT..end])
        };
        if pid < 0 {
            say_cannot_start(path);
            self.quit(LOST);
        }
        self.shell.pid = pid;
    }

    // Read /etc/init, a piece at a time: want each server it names, and
    // what that needs, and note each program. Without it, want every
    // server.
    fn read_table(inout self) {
        let fd = sys::open_file(self.servers[servers::FS].pid, "/etc/init\0");
        if fd < 0 {
            self.wanted = [true; servers::COUNT];
            return;
        }
        let mut piece: [Tryte; CHUNK] = [0; CHUNK];
        loop {
            let n = sys::read(fd, inout piece[..]);
            if n <= 0 {
                self.follow("\n"); // the end, or it cannot be read: of its line too
                break;
            }
            if !self.follow(piece[..n]) {
                break;
            }
        }
        sys::close(fd);
    }

    // Do what each line of /etc/init that ends in `piece`, the next of it,
    // says: false if there is no room for more.
    fn follow(inout self, piece: [Tryte]) -> bool {
        let mut next = 0;
        loop {
            match self.table.take(piece, inout next) {
                Said::Nothing => return true,
                Said::Login => self.runs = LOGIN,
                Said::Server(name) => self.want_named(name),
                Said::Program { args, n, device } => {
                    if self.named < PROGRAMS {
                        let child = Child::new();
                        self.programs[self.named] = Program { args: args, n: n, device: device, child: child };
                        self.named += 1;
                    } else {
                        say_table("too many programs, leaving out ", self.table.word(args));
                    }
                },
                Said::NoDevice => say_table("device needs a name and a program's path", ""),
                Said::TooLong(first) => {
                    say_table("too long, leaving out the rest from ", self.table.word(first));
                    return false;
                },
            }
        }
    }

    // Want the server whose name is at `name` in the table.
    fn want_named(inout self, name: Word) {
        for row in 0..servers::COUNT {
            if self.table.is(name, SERVERS[row].name[..]) {
                self.want(row);
                return;
            }
        }
        say_table("no server named ", self.table.word(name));
    }

    // Want server `row`, and what it needs.
    fn want(inout self, row: Word) {
        let mut next = row;
        while next != servers::NONE {
            self.wanted[next] = true;
            next = SERVERS[next].need;
        }
    }
}

// Keep the descriptor that process `server` gives for its call `op` as
// `fd`, which no child inherits unless start_server says so. Done each time
// the server starts, since one that ends takes its handle with it. If it
// refuses, `fd` is left empty rather than the last server's.
fn keep(server: Word, op: Word, fd: Word) {
    let got = sys::open(server, op);
    if got < 0 {
        sys::close(fd);
        return;
    }
    sys::move_to(got, fd);
    sys::inherited(fd, false);
}

fn say(sink mut line: Line) {
    sys::puts(line.whole());
}

// Each name is a string that ends with 0 (line.tst).

fn say_started(name: [Tryte], pid: Word) {
    let mut line = Line::new();
    write(inout line, "started {}, process {}", name, pid);
    say(line);
}

fn say_ended(name: [Tryte], child: Child) {
    let mut line = Line::new();
    write(inout line, "{} ended", name);
    if child.given_up() {
        write(inout line, " too often, giving up on it");
    } else {
        write(inout line, ", starting it again");
    }
    say(line);
}

fn say_no_server(row: Word) {
    let mut line = Line::new();
    write(inout line, "no server named {}", SERVERS[row].name[..]);
    say(line);
}

fn say_table(what: [Tryte], word: [Tryte]) {
    let mut line = Line::new();
    write(inout line, "/etc/init: {}{}", what, word);
    say(line);
}

fn say_cannot_start(path: [Tryte]) {
    let mut line = Line::new();
    write(inout line, "cannot start {}", path);
    say(line);
}
