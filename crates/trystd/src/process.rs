//! Processes, as std::process has them: starting programs from the
//! disk as children (`Command`), waiting for them, and ending this one.
//!
//! A child gets copies of this program's descriptors, so its standard
//! input, output and error are this program's unless `Command` says
//! otherwise: `Stdio::piped()` gives this program the other end of a
//! pipe, and `Stdio::from(file)` hands the child a file.

use alloc::string::String;
use alloc::vec::Vec;
use core::fmt;

use trynum::Word;

use crate::env;
use crate::fs::{File, OwnedFd, dup2, is_open};
use crate::io::{self, Read, Write};
use crate::sys::{self, CPath, FS, PIPE, word};

/// End this program with exit code `code`, after what standard output
/// holds has gone out.
pub fn exit(code: i32) -> ! {
    let _ = io::stdout().flush();
    sys::exit_now(code)
}

/// `exit` in words: the code reaches the parent whole.
pub fn exit_w(code: Word) -> ! {
    let _ = io::stdout().flush();
    trysys::exit(code)
}

/// End this program at once, as a panic does.
pub fn abort() -> ! {
    crate::abort()
}

/// This process's number.
pub fn id() -> u32 {
    sys::call(sys::SYS_GETPID, &[]) as u32
}

pub fn id_w() -> Word {
    sys::from_i32(sys::call(sys::SYS_GETPID, &[]))
}

/// What a child's standard input, output or error is to be.
pub struct Stdio(How);

enum How {
    Inherit,
    Piped,
    Fd(OwnedFd),
}

impl Stdio {
    /// This program's own (the default).
    pub fn inherit() -> Stdio {
        Stdio(How::Inherit)
    }

    /// A pipe, whose other end this program gets, as `Child`'s `stdin`,
    /// `stdout` or `stderr`.
    pub fn piped() -> Stdio {
        Stdio(How::Piped)
    }
}

impl From<File> for Stdio {
    fn from(file: File) -> Stdio {
        Stdio(How::Fd(file.into_fd()))
    }
}

impl From<OwnedFd> for Stdio {
    fn from(fd: OwnedFd) -> Stdio {
        Stdio(How::Fd(fd))
    }
}

/// A program to start: `Command::new("wc").arg("notes").status()`.
pub struct Command {
    program: Vec<u8>,
    args: Vec<u8>,
    count: usize,
    stdio: [Option<Stdio>; 3],
    /// Variables to set (Some) or take away (None) in its environment.
    envs: Vec<(Vec<u8>, Option<Vec<u8>>)>,
}

impl Command {
    /// The program: a path if it has a slash, else the first file of
    /// that name in the directories $PATH lists (/bin:/sbin if it is not set),
    /// as the shell finds one. It is also the child's first argument.
    pub fn new<S: AsRef<[u8]>>(program: S) -> Command {
        let program = program.as_ref();
        let mut command = Command {
            program: Vec::from(program),
            args: Vec::new(),
            count: 0,
            stdio: [None, None, None],
            envs: Vec::new(),
        };
        command.arg(program);
        command
    }

    pub fn arg<S: AsRef<[u8]>>(&mut self, arg: S) -> &mut Command {
        self.args.extend_from_slice(arg.as_ref());
        self.args.push(0);
        self.count += 1;
        self
    }

    pub fn args<I, S>(&mut self, args: I) -> &mut Command
    where
        I: IntoIterator<Item = S>,
        S: AsRef<[u8]>,
    {
        for arg in args {
            self.arg(arg);
        }
        self
    }

    /// Give the program `key` = `val` in its environment, on top of this
    /// program's.
    pub fn env<K: AsRef<[u8]>, V: AsRef<[u8]>>(&mut self, key: K, val: V) -> &mut Command {
        self.envs.push((key.as_ref().to_vec(), Some(val.as_ref().to_vec())));
        self
    }

    /// Leave `key` out of the program's environment.
    pub fn env_remove<K: AsRef<[u8]>>(&mut self, key: K) -> &mut Command {
        self.envs.push((key.as_ref().to_vec(), None));
        self
    }

    pub fn stdin<T: Into<Stdio>>(&mut self, how: T) -> &mut Command {
        self.stdio[0] = Some(how.into());
        self
    }

    pub fn stdout<T: Into<Stdio>>(&mut self, how: T) -> &mut Command {
        self.stdio[1] = Some(how.into());
        self
    }

    pub fn stderr<T: Into<Stdio>>(&mut self, how: T) -> &mut Command {
        self.stdio[2] = Some(how.into());
        self
    }

    /// Start it. Arguments past ARG_MAX trytes in all are E_INVAL, as the
    /// kernel says.
    pub fn spawn(&mut self) -> io::Result<Child> {
        let _ = io::stdout().flush();

        // Each redirected descriptor: this program's own is kept aside
        // in a spare descriptor the child does not get, the child's put
        // in its place, and this program's put back once it has started.
        let mut saved: [Option<OwnedFd>; 3] = [None, None, None];
        let mut redirected = [false; 3];
        let mut ends: [Option<OwnedFd>; 3] = [None, None, None];
        let mut result = Ok(());
        for fd in 0..3 {
            let Some(Stdio(how)) = self.stdio[fd].take() else {
                continue;
            };
            let theirs = match how {
                How::Inherit => continue,
                How::Fd(f) => f,
                How::Piped => match pipe() {
                    Ok((read, write)) => {
                        let (ours, theirs) = if fd == 0 {
                            (write, read)
                        } else {
                            (read, write)
                        };
                        let _ = ours.set_inherit(false);
                        ends[fd] = Some(ours);
                        theirs
                    }
                    Err(e) => {
                        result = Err(e);
                        break;
                    }
                },
            };
            match keep_aside(fd as i32) {
                Ok(kept) => saved[fd] = kept,
                Err(e) => {
                    result = Err(e);
                    break;
                }
            }
            if theirs.raw() == fd as i32 {
                // Already in place (an accepted connection that came as
                // descriptor 0): dropping it would close what the child
                // is to get.
                core::mem::forget(theirs);
            } else if let Err(e) = dup2(theirs.raw(), fd as i32) {
                result = Err(e);
                break;
            }
            redirected[fd] = true;
            // Dropping theirs closes this program's copy of it.
        }
        // Its environment is this program's while it starts, changed.
        let mut old = Vec::new();
        let started = result.and_then(|()| {
            for (key, val) in &self.envs {
                old.push((key.clone(), env::var_bytes(key)));
                match val {
                    Some(v) => env::set_var(key, v)?,
                    None => env::remove_var(key)?,
                }
            }
            self.start()
        });
        for (key, val) in old.into_iter().rev() {
            let _ = match val {
                Some(v) => env::set_var(&key, &v),
                None => env::remove_var(&key),
            };
        }
        for (fd, kept) in saved.iter_mut().enumerate() {
            if let Some(kept) = kept.take() {
                let _ = dup2(kept.raw(), fd as i32);
            } else if redirected[fd] {
                // This program had none there: it goes back to none.
                sys::call(sys::SYS_CLOSE, &[fd as i32]);
            }
        }
        let pid = started?;
        let [stdin, stdout, stderr] = ends;
        Ok(Child {
            pid,
            status: None,
            stdin: stdin.map(|fd| ChildStdin { fd }),
            stdout: stdout.map(|fd| ChildStdout { fd }),
            stderr: stderr.map(|fd| ChildStderr { fd }),
        })
    }

    /// Ask the file server to start the program, searching $PATH for a
    /// name without a slash.
    fn start(&self) -> io::Result<i32> {
        let spawn = |path: &[u8]| {
            let path = CPath::new(path)?;
            FS.call(sys::FS_SPAWN, &[path.ptr(), self.args.as_ptr() as i32, self.args.len() as i32])
        };
        if self.program.contains(&b'/') {
            return spawn(&self.program);
        }
        let dirs = env::var_bytes("PATH").unwrap_or_else(|| Vec::from(&b"/bin:/sbin"[..]));
        let mut last = io::Error::from_raw(sys::E_NOENT);
        for dir in dirs.split(|&c| c == b':') {
            let mut path = Vec::from(if dir.is_empty() { &b"."[..] } else { dir });
            path.push(b'/');
            path.extend_from_slice(&self.program);
            match spawn(&path) {
                Ok(pid) => return Ok(pid),
                Err(e) => match e.raw_os_error() {
                    Some(sys::E_NOENT | sys::E_NOTDIR | sys::E_NAMETOOLONG) => last = e,
                    _ => return Err(e),
                },
            }
        }
        Err(last)
    }

    /// Start it and wait for it to end.
    pub fn status(&mut self) -> io::Result<ExitStatus> {
        self.spawn()?.wait()
    }

    /// Start it with its output piped back, and wait for it to end:
    /// its status and all it wrote to standard output and error.
    pub fn output(&mut self) -> io::Result<Output> {
        if self.stdout_unset() {
            self.stdout(Stdio::piped());
        }
        let mut child = self.spawn()?;
        child.stdin.take();
        let mut stdout = Vec::new();
        if let Some(mut out) = child.stdout.take() {
            out.read_to_end(&mut stdout)?;
        }
        let mut stderr = Vec::new();
        if let Some(mut err) = child.stderr.take() {
            err.read_to_end(&mut stderr)?;
        }
        let status = child.wait()?;
        Ok(Output {
            status,
            stdout,
            stderr,
        })
    }

    fn stdout_unset(&self) -> bool {
        self.stdio[1].is_none()
    }
}

/// A copy of descriptor `fd` in a free descriptor that children do not
/// get, or None if `fd` is not open.
fn keep_aside(fd: i32) -> io::Result<Option<OwnedFd>> {
    if !is_open(fd) {
        return Ok(None);
    }
    let fd = core::mem::ManuallyDrop::new(OwnedFd::from_raw(fd));
    fd.try_clone().map(Some)
}

/// Start the program file at `path` with this program's descriptors and
/// the arguments `args`: each ended by 0, the command first, as FS_SPAWN
/// takes them. `Command` without the heap, for a program that arranges
/// descriptors itself (the shell).
pub fn spawn_file(path: &[u8], args: &[u8]) -> io::Result<Child> {
    let path = CPath::new(path)?;
    let _ = io::stdout().flush();
    let pid = FS.call(
        sys::FS_SPAWN,
        &[path.ptr(), args.as_ptr() as i32, args.len() as i32],
    )?;
    Ok(Child::of(pid))
}

/// The ids a child of `spawn_file_as` runs as, each None to keep this
/// program's: the user and group, effective and saved, and the real user
/// and group (the kernel's RA_ record). A supervisor starting a daemon as
/// its own user names all four, so that the child has no root id left to
/// go back to and the supervisor never changes its own.
#[derive(Clone, Copy, Default)]
pub struct RunAs {
    pub uid: Option<Word>,
    pub gid: Option<Word>,
    pub ruid: Option<Word>,
    pub rgid: Option<Word>,
}

/// `spawn_file`, with the child running as `ids` (FS_SPAWNAS): naming
/// any is root's (E_PERM otherwise), as svcd starts a service. The
/// supplementary groups stay this program's: set those first. A setuid
/// file still runs as its owner and a setgid one in its group, whatever
/// user and group are named.
pub fn spawn_file_as(path: &[u8], args: &[u8], ids: RunAs) -> io::Result<Child> {
    let path = CPath::new(path)?;
    let mut how: sys::Words<{ sys::SPAWNAS as usize + 4 }> = sys::Words::new();
    // The address as a call's argument word carries it; each id whole.
    how.set_word_i64(sys::SA_ARGS, args.as_ptr() as i32 as i64);
    how.set_word_i64(sys::SA_N, args.len() as i64);
    let fields = [
        (sys::RA_UID, ids.uid),
        (sys::RA_GID, ids.gid),
        (sys::RA_RUID, ids.ruid),
        (sys::RA_RGID, ids.rgid),
    ];
    for (at, id) in fields {
        how.set_word_i64(sys::SA_RUNAS + at, id.map_or(sys::KEEP_ID as i64, Word::to_i64));
    }
    let _ = io::stdout().flush();
    let pid = FS.call(sys::FS_SPAWNAS, &[path.ptr(), how.ptr() as i32])?;
    Ok(Child::of(pid))
}

/// Start program `number` of the kernel image (SYS_SPAWN), as the shell
/// starts pingpong: no arguments, this program's descriptors.
pub fn spawn_image(number: i32) -> io::Result<Child> {
    let _ = io::stdout().flush();
    sys::check(sys::call(sys::SYS_SPAWN, &[number])).map(Child::of)
}

/// `spawn_image` in words: a number past an i32 is E_INVAL.
pub fn spawn_image_w(number: Word) -> io::Result<Child> {
    spawn_image(number.to_i32().ok_or(io::Error::from_raw_w(word::E_INVAL))?)
}

/// A new pipe from the pipe server: its read end, then its write end.
pub fn pipe() -> io::Result<(OwnedFd, OwnedFd)> {
    // An error gives neither end: the server reserves both first.
    let read = PIPE.call(sys::PP_PIPE, &[])?;
    Ok((OwnedFd::from_raw(read), OwnedFd::from_raw(sys::more(0))))
}

/// A child process. Dropping it neither waits for it nor ends it.
pub struct Child {
    pid: i32,
    status: Option<ExitStatus>,
    pub stdin: Option<ChildStdin>,
    pub stdout: Option<ChildStdout>,
    pub stderr: Option<ChildStderr>,
}

impl Child {
    fn of(pid: i32) -> Child {
        Child {
            pid,
            status: None,
            stdin: None,
            stdout: None,
            stderr: None,
        }
    }

    pub fn id(&self) -> u32 {
        self.pid as u32
    }

    pub fn id_w(&self) -> Word {
        sys::from_i32(self.pid)
    }

    /// Wait for it to end or stop (SYS_WAITPID, WAIT_UNTRACED), as a
    /// shell waits for a job: `ExitStatus::stopped` says which. A stop
    /// is reported once; wait again after SIGCONT.
    pub fn wait_or_stop(&mut self) -> io::Result<ExitStatus> {
        if let Some(status) = self.status {
            return Ok(status);
        }
        let args = [sys::from_i32(self.pid), word::WAIT_UNTRACED];
        let how = sys::check_w(sys::call_w(word::SYS_WAITPID, &args))?;
        let status = ExitStatus { how, code: sys::more_w(0) };
        if status.stopped().is_none() {
            self.status = Some(status);
        }
        Ok(status)
    }

    /// Wait for it to end (SYS_WAIT), closing its standard input first
    /// if this program holds the pipe to it.
    pub fn wait(&mut self) -> io::Result<ExitStatus> {
        self.stdin.take();
        if let Some(status) = self.status {
            return Ok(status);
        }
        let how = sys::check_w(sys::call_w(word::SYS_WAIT, &[sys::from_i32(self.pid)]))?;
        let status = ExitStatus { how, code: sys::more_w(0) };
        self.status = Some(status);
        Ok(status)
    }

    /// End it with SIGKILL; `wait` then says it was killed.
    pub fn kill(&mut self) -> io::Result<()> {
        self.signal(sys::SIGKILL)
    }

    /// Send it signal `sig` (SYS_KILL, `signal`).
    pub fn signal(&mut self, sig: i32) -> io::Result<()> {
        if self.status.is_some() {
            return Ok(());
        }
        sys::check(sys::call(sys::SYS_KILL, &[self.pid, sys::FOR_SELF, sig])).map(|_| ())
    }

    /// `signal` in words: a signal past an i32 is E_INVAL, rather than the
    /// one it would be cut to.
    pub fn signal_w(&mut self, sig: Word) -> io::Result<()> {
        self.signal(sig.to_i32().ok_or(io::Error::from_raw_w(word::E_INVAL))?)
    }

    pub fn wait_with_output(mut self) -> io::Result<Output> {
        self.stdin.take();
        let mut stdout = Vec::new();
        if let Some(mut out) = self.stdout.take() {
            out.read_to_end(&mut stdout)?;
        }
        let mut stderr = Vec::new();
        if let Some(mut err) = self.stderr.take() {
            err.read_to_end(&mut stderr)?;
        }
        let status = self.wait()?;
        Ok(Output {
            status,
            stdout,
            stderr,
        })
    }
}

/// The write end of a pipe to a child's standard input.
pub struct ChildStdin {
    fd: OwnedFd,
}

impl Write for ChildStdin {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        self.fd.write(buf)
    }
}

/// The read end of a pipe from a child's standard output.
pub struct ChildStdout {
    fd: OwnedFd,
}

impl Read for ChildStdout {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        self.fd.read(buf)
    }
}

/// The read end of a pipe from a child's standard error.
pub struct ChildStderr {
    fd: OwnedFd,
}

impl Read for ChildStderr {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        self.fd.read(buf)
    }
}

/// How a child ended.
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub struct ExitStatus {
    how: Word,
    /// The exit code, signal or trap cause, whole.
    code: Word,
}

impl ExitStatus {
    /// `code` as an i32: 1, failure, for one no i32 holds, rather than
    /// the one it would be cut to (2^32 to 0, success).
    fn small(&self) -> i32 {
        self.code.to_i32().unwrap_or(1)
    }

    /// It exited with code 0.
    pub fn success(&self) -> bool {
        self.code() == Some(0)
    }

    /// The code it gave exit, if it exited.
    pub fn code(&self) -> Option<i32> {
        (self.how == word::WAIT_EXITED).then(|| self.small())
    }

    /// It was killed (kill, or Ctrl-C).
    pub fn killed(&self) -> bool {
        self.how == word::WAIT_KILLED
    }

    /// The signal that ended it, if one did (std's
    /// `ExitStatusExt::signal`).
    pub fn signal(&self) -> Option<i32> {
        self.killed().then(|| self.small())
    }

    /// The trap cause that ended it, if it faulted.
    pub fn fault(&self) -> Option<i32> {
        (self.how == word::WAIT_FAULTED).then(|| self.small())
    }

    /// The signal that stopped it, if it has not ended but stopped
    /// (`Child::wait_or_stop`; std's `ExitStatusExt::stopped_signal`).
    pub fn stopped(&self) -> Option<i32> {
        (self.how == word::WAIT_STOPPED).then(|| self.small())
    }

    // The same in words (#221), whole.

    pub fn code_w(&self) -> Option<Word> {
        (self.how == word::WAIT_EXITED).then_some(self.code)
    }

    pub fn signal_w(&self) -> Option<Word> {
        self.killed().then_some(self.code)
    }

    pub fn fault_w(&self) -> Option<Word> {
        (self.how == word::WAIT_FAULTED).then_some(self.code)
    }

    pub fn stopped_w(&self) -> Option<Word> {
        (self.how == word::WAIT_STOPPED).then_some(self.code)
    }
}

/// A process group to join (`set_group`, `set_children_group`).
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub enum Group {
    /// A new one, which the process leads: its number is the process's.
    New,
    /// The caller's own (for `set_children_group`: as at first).
    Same,
    /// Group `g`, which the caller or one it started is in.
    Of(u32),
}

impl Group {
    /// `Of(g)` in words: None for a number no process has (below 0 or
    /// past an i32), rather than the one it would be cut to.
    pub fn of_w(g: Word) -> Option<Group> {
        g.to_i32().and_then(|g| g.try_into().ok()).map(Group::Of)
    }

    fn raw(self) -> i32 {
        match self {
            Group::New => sys::PGRP_NEW,
            Group::Same => sys::PGRP_SAME,
            Group::Of(g) => g as i32,
        }
    }
}

/// The process group of process `pid`, or this process's with None
/// (getpgrp).
pub fn group(pid: Option<u32>) -> io::Result<u32> {
    let pid = pid.map_or(sys::FOR_SELF, |p| p as i32);
    sys::check(sys::call(sys::SYS_GETPGRP, &[pid])).map(|g| g as u32)
}

/// Put process `pid`, this one (None) or a child of it, in group `g`
/// (setpgrp); `Group::Same` is this process's group.
pub fn set_group(pid: Option<u32>, g: Group) -> io::Result<()> {
    let pid = pid.map_or(sys::FOR_SELF, |p| p as i32);
    let g = match g {
        Group::Same => group(None)? as i32,
        g => g.raw(),
    };
    sys::check(sys::call(sys::SYS_SETPGRP, &[pid, g])).map(|_| ())
}

/// The group the children this process starts from now on join, from
/// their first instruction: `Group::New` makes each lead its own, and
/// `Group::Same` is as at first. The shell starts a job's first program
/// in a new group and the rest in that one. With `held`, they start
/// held, stopped until `release_group` (a foreground job's, until its
/// group has the console); a stop signal meanwhile stops them for real.
pub fn set_children_group(g: Group, held: bool) -> io::Result<()> {
    let args = [sys::PGRP_CHILDREN, g.raw(), held as i32];
    sys::check(sys::call(sys::SYS_SETPGRP, &args)).map(|_| ())
}

// `group`, `set_group` and `release_group` in words (#221): a process or
// group number below 0 or past an i32 is E_NOPROC, as for users::cred_w,
// rather than the one it would be cut to (-1 is FOR_SELF).

pub fn group_w(pid: Option<Word>) -> io::Result<Word> {
    let no = io::Error::from_raw_w(word::E_NOPROC);
    let pid = pid.map(|p| p.to_i32().and_then(|p| p.try_into().ok()).ok_or(no)).transpose()?;
    group(pid).map(|g| Word::new(g.into()))
}

pub fn set_group_w(pid: Option<Word>, g: Group) -> io::Result<()> {
    let no = io::Error::from_raw_w(word::E_NOPROC);
    let pid = pid.map(|p| p.to_i32().and_then(|p| p.try_into().ok()).ok_or(no)).transpose()?;
    set_group(pid, g)
}

pub fn release_group_w(g: Word) -> io::Result<()> {
    let g = g.to_i32().and_then(|g| g.try_into().ok());
    release_group(g.ok_or(io::Error::from_raw_w(word::E_NOPROC))?)
}

/// Let the held processes of group `g` that this one started go
/// (`set_children_group`).
pub fn release_group(g: u32) -> io::Result<()> {
    sys::check(sys::call(sys::SYS_SETPGRP, &[sys::PGRP_RELEASE, g as i32])).map(|_| ())
}

impl fmt::Display for ExitStatus {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        if let Some(code) = self.code() {
            write!(f, "exit {code}")
        } else if let Some(cause) = self.fault() {
            write!(f, "fault {cause}")
        } else {
            match crate::signal::name(self.small()) {
                Some(name) => write!(f, "killed by SIG{name}"),
                None => write!(f, "killed by signal {}", self.small()),
            }
        }
    }
}

/// What `output` collects.
#[derive(Clone)]
#[cfg_attr(test, derive(Debug))]
pub struct Output {
    pub status: ExitStatus,
    pub stdout: Vec<u8>,
    pub stderr: Vec<u8>,
}

/// What `main!`'s function may return, as std's Termination: nothing,
/// an exit code, or a `Result` whose error is said on standard error as
/// "PROGRAM: ERROR" and gives exit code 1.
pub trait Termination {
    fn report(self) -> i32;
}

impl Termination for () {
    fn report(self) -> i32 {
        0
    }
}

impl Termination for i32 {
    fn report(self) -> i32 {
        self
    }
}

/// An exit code as a word (#223), which reaches the parent whole. One
/// an i32 holds goes back through `main`, as before; one past it exits
/// here, through `exit_w`, since `main` returns an i32.
impl Termination for Word {
    #[inline]
    fn report(self) -> i32 {
        match self.to_i32() {
            Some(code) => code,
            None => exit_w(self),
        }
    }
}

/// The program's name as `main!`'s reports give it: argv[0]'s last part.
#[inline]
fn program_name() -> &'static str {
    let name = crate::env::args().next().unwrap_or("");
    name.rsplit('/').next().unwrap_or(name)
}

/// A failed `run` says "PROGRAM: ERROR" on standard error and exits with
/// 1, as `eprintln!("{name}: {e}")` did, without core::fmt (#223).
impl<T: Termination> Termination for io::Result<T> {
    fn report(self) -> i32 {
        match self {
            Ok(t) => t.report(),
            Err(e) => {
                let mut line = io::Line::new();
                line.str(program_name()).str(": ").error(&e);
                // As Display wrote it: an error no name is known for says
                // its number.
                if let Some(code) = e.raw_os_error().filter(|_| e.description() == "system error") {
                    line.str(" ").emit(sys::from_i32(code));
                }
                line.eprint();
                1
            }
        }
    }
}

/// Said through core::fmt, as before: the programs that return a
/// `Message` (fetch, httpd, ntpd) carry core::fmt anyway, so a report
/// without it only adds to them (some 200 trytes each through a `Line`,
/// more to say a long message whole). It loses core::fmt with them
/// (#223's PR 6).
impl<T: Termination> Termination for Result<T, Message> {
    fn report(self) -> i32 {
        match self {
            Ok(t) => t.report(),
            Err(m) => {
                let name = program_name();
                crate::eprintln!("{name}: {m}");
                1
            }
        }
    }
}

/// An error that is only a message, for `main!`'s function to return:
/// `Err(Message::new("cannot open"))?`.
pub struct Message(String);

impl Message {
    pub fn new<S: Into<String>>(s: S) -> Message {
        Message(s.into())
    }
}

impl fmt::Display for Message {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl From<io::Error> for Message {
    fn from(e: io::Error) -> Message {
        Message(alloc::format!("{e}"))
    }
}
