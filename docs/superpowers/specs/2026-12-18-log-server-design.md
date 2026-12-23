# logd: a log server that owns the logs' whole life

## Why

trylobite is a unix-like system, and what happens in the machine
should be observable afterwards without anyone tending it. Today every
service writes to standard error, which is the console. Nothing
survives a reboot, and nothing bounds what is kept.

On Linux, services writing to files, and logrotate cleaning up after
them, are an afterthought on an afterthought. Here the lifecycle is the
log server's job from the start:

- creation;
- rotation;
- deletion;
- compression, later.

The services themselves do nothing but write to standard error.

## Goals

- **Every service under svcd is logged** with nothing in its service file. Its standard error goes to the log server.
- **Logs are plain text files** under `/var/log/<name>/`, which you read with `cat`, `tail` and `grep`.
- **logd is the only writer there.** It creates, rotates and deletes the files by rules it holds itself.
- **Nothing grows without a bound by default.** No tool such as logrotate has to run.
- **Settings are `key=value` lines** in a service's own file, with a `log.` prefix. Defaults cover the common case.
- **A slow, full or dead log never stalls a service.**
- **A program outside svcd can register a log of its own** with one call.

## Non-goals (this design)

- **Compression.** Rotated files are named so that a later step can compress them in place (see Lifecycle).
- **A query store with a reader tool, like `journalctl` (option B).** Eelco wants it eventually. This design keeps it possible: services and svcd see only the protocol, so B changes logd's storage and adds a reader without touching them.
- **Shipping logs off the machine.**
- **Logging the kernel, init and the servers init starts before logd.** They keep the console.

## Anti-goals

- **A service that blocks** because logd is slow or gone.
- **Logs that fill the disk** with nothing set.
- **A second writer of `/var/log`.**
- **A log anyone can write into under another service's name.**

## Approaches considered

1. **logd serves the log descriptors itself (chosen).** svcd calls logd ("open the log `httpd`") and gets a descriptor, which it makes the service's standard error.
   - Each write is a call straight to logd, so logd knows the source and stamps the time itself.
   - logd hears `NOTE_CLOSED` when the last descriptor naming a log goes.
   - It is the shape of consd and of the `/dev` servers (`trystd::device`), and it leads to option B without touching services.
2. **Through a pipe.** svcd makes a pipe, gives the service the write end and logd the read end.
   - Every line takes an extra hop through piped.
   - logd would have to read many pipes at once: a thread per service.
3. **svcd forwards the output.** svcd reads every service's output and passes it on. This puts svcd in the path of every line and makes it something that can stall. Rejected.

Eelco chose 1 (2026-12-18).

## Design

### Where logd sits

- **The program:** `sbin/logd`, Rust, a program like `sbin/nulld`.
- **Starting it:** init starts it from a `device log /sbin/logd` line in `/etc/init`, as root, before `/sbin/svcd`, with the grant for `/dev/log` (#297). init starts a faulted logd again, as it does any program there.
- **How it is found: `/dev/log`, not a kernel name** (Eelco, 2026-12-18). The kernel's last free name stays free (docs/kernel.md, Names).
  - logd registers the device with mode 0600, root's: an open of `/dev/log` is checked by the file server and passed to logd (`SYS_PASS`), as for `/dev/null`.
  - `trystd::device::serve` gives every opener the one handle 0, and logd needs a handle per open, so logd has its own receive loop. It registers the device as `serve` does (`IO_MKDEV`).
- **Its I/O-free logic** goes in a new crate, `crates/trylog`, host-tested with `cargo test`, as tryhttp is for httpd. That logic is:
  - splitting written bytes into lines;
  - stamping each line;
  - deciding when to rotate and what to delete;
  - parsing `log.` keys.

### The protocol

- **Opening `/dev/log`** gives a descriptor (`give`), one handle per open.
  - **Who may open it:** root only, by the device's mode. Every opener today is root: svcd, and init's programs such as ntpd. Anyone else is refused by the file server (`E_ACCES`).
- **`IO_LOGNAME(handle, name, len)`**, an iocall on that descriptor, names the log. It comes first, once.
  - A name is 1 to 32 characters of `[a-z0-9_-]`, and is the directory under `/var/log`.
  - A write or `IO_LOGSET` before it is `E_INVAL`, and so is a second `IO_LOGNAME`.
- **`IO_LOGSET(handle, rules)`**, an iocall on that descriptor, sets the log's rules. svcd sends it right after the open, from the service file. Once a handle, a second being `E_INVAL`: the service gets the same descriptor, and may not lift its own limits.
  - `rules` is the address of four words: `size`, `keep`, `age` and `console` (0 or 1). An iocall carries only two words, so logd copies them in.
  - `LOG_DEFAULT` (-1) for any of the four means logd's default. 0 is a value like any other: no age limit, whatever `/etc/logd` says.
  - The ranges are in Lifecycle. `console` is what `log.console` sets.
- **`IO_WRITE`** on the descriptor:
  - logd copies the bytes in, splits them at `\n`, and holds an unfinished line for that handle until its newline, or until it is closed.
  - It answers at once with `n`, whether or not the bytes are kept (Never stalling).
- **`NOTE_CLOSED`** for a handle writes any unfinished line, with no newline, and forgets the handle.
- **One writer state per log name.** Each handle holds only its own unfinished line. Lines from every handle of a name go into one file, in the order logd takes them. The rules are the name's, and the last `IO_LOGSET` sets them, so a restarted service whose old handle is still closing cannot leave two sets of rules.
- **Opening and naming never touch the file server.** They only make and name a handle. The writer thread creates `/var/log` and the log's directory when it first writes there, so a slow file server cannot stall an open.
- **Reads** are `E_BADF`: the descriptor is write-only.

### Lines on disk

```
2026-12-18T10:15:42.123Z 412 the text as written
```

- **Each line** is the UTC time logd took it (to the millisecond), the writer's process number, and the text.
- **The process number** is the process that made the write call, a child or grandchild of the service included. It separates one run of a service from the next after a restart.
- **The time is whatever the clock says.** Lines written before ntpd sets the clock carry the time the machine started with. That is accepted: the order of lines within a file is still right.
- **Bytes** are the `u8` bytes a write carries, as everywhere else in trylobite's I/O (`copy_in`). Sizes count those bytes.
- **Bytes are kept as written,** with one exception: a `\r` before the `\n` is dropped.
- **A line longer than 4096 bytes** is cut there, and the rest becomes a line of its own, marked `+` after the process number.

### Lifecycle

- **Files:** `/var/log/<name>/` holds `current`, then `1`, `2`, ... `keep`, with `1` the newest rotated file.
- **Rotation:**
  - **When:** a write that would take `current` past `size` KiB rotates first.
  - **How:** each `k` is renamed `k+1`, the highest first, then `current` becomes `1` and a new `current` is made. Then every number past `keep` is deleted.
  - **A file someone reads** cannot be deleted or renamed onto (`E_BUSY`). In this order it only stays until the next rotation, and no rename finds its name taken.
- **Deletion:**
  - **By count:** the rotation itself deletes past `keep`.
  - **By age:** a rotated file whose modification time (its last line) is older than `age` days is deleted.
  - **When age is checked:** at each rotation, and once an hour from logd's alarm, for logs opened since logd started. The rules of any other log are not known, and the defaults could delete what its own would keep.
- **A service never holds a log file.** Its descriptor names a handle of logd's, and only logd opens the files. So rotation and deletion never wait on a service, need no signal to it, and cannot leave it writing into a renamed or deleted file, which is the problem logrotate's `copytruncate` and SIGHUP exist for. A service that keeps its descriptor forever costs logd one handle.
- **Compression (later):** it will be one more step after a file becomes `1`, renaming it `1.z`. Deletion by count and by age treats `k` and `k.z` alike.
- **Defaults:** `size=64` (KiB), `keep=4`, `age=0` (no age limit). That is at most 320 KiB per log with nothing set.
- **Changing the defaults:** in `/etc/logd`, as `size=`, `keep=` and `age=` lines.
- **Ranges:**
  - `size` 1 to 65536;
  - `keep` 1 to 243;
  - `age` 0 to 3650.

  A value out of range is said on the console and the default is used.
- **Permissions:**
  - `/var/log` and each log's directory are root's, mode 0755;
  - the files are root's, mode 0640.

### Never stalling

- **The main thread replies at once.** logd's main thread only receives calls, copies bytes into a log's buffer, and replies. A writer thread drains the buffers to the files, rotating as it goes.
- **A full buffer drops whole lines and counts them.** Each log's buffer is 8 KiB. When the writer thread next writes that log, it first writes a line `logd: N lines dropped`.
- **What is still in memory is lost at power-off.** The writer thread swaps a log's buffer for an empty one, so that is up to 16 KiB of a log.
- **Running out of memory for buffers** is handled the same way, and no memory for a new log is `E_NOMEM`. logd keeps a few KiB spare for its own names and lists, since a Rust program that finds no memory ends.
- **A file server error** (disk full, say) is said once on the console. That log's lines are then dropped, and counted, until a write works again.

### svcd's part

- **Reading the keys:** `trysvc` reads the `log.` keys as svcd's own, like `svc.`, and they no longer go into the service's environment:
  - `log.size`, `log.keep` and `log.age`;
  - `log.console=1`, which also copies the lines to the console, as they were written, with no stamp. logd's writer thread does the copying, so a slow console can stall that thread but never a service;
  - `log.disabled=1`, which gives the service the console, as today.
- **Starting a service:** svcd opens the log named after the service, sends `IO_LOGSET`, and starts the service with that one descriptor as both standard output and standard error, as a terminal would be.
  - `spawn_file_as` takes no descriptors. svcd puts the log descriptor in its own 1 and 2 around the spawn, keeping its own aside and putting them back after, as `Command::spawn` already does in trystd. It then closes its copy, so that `NOTE_CLOSED` comes when the service's last holder goes.
- **If logd cannot be reached,** because `/dev/log` is not there yet when svcd starts its first services or the open fails, svcd says so on the console and gives that service the console, as today. svcd may wait a little for `/dev/log`, since init starts logd first, but it must never wait without a bound. *As built:* 2 seconds at most, once, before the first service starts, and only while `/dev/log` does not exist. A service whose name no log can have, or that is called `logd`, gets the console too.
- **If logd dies and init starts it again,** the services already running hold descriptors naming the dead logd's handles. Their writes then fail (`E_NOPROC`), and they carry on unlogged until they are restarted. Known limit, recorded in the docs. A fix (svcd reopening and handing over a new descriptor) is a follow-up.

### trystd's part

- **`trystd::log::open(name) -> io::Result<File>`** opens `/dev/log` and sends `IO_LOGNAME`, for a program that keeps its own log. This is the "register" step.
- **`trystd::log::set(&File, [size, keep, age, console])`** sends `IO_LOGSET`, which an open takes once.

### logd's own messages

- **What goes to the console:** what logd says (a bad `/etc/logd`, a file server error, dropped lines while its own log cannot be written).
- **What goes to its own log:** the same messages are also written to `/var/log/logd/` when that log can be written.

## Testing

- **`crates/trylog`, with `cargo test`:**
  - splitting and joining lines across writes;
  - the stamp format;
  - cutting long lines;
  - the rotation and deletion decisions for given sizes, counts and ages;
  - parsing the `log.` keys and `/etc/logd`.
- **Guest tests, like `tests/test_httpd.py`:**
  - a service's output lands in `/var/log/<name>/current`, stamped;
  - rotation at `size`, and deletion past `keep`;
  - an unfinished line is written on close;
  - `log.disabled=1` gives the console;
  - a non-root open of `/dev/log` is refused;
  - a write before `IO_LOGNAME` is `E_INVAL`;
  - a full buffer drops lines and counts them, without a writer stalling;
  - svcd falls back to the console when logd is absent.

## Delivery (proposed PRs)

1. **`crates/trylog`, `sbin/logd`, the protocol constants, the `/etc/init` device line, and docs.** The docs are a logd section in `docs/kernel.md` and `/dev/log` with the other devices.
2. **svcd and trysvc:** the `log.` keys, opening the log for each service, and falling back to the console.
3. **`trystd::log`,** and ntpd keeping its own log as the first user outside svcd.

## Left to the builder

- **The constant values:** the next free `IO_` values for `IO_LOGNAME` and `IO_LOGSET`.
- **Thread structure** inside logd beyond "the main thread never touches the file server".
- **The exact console wording.**

## Decided (Eelco, 2026-12-18)

- **`/dev/log`, not a kernel name.** It spends no name, reuses the device mechanism of #297, and the device's mode decides who may open it.
- **Only root opens a log** for now, by `/dev/log`'s mode 0600. Logs for other users, and under which names, can come later as a change of that mode and a naming rule.
- **Logs are readable by root only** for now: directories 0755, files 0640, all root's. A reading group can come later.
- **Option A first** (plain files), with B (a store and a reader tool) wanted eventually.
- **Compression later.**
