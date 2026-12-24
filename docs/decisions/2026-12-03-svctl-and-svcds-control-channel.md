# 2026-12-03 · svctl, and svcd's control channel

Step 3 of the service-users design (docs/superpowers/specs/
2026-12-02-svctl-design.md). An admin manages the daemons from the shell
with `svctl`, rcctl's verbs over `/etc/svc.d`, instead of editing files
and rebooting.

- **`svctl` edits the files, `svcd` runs the services.** Giving svcd
  the file verbs would put file writing, copying and key editing in the
  process root pages in at every boot, for a tool run rarely, and a bad
  call could do more to root. So svcd never writes a file: `enable`,
  `disable`, `set` and `get` are `svctl`'s, as root, under the file's own
  mode (a service file is 640 and may hold a secret, so `get` is root's
  too, with no check of svctl's), and each write is followed by a reread
  call. The price is two programs that know the file format, which is why
  `lib/rust/trysvc` exists. `tools/fs.py` is a third reader and stays
  Python; a test runs the same sample files through it and the crate and
  checks they agree.
- **One refusal, in the shared reader.** An `svc.cmd` of no words made
  svcd leave a file out but svctl write it. It is refused by `trysvc::parse`,
  on any line, so svcd, svctl and `put_services` cannot disagree about
  what a file says, and svctl does not write a file svcd would drop.
- **Process state and the file's word are two fields.** One state
  cannot say both how the process is and what the file says: a service
  started by hand whose file says off that then fails is failed and off,
  and one disabled while running is running and off. The line is
  `NAME STATE LISTED PID RESTARTS LAST`: STATE is the process
  (`disabled` is only a service that is off and has not been started
  since the files were read), LISTED what the files say. Rogue is
  derived by svctl, so svcd has no state for it, and `svctl ls on|off`
  answer from LISTED, not from a state that a failure would change.
- **Stop is a signal and an alarm, not a held call.** SIGTERM, SIGKILL
  after `GRACE` (3,000,000 ticks), from svcd's one alarm, always set to
  the earliest deadline. svcd keeps no list of waiting callers, so
  `svctl stop` and `restart` poll the status and say so when the service
  is still stopping after `GRACE` and 2,000,000 more. A second stop, or a
  reread, changes nothing about a stop in progress. A stopped service is
  not started again until asked; a restart always starts it, a rogue too.
- **A start's answer says whether it started.** svcd answered 0 to a
  start whatever `start()` did, so `svctl start` of a program that is not
  there exited 0 and said nothing, and a start of a stopping service (which
  ends stopped) did too. Now a start that leaves the service failed answers
  `SVC_NOSTART` plus the error, and a stopping one `E_BUSY`; svctl says
  `did not start: WHY` or `is stopping` and exits 1. The error is offset,
  not sent bare, because the bare one collides with svcd's own refusals: a
  missing program is `E_NOENT`, which already means "no such service", and
  svctl cannot tell the two apart from one number. Only a start a call asked
  for is answered; a service started again after a fault has no caller, and
  is said on the console.
- **A reread adds, never starts or stops.** New services are added
  unstarted, new settings apply at the next start, a running service
  whose file is gone or off keeps running as a rogue. A service started
  by hand whose file says off is retried on a fault like any other, since
  svcd has no reason to treat it otherwise; one whose file is gone is
  dropped when it ends unasked.
- **Services ship off, in `/usr/share/svc`.** The repository keeps one
  copy of each, each `svc.disabled=1`, and the build enables dhcp and sshd
  (the Makefile's `ENABLED`) the way `svctl enable` would, byte for byte
  (`enable_text`, pinned by a test). `etc/svc.d` left the repository.
  Naming a service `svctl` cannot reach by file (a name past `NAME_MAX`,
  one with a space, one of `/etc/init`'s programs) is refused before svcd
  is asked.
- **A temporary file of the run's own.** svctl wrote through one fixed
  name in `/etc/svc.d`, so two root edits at once could delete each
  other's file or put one service's text under another's group. It now
  writes `.svctl.` and its process number, made new at mode 600 (a name
  that svcd's `valid_name` keeps out of its list, and short enough for a
  service name at the limit). A file left by a killed run is not taken: a
  run with that number fails on it, naming it, and the admin removes it.
  Running svctl again gets another number (process numbers are handed out
  round robin, `free_slot` in `kernel/rust/trykern/src/mm.rs`), so the
  leftover blocks nothing until the table has wrapped round to its number.
- **Names.** `svc` takes the 8th of the kernel's 9 names (docs/kernel.md,
  Names): one is left.

Measured on 2026-12-03, by the method of "svcd's boot, measured" in
[svcd: daemons as their own
users](2026-12-01-svcd-daemons-as-their-own-users.md) (exact counts from
detrytus `--stats`, one hart unless it says three, the init test's disk:
the repository's `/etc/init`, the shell asleep until svcd was done, so
`sleep 6000000` then `exit`). Both columns were built and measured the
same day: origin/main at 71ffdff (small files inline, the file server's
stack mapped at boot; no svctl), and this branch rebased onto it. "4
files" is the old repository's `/etc/svc.d` (dhcp and sshd on, telnetd
and httpd off) and so like for like; "2 files" is what `make` and
`repository_services()` build now (the two enabled files; the other two
sit in `/usr/share/svc`, which svcd never reads).

| | 71ffdff | the svctl branch |
|---|---|---|
| svcd's program file (`built` for `sbin/svcd.rs`) | 35,361 trytes | 41,914 |
| svcd's image pages | 3 | 3 |
| `sbin/svctl.rs` file, pages | none | 37,868, 3 |
| boot, 4 files | 9,231,211 | 9,422,004 |
| boot, 2 files | not built | 8,596,313 |
| boot, 2 files, three harts | 8,438,936 (4 files) | 7,819,482 |
| the same boot without svcd in `/etc/init` | 4,407,545 | 4,405,187 |
| the init test's session, 4 files | 11,599,756 | 11,796,329 |
| the init test's session, 2 files | not built | 10,974,487 |
| the same, three harts (2 files on the branch) | 7,798,382 (4 files) | 9,256,094 |
| the session without svcd in `/etc/init` | 6,709,732 | 6,705,191 |
| the AGENTS.md example, fresh `make BLOCKS=243` disk | 15,855,496 | 15,248,114 |
| the same with `/sbin/svcd` left out of `/etc/init` | 10,924,284 | 10,964,550 |

(The example without svcd is the same fresh disk with `/etc/init`
replaced by `tools/fs.py put`. AGENTS.md before this change said
15,837,191 for the base, taken at an earlier commit: the spread between
commits is a few thousand steps, and a rerun of one disk is a dozen. A
disk run twice is cheaper the second time, no access time left to
commit, so each figure is of a fresh copy.)

Before #155 and #156 the same comparison against ac6ca89 gave svcd
35,361 trytes there and 41,830 here, 4-file boot 8,605,343 against
8,692,166 and session 10,926,577 against 11,021,016; the method was
checked then by rebuilding ac6ca89 (8,605,343 where [svcd: daemons as
their own users](2026-12-01-svcd-daemons-as-their-own-users.md) has
8,605,347).

So svcd grew by 6,553 trytes (19%) for the channel, the reread and the
review fixes, and its boot, like for like, by 190,793 steps (2.1%; it
was 1.0% before #155 and #156, and why it grew was not looked into). It
took no page more: measured 2026-12-03 from the program files the build
makes (`built`, the header's image size, by the kernel's own rule in
`spawn_file`, `kernel/rust/trykern/src/mm.rs`: the first page holds
`EXEC_LOW` = 9,843 trytes of image and each page after it `PAGE` =
19,683), svcd's image is 3 pages on both (35,355 and 41,908 trytes of
image) and svctl's 3 (37,862), so a fourth page begins past 49,209
trytes of image, 7,301 more than svcd's now. That counts the image
alone, not the stack or heap pages a running process adds, which `ps`
shows with it. What makes the shipped boot cheaper is that `/etc/svc.d`
now holds the two enabled files and svcd never lists, stats or reads
`/usr/share/svc`: 825,691 steps fewer in the boot and 821,842 in the
session, on one hart, than the same branch with four files (a first read
of a file is about 274,000 steps, a stat about 90,000, as
[svcd: daemons as their own users](2026-12-01-svcd-daemons-as-their-own-users.md)
measured). The 3-hart session went the other way, 9,256,094 where the base
had 7,798,382, while the 3-hart boot with the sleep fell (8,438,936 to
7,819,482), so it is the session's, not the boot's. It is in no budget.
A guess, not tested: on three harts the session ends when the shell
does, so how much of svcd's work has been done by then moves with how
long svcd's own boot takes.

`svctl disable dhcp` cost about 4,210,000 steps on one hart beyond the
same run without it, 2,880,000 more than `svctl ls on` (a spawn and a
directory read, 1,330,000): a file write, a rename, a chown and a chmod
through the file server, and a reread, not broken down further. That was
measured at ac6ca89 plus this branch, before #155, and not repeated. The
grace is 3,000,000 ticks, and how steps and ticks compare was not
measured, so whether this is "about the grace" is open; a script that
disables and then checks should not assume it is quick.

`SESSION_STEPS` (13,000,000) is 18% over the 2-file session (15.6% of
the budget) and the AGENTS.md budget (18,000,000) 18% over its example
(15.3% of it); neither is raised. The base was already thinner: 12% and
14% over (11% and 12% of the budgets).
