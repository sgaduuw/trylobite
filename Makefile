# Build a disk for the shell and boot it.
#
#   make           disk.img: a bootable filesystem with the kernel (shell.s)
#                  in its boot blocks, every program of bin/ in /bin, of
#                  sbin/ in /sbin, and etc/init, what init starts, and
#                  etc/passwd, etc/group and etc/shadow (mode 600), the
#                  users, groups and password hashes, in /etc; usr/share/svc,
#                  the services that ship (off, mode 644), in /usr/share/svc,
#                  with ENABLED of them in /etc/svc.d for sbin/svcd to start
#                  (root's, each in its user's group, mode 640, without
#                  svc.disabled); var/www, httpd's default site (root's,
#                  755 and 644), in /var/www; and kernel/trykern.s,
#                  kernel/kernel-tryst.s,
#                  servers/fsd/fsd-tryst.s, servers/diskd/diskd-tryst.s,
#                  servers/netd/netd-tryst.s, servers/ipd/ipd-tryst.s,
#                  servers/piped/piped-tryst.s,
#                  servers/consd/consd-tryst.s and
#                  servers/init/init-tryst.s, the compiled parts of the
#                  kernel, of the file, disk, network, IP, pipe and
#                  console servers, and of init
#   make kernel    kernel/trykern.s and kernel/kernel-tryst.s, the kernel's
#                  Rust and Tryst (tools/kernel.py), which checks that
#                  their calls fit the kernel's stack, and
#                  servers/fsd/fsd-tryst.s, servers/diskd/diskd-tryst.s,
#                  servers/netd/netd-tryst.s, servers/ipd/ipd-tryst.s,
#                  servers/piped/piped-tryst.s,
#                  servers/consd/consd-tryst.s and
#                  servers/init/init-tryst.s, the file, disk, network,
#                  IP, pipe and console servers and init in Tryst
#                  (tryst/fsd and so on, tools/server.py), which each
#                  one's own .s in servers/ includes, then assemble demo.s and
#                  say how much room the kernel's code and data have left
#                  (tools/room.py): a kernel that has outgrown its pages
#                  fails here
#   make run       boot disk.img: detrytus' boot ROM loads the kernel from
#                  it (NET=user by default)
#   make benchmark time the emulator sorting 10,000 lines on disk.img
#   make fsbench   count the file server's steps on #201's workloads (a
#                  2,000-entry create, ls of 2,000 entries, 1,000 lookups),
#                  each net of a boot, on a disk of their own (tools/fsbench.py)
#   make httpbench measure httpd under concurrent load from the host, on a copy
#                  of disk.img with httpd and dhcp enabled and a fixed file set
#                  (tools/httpbench.py: HTTPBENCH has its options)
#                  huge1 and huge4 (150 MiB, opt-in) need a disk of BLOCKS=8400
#                  or more, which they say if it has none: make BLOCKS=8400
#                  DISK=disk-huge.img httpbench HTTPBENCH="--workload huge1"
#   make tryst     tryst/tryfs/layout.tst, include/layout.s's numbers for the
#                  Tryst tree (tools/layout-tst), the tree's five test
#                  images, tryst/tryfs/tests.dti, sweeps_image.dti,
#                  model_image.dti, power_image.dti and
#                  reserve_image.dti (detrytus tryst --test), its
#                  programs that must panic, panic_*.dti, and the file,
#                  disk, network, IP, pipe and console servers' and init's,
#                  tryst/fsd/tests.dti, tryst/diskd/tests.dti,
#                  tryst/netd/tests.dti, tryst/ipd/tests.dti,
#                  tryst/piped/tests.dti, tryst/consd/tests.dti and
#                  tryst/init/tests.dti, and the log server's,
#                  sbin/logd/tests.dti
#   make tryst-test run those on the emulator: the port of crates/tryfs to
#                  Tryst, its tests carried from the Rust (tryst/tryfs/lib.tst),
#                  each program that must panic (tools/tryst-panics), and the
#                  Tryst servers' and init's tests (tryst/fsd/tests.tst,
#                  tryst/diskd/tests.tst, tryst/netd/tests.tst,
#                  tryst/ipd/tests.tst, tryst/piped/tests.tst,
#                  tryst/consd/tests.tst and tryst/init/tests.tst), and
#                  the log server's (sbin/logd/tests.tst);
#                  make -j runs the images side by side. And check that
#                  every Rust test is carried or listed in
#                  tryst/tryfs/STAGE3.md (tools/tryst-carried).
#                  make tryst-test-long and make tryst-test-rest are its
#                  two halves, a CI job each
#   make tryst-escape check that tryst/tryfs/escape.tst is what
#                  tools/escape-tst.rs writes (needs rustc)
#   make clean     remove disk.img, kernel/trykern.s, kernel/kernel-tryst.s,
#                  any servers/*/*-rust.s an older checkout built,
#                  servers/fsd/fsd-tryst.s,
#                  servers/diskd/diskd-tryst.s, servers/netd/netd-tryst.s,
#                  servers/ipd/ipd-tryst.s, servers/piped/piped-tryst.s,
#                  servers/consd/consd-tryst.s, servers/init/init-tryst.s,
#                  and the Tryst tree's layout.tst, images and escape-tst,
#                  and tryst/fsd/tests.s and the six servers' and init's
#                  tests.dti
#   make clean-rust remove this checkout's Rust build directories in the
#                  temporary directory (1.9 GB: run it before removing a
#                  worktree; tools/clean-rust)
#
# The kernel is on the disk: tools/fs.py new --boot puts shell.s's RAM
# pages in blocks that block 0's boot record names, and detrytus run
# --disk with no program boots them. The shell runs the programs it finds
# in /bin. Loading the kernel as a file still works, and runs this
# disk's programs the same way:
#
#   detrytus run shell.s --disk disk.img
#
# disk.img is rebuilt from
# scratch when a program or library changes, losing what sessions wrote
# to it; copy it first to keep that.
#
# BENCH passes options to the benchmark's detrytus run (BENCH=--no-jit),
# and to fsbench's (BENCH="--seed 7"). HTTPBENCH is httpbench's own options
# (HTTPBENCH="--rounds 7 --config a= --config b='--threads' -- --no-jit").
# BLOCKS sets the disk's size in blocks (the build needs at least 142:
# measured 2026-12-04 with 6 kernel code pages, where 141 failed, against
# 139 on main before it, 6714400, where 138 failed: the kernel's boot
# blocks grew by 3. 134 at format 6 on 2026-12-02, where 133 failed;
# small files kept inline need no block of their own,
# docs/filesystem.md), DISK its file
# name, and NET the network (user, loop, udp:LOCAL,PEER, or empty for
# none). RAM_PAGES gives make run that many pages of RAM instead of
# detrytus' default (59,049). FSD_CHECKS=1 (any value but none) builds the
# file server and the kernel's Tryst with their debug asserts (--checks to
# tools/server.py and tools/kernel.py), which a build without leaves out
# entirely; FSD_CHECKS=1 uv run pytest tests against those too. Building
# the Rust programs needs rustup, which installs the Rust that rust-toolchain.toml pins
# (tools/toolchain.py), and so does the kernel: build kernel/trykern.s,
# servers/fsd/fsd-tryst.s, servers/diskd/diskd-tryst.s,
# servers/netd/netd-tryst.s, servers/ipd/ipd-tryst.s,
# servers/piped/piped-tryst.s, servers/consd/consd-tryst.s and
# servers/init/init-tryst.s (make kernel) before assembling shell.s or
# demo.s.
# tools/fs.py builds tools/rust/tryfs, the host's disk tool, with cargo,
# and stamps what it makes 2026-01-01 (TRYFS_TIME, #304): the same tree
# builds the same disk.img on any day.

BLOCKS ?= 243
DISK ?= disk.img
NET ?= user
RAM_PAGES ?=
FSD_CHECKS ?=

KERNEL_RUST := kernel/trykern.s
KERNEL_TRYST := kernel/kernel-tryst.s
KERNEL_SOURCES := $(shell find kernel/rust -type f -not -path '*/target/*') crates/trystd/build.rs include/layout.s
FSD_TRYST := servers/fsd/fsd-tryst.s
DISKD_TRYST := servers/diskd/diskd-tryst.s
NETD_TRYST := servers/netd/netd-tryst.s
IPD_TRYST := servers/ipd/ipd-tryst.s
PIPED_TRYST := servers/piped/piped-tryst.s
CONSD_TRYST := servers/consd/consd-tryst.s
INIT_TRYST := servers/init/init-tryst.s
# What tools/kernel.py and tools/server.py share.
BUILD_TOOLS := tools/build.py tools/stack.py
# What the kernel image takes of the servers and init: each one's Tryst.
SERVERS_BUILT := $(FSD_TRYST) $(DISKD_TRYST) $(NETD_TRYST) $(IPD_TRYST) $(PIPED_TRYST) $(CONSD_TRYST) $(INIT_TRYST)

# One directory a program, named as the program is on the disk, with its
# main file in it (bin/cp/main.tst is /bin/cp). tools/fs.py says which
# file that is where there are two (program_sources).
PROGRAMS := $(shell tools/fs.py programs bin)
# The system's programs: daemons that /etc/init starts, and tools for
# running the machine (fsck, ifconfig). They go in /sbin.
SYSTEM := $(shell tools/fs.py programs sbin)
# The modules beside a program's main file, such as bin/sh/'s.
MODULES := $(shell find bin sbin -mindepth 2 -type f \( -name "*.rs" -o -name "*.tst" \))
# What a program can include, import or link against.
SOURCES := $(shell find lib crates include tryst/octets tryst/tryssh tryst/trystd -type f -not -path '*/target/*') \
	$(wildcard tryst/tryfs/*.tst) tryst/tryfs/layout.tst
# What the kernel on the disk is built from.
BOOT_SOURCES := shell.s $(wildcard firmware/*.s kernel/*.s servers/*/*.s examples/*.s) $(KERNEL_RUST) $(KERNEL_TRYST) $(SERVERS_BUILT)

.PHONY: all disk kernel run benchmark fsbench tryst tryst-test tryst-test-long tryst-test-rest tryst-run-tests tryst-run-sweeps tryst-run-model tryst-run-power tryst-run-reserve tryst-run-panics tryst-run-fsd tryst-run-diskd tryst-run-netd tryst-run-ipd tryst-run-piped tryst-run-consd tryst-run-init tryst-run-logd tryst-run-httpd tryst-run-sshd tryst-run-octets tryst-carried tryst-escape clean clean-rust FORCE

all: disk kernel

disk: $(DISK)

kernel: $(KERNEL_RUST) $(KERNEL_TRYST) $(SERVERS_BUILT)
	tools/room.py

$(KERNEL_RUST): $(KERNEL_SOURCES) $(BUILD_TOOLS) tools/kernel.py detrytus.rev
	tools/kernel.py -o $@

# The services ship off, in /usr/share/svc; the build enables these in
# /etc/svc.d (svctl enable does the same on a running machine).
SERVICES := $(sort $(wildcard usr/share/svc/*))
ENABLED := dhcp sshd

# /var/www, which httpd serves when no wwwroot says otherwise.
WWW := $(shell find var/www -type f)

$(DISK): Makefile $(PROGRAMS) $(SYSTEM) $(MODULES) $(SOURCES) $(BOOT_SOURCES) etc/init etc/passwd etc/group etc/shadow $(SERVICES) $(WWW) detrytus.rev tools/fs.py $(shell find tools/rust -type f -not -path '*/target/*')
	tools/fs.py new $@.tmp $(BLOCKS) $(PROGRAMS) $(SYSTEM) --boot shell.s
	tools/fs.py mkdir $@.tmp etc
	tools/fs.py put $@.tmp etc/init etc/init
	tools/fs.py put $@.tmp etc/passwd etc/passwd
	tools/fs.py put $@.tmp etc/group etc/group
	tools/fs.py put $@.tmp etc/shadow etc/shadow
	tools/fs.py chmod $@.tmp 600 etc/shadow
	tools/fs.py services $@.tmp usr/share/svc $(ENABLED)
	tools/fs.py www $@.tmp var/www
	mv $@.tmp $@

run: $(DISK)
	detrytus run $(if $(RAM_PAGES),--ram-pages $(RAM_PAGES)) --disk $(DISK) $(if $(NET),--net $(NET))

benchmark: $(DISK) $(KERNEL_RUST) $(KERNEL_TRYST)
	tools/benchmark.py $(DISK) $(BENCH)

fsbench: $(KERNEL_RUST) $(KERNEL_TRYST) $(SERVERS_BUILT)
	tools/fsbench.py -- $(BENCH)

httpbench: $(DISK)
	tools/httpbench.py $(DISK) $(HTTPBENCH)

# The Tryst tree: crates/tryfs ported to Tryst (tryst/tryfs/lib.tst says
# how far). A module's paths start at its root, so a root and its `mod`s
# are one test image, whose tests run in the order of the `mod`s. There
# are five: lib.tst's; sweeps_image.tst's, tests.rs's two sweeps;
# model_image.tst's, model_tests.rs's random calls; power_image.tst's,
# power.rs's script cut at every write; and reserve_image.tst's, the
# reserve's sizing on a 7,000-block disk. Apart so that make -j runs them
# side by side, each no longer than the sweeps, the longest. Each run's
# budget is in steps, past detrytus' default 10 million for a scripted
# run, from detrytus --stats (2026-12-23, at detrytus.rev 4b53dc1), with
# about a fifth to spare, so a test that runs away fails on it:
# TRYST_STEPS for 40,420,108,289 steps, TRYST_SWEEP_STEPS for
# 61,890,673,279, TRYST_MODEL_STEPS for 43,185,069,415, TRYST_POWER_STEPS
# for 39,573,466,182 and TRYST_RESERVE_STEPS for 26,932,369,702 (two to
# four minutes each, run together).
TRYST_TRYFS := tryst/tryfs
TRYST_LAYOUT := $(TRYST_TRYFS)/layout.tst
TRYST_SOURCES := $(filter-out $(TRYST_LAYOUT),$(wildcard $(TRYST_TRYFS)/*.tst))
# Each image's root, its image and its budget. TRYST_ROOTS are the roots
# the images are built from, which tools/tryst-carried checks every test
# module is in.
TRYST_TESTS_ROOT := $(TRYST_TRYFS)/lib.tst
TRYST_TESTS := $(TRYST_TRYFS)/tests.dti
TRYST_STEPS := 48500000000
TRYST_SWEEPS_ROOT := $(TRYST_TRYFS)/sweeps_image.tst
TRYST_SWEEPS := $(TRYST_TRYFS)/sweeps_image.dti
TRYST_SWEEP_STEPS := 74500000000
TRYST_MODEL_ROOT := $(TRYST_TRYFS)/model_image.tst
TRYST_MODEL := $(TRYST_TRYFS)/model_image.dti
TRYST_MODEL_STEPS := 52000000000
TRYST_POWER_ROOT := $(TRYST_TRYFS)/power_image.tst
TRYST_POWER := $(TRYST_TRYFS)/power_image.dti
TRYST_POWER_STEPS := 47500000000
TRYST_RESERVE_ROOT := $(TRYST_TRYFS)/reserve_image.tst
TRYST_RESERVE := $(TRYST_TRYFS)/reserve_image.dti
TRYST_RESERVE_STEPS := 32500000000
TRYST_ROOTS := $(TRYST_TESTS_ROOT) $(TRYST_SWEEPS_ROOT) $(TRYST_MODEL_ROOT) $(TRYST_POWER_ROOT) $(TRYST_RESERVE_ROOT)
# Programs that must panic, standing for Rust #[should_panic] tests,
# which a Tryst test cannot be: each panic_*.tst is built as a program
# and run by tools/tryst-panics, which says what passes.
TRYST_PANIC_SOURCES := $(wildcard $(TRYST_TRYFS)/panic_*.tst) $(wildcard tryst/octets/panic_*.tst)
TRYST_PANICS := $(TRYST_PANIC_SOURCES:.tst=.dti)

# The kernel's Tryst: tryst/kernel as a section of the kernel's code, with
# its debug asserts with FSD_CHECKS, as the file server below. Its rule also
# checks the kernel's stack, through the Rust and the Tryst, whose frames
# the assembly calls, so it runs again when any of them changes.
KERNEL_CHECKED := $(if $(findstring Built with --checks: the debug asserts are in.,$(shell head -n 1 $(KERNEL_TRYST) 2>/dev/null)),1)
ifneq ($(KERNEL_CHECKED),$(if $(FSD_CHECKS),1))
$(KERNEL_TRYST): FORCE
endif
$(KERNEL_TRYST): $(wildcard tryst/kernel/*.tst) $(TRYST_LAYOUT) $(KERNEL_RUST) $(filter-out $(KERNEL_RUST) $(KERNEL_TRYST),$(wildcard kernel/*.s)) $(BUILD_TOOLS) tools/kernel.py detrytus.rev
	tools/kernel.py --tryst$(if $(FSD_CHECKS), --checks) -o $@

# The file server: tryst/fsd as a section of the kernel image
# (tools/server.py), with the Tryst tryfs it names, and its debug asserts
# with FSD_CHECKS. A section built with them says so on its first line
# (tools/server.py's CHECKS_LINE), so one built the other way, by make or
# by pytest, is built again rather than taken as up to date.
FSD_CHECKED := $(if $(findstring Built with --checks: the debug asserts are in.,$(shell head -n 1 $(FSD_TRYST) 2>/dev/null)),1)
ifneq ($(FSD_CHECKED),$(if $(FSD_CHECKS),1))
$(FSD_TRYST): FORCE
endif
$(FSD_TRYST): $(wildcard tryst/fsd/*.tst) $(TRYST_SOURCES) $(TRYST_LAYOUT) $(BUILD_TOOLS) tools/server.py detrytus.rev
	tools/server.py --server fsd$(if $(FSD_CHECKS), --checks) -o $@

# The kernel calls the Tryst servers share, a crate their sections name.
TRYST_TRYSRV := $(wildcard tryst/trysrv/*.tst)

# The disk server: tryst/diskd as a section of the kernel image.
$(DISKD_TRYST): $(wildcard tryst/diskd/*.tst) $(TRYST_TRYSRV) $(TRYST_LAYOUT) $(BUILD_TOOLS) tools/server.py detrytus.rev
	tools/server.py --server diskd -o $@

# The disk server's tests (tryst/diskd/tests.tst): the modules that need
# no kernel, so no host file. 8,665 steps, 2026-12-23.
TRYST_DISKD_TESTS := tryst/diskd/tests.dti
TRYST_DISKD_STEPS := 10500

$(TRYST_DISKD_TESTS): $(wildcard tryst/diskd/*.tst) $(TRYST_LAYOUT) detrytus.rev
	detrytus tryst --test tryst/diskd/tests.tst --crate layout=$(TRYST_LAYOUT) -o $@

# The network server: tryst/netd as a section of the kernel image.
$(NETD_TRYST): $(wildcard tryst/netd/*.tst) $(TRYST_TRYSRV) $(TRYST_LAYOUT) $(BUILD_TOOLS) tools/server.py detrytus.rev
	tools/server.py --server netd -o $@

# The network server's tests (tryst/netd/tests.tst), as the disk server's.
# 286,849 steps, 2026-12-23, most of them the queue held against a lap of
# every slot.
TRYST_NETD_TESTS := tryst/netd/tests.dti
TRYST_NETD_STEPS := 345000

$(TRYST_NETD_TESTS): $(wildcard tryst/netd/*.tst) $(TRYST_LAYOUT) detrytus.rev
	detrytus tryst --test tryst/netd/tests.tst --crate layout=$(TRYST_LAYOUT) -o $@

# The IP server: tryst/ipd as a section, as the network server is;
# servers/ipd/ipd.s is its host and includes it.
$(IPD_TRYST): $(wildcard tryst/ipd/*.tst) $(TRYST_TRYSRV) $(TRYST_LAYOUT) $(wildcard tryst/octets/*.tst) $(BUILD_TOOLS) tools/server.py detrytus.rev
	tools/server.py --server ipd -o $@

# The IP server's tests (tryst/ipd/tests.tst): the modules that need no
# kernel: the frames', the heap's, ARP's cache (arp_cache.tst), IPv4's
# numbers (ipv4.tst), UDP's table (ports.tst), a connection's (tcb.tst)
# and the held calls' table (calls.tst), with time.tst built in for
# them (it has no tests of its own). 635,710 steps, 2026-12-24.
TRYST_IPD_TESTS := tryst/ipd/tests.dti
TRYST_IPD_STEPS := 763000

$(TRYST_IPD_TESTS): $(wildcard tryst/ipd/*.tst) $(TRYST_TRYSRV) $(TRYST_LAYOUT) $(wildcard tryst/octets/*.tst) detrytus.rev
	detrytus tryst --test tryst/ipd/tests.tst --crate layout=$(TRYST_LAYOUT) --crate trysrv=tryst/trysrv/lib.tst --crate octets=tryst/octets/lib.tst -o $@

# The pipe server: tryst/piped as a section of the kernel image.
$(PIPED_TRYST): $(wildcard tryst/piped/*.tst) $(TRYST_TRYSRV) $(TRYST_LAYOUT) $(BUILD_TOOLS) tools/server.py detrytus.rev
	tools/server.py --server piped -o $@

# The pipe server's tests (tryst/piped/tests.tst), as the disk server's.
# 1,226,446 steps, 2026-12-24, most of them trytes through a pipe one by one.
TRYST_PIPED_TESTS := tryst/piped/tests.dti
TRYST_PIPED_STEPS := 1480000

$(TRYST_PIPED_TESTS): $(wildcard tryst/piped/*.tst) $(TRYST_LAYOUT) detrytus.rev
	detrytus tryst --test tryst/piped/tests.tst --crate layout=$(TRYST_LAYOUT) -o $@

# The console server: tryst/consd as a section of the kernel image.
$(CONSD_TRYST): $(wildcard tryst/consd/*.tst) $(TRYST_TRYSRV) $(TRYST_LAYOUT) $(BUILD_TOOLS) tools/server.py detrytus.rev
	tools/server.py --server consd -o $@

# The console server's tests (tryst/consd/tests.tst), as the disk server's.
# 292,353 steps, 2026-12-24, most of them the reads there are, counted.
TRYST_CONSD_TESTS := tryst/consd/tests.dti
TRYST_CONSD_STEPS := 351000

$(TRYST_CONSD_TESTS): $(wildcard tryst/consd/*.tst) $(TRYST_LAYOUT) detrytus.rev
	detrytus tryst --test tryst/consd/tests.tst --crate layout=$(TRYST_LAYOUT) -o $@

# init: tryst/init as a section of the kernel image.
$(INIT_TRYST): $(wildcard tryst/init/*.tst) $(TRYST_TRYSRV) $(TRYST_LAYOUT) $(BUILD_TOOLS) tools/server.py detrytus.rev
	tools/server.py --server init -o $@

# init's tests (tryst/init/tests.tst), as the disk server's.
# 249,993 steps, 2026-12-24, most of them reading a file cut in pieces of
# each size.
TRYST_INIT_TESTS := tryst/init/tests.dti
TRYST_INIT_STEPS := 300000

$(TRYST_INIT_TESTS): $(wildcard tryst/init/*.tst) $(TRYST_LAYOUT) detrytus.rev
	detrytus tryst --test tryst/init/tests.tst --crate layout=$(TRYST_LAYOUT) -o $@

# The log server's tests (sbin/logd/tests.tst): the modules that need no
# kernel. The server itself is a program of the disk, which tools/fs.py
# builds. 40,421,518 steps, 2026-12-26.
TRYST_LOGD_TESTS := sbin/logd/tests.dti
TRYST_LOGD_STEPS := 48500000

$(TRYST_LOGD_TESTS): $(wildcard sbin/logd/*.tst) $(wildcard tryst/trystd/*.tst) $(wildcard tryst/octets/*.tst) $(TRYST_LAYOUT) detrytus.rev
	detrytus tryst --test sbin/logd/tests.tst --crate layout=$(TRYST_LAYOUT) --crate trystd=tryst/trystd/lib.tst --crate octets=tryst/octets/lib.tst -o $@

# The web server's (sbin/httpd/tests.tst), in the same way. Its RAM is held to 300
# pages, so that a body never freed runs out of it. 196,504,202 steps,
# 2026-12-31.
TRYST_HTTPD_TESTS := sbin/httpd/tests.dti
TRYST_HTTPD_STEPS := 236000000

$(TRYST_HTTPD_TESTS): $(wildcard sbin/httpd/*.tst) $(wildcard tryst/trystd/*.tst) $(wildcard tryst/octets/*.tst) $(TRYST_LAYOUT) detrytus.rev
	detrytus tryst --test sbin/httpd/tests.tst --crate layout=$(TRYST_LAYOUT) --crate trystd=tryst/trystd/lib.tst --crate octets=tryst/octets/lib.tst -o $@

# The secure shell server's (sbin/sshd/tests.tst), in the same way.
# 619,468 steps, 2026-12-31.
TRYST_SSHD_TESTS := sbin/sshd/tests.dti
TRYST_SSHD_STEPS := 750000

$(TRYST_SSHD_TESTS): $(wildcard sbin/sshd/*.tst) $(wildcard tryst/tryssh/*.tst) $(wildcard tryst/trystd/*.tst) $(wildcard tryst/octets/*.tst) $(TRYST_LAYOUT) detrytus.rev
	detrytus tryst --test sbin/sshd/tests.tst --crate layout=$(TRYST_LAYOUT) --crate trystd=tryst/trystd/lib.tst --crate tryssh=tryst/tryssh/lib.tst --crate octets=tryst/octets/lib.tst -o $@

# The octet crate's tests (tryst/octets): fields, the 32-bit value and
# the checksum. 9,311,530 steps, 2026-12-24, most of them the round trip
# of every two-octet field and the checksum against RFC 1071's sum. Its
# panic_*.tst programs run with tryfs's (tryst-run-panics).
TRYST_OCTETS_TESTS := tryst/octets/tests.dti
TRYST_OCTETS_STEPS := 11200000

$(TRYST_OCTETS_TESTS): $(wildcard tryst/octets/*.tst) detrytus.rev
	detrytus tryst --test tryst/octets/lib.tst -o $@

# The file server's tests (tryst/fsd/tests.tst): its modules but the
# root, compiled to assembly and assembled with tryst/fsd/host.s, which
# stands in for what they take of servers/fsd/fsd.s. Its budget, from
# detrytus --stats as the others' (60,593,101 steps, 2026-12-22), with
# about a fifth to spare.
TRYST_FSD := tryst/fsd
TRYST_FSD_ROOT := $(TRYST_FSD)/tests.tst
TRYST_FSD_ASM := $(TRYST_FSD)/tests.s
TRYST_FSD_TESTS := $(TRYST_FSD)/tests.dti
TRYST_FSD_STEPS := 73000000

$(TRYST_FSD_ASM): $(wildcard $(TRYST_FSD)/*.tst) $(TRYST_SOURCES) $(TRYST_LAYOUT) detrytus.rev
	detrytus tryst --test $(TRYST_FSD_ROOT) --crate tryfs=$(TRYST_TESTS_ROOT) -S -o $@

$(TRYST_FSD_TESTS): $(TRYST_FSD_ASM) $(TRYST_FSD)/host.s include/layout.s servers/fsd/fs_tcopy.s
	detrytus asm $(TRYST_FSD)/host.s -o $@

tryst: $(TRYST_TESTS) $(TRYST_SWEEPS) $(TRYST_MODEL) $(TRYST_POWER) $(TRYST_RESERVE) $(TRYST_PANICS) $(TRYST_FSD_TESTS) $(TRYST_DISKD_TESTS) $(TRYST_NETD_TESTS) $(TRYST_IPD_TESTS) $(TRYST_PIPED_TESTS) $(TRYST_CONSD_TESTS) $(TRYST_INIT_TESTS) $(TRYST_LOGD_TESTS) $(TRYST_HTTPD_TESTS) $(TRYST_SSHD_TESTS) $(TRYST_OCTETS_TESTS)

$(TRYST_LAYOUT): include/layout.s tools/layout-tst tools/fs.py
	tools/layout-tst $@

$(TRYST_TESTS): $(TRYST_SOURCES) $(TRYST_LAYOUT) detrytus.rev
	detrytus tryst --test $(TRYST_TESTS_ROOT) -o $@

$(TRYST_SWEEPS): $(TRYST_SOURCES) $(TRYST_LAYOUT) detrytus.rev
	detrytus tryst --test $(TRYST_SWEEPS_ROOT) -o $@

$(TRYST_MODEL): $(TRYST_SOURCES) $(TRYST_LAYOUT) detrytus.rev
	detrytus tryst --test $(TRYST_MODEL_ROOT) -o $@

$(TRYST_POWER): $(TRYST_SOURCES) $(TRYST_LAYOUT) detrytus.rev
	detrytus tryst --test $(TRYST_POWER_ROOT) -o $@

$(TRYST_RESERVE): $(TRYST_SOURCES) $(TRYST_LAYOUT) detrytus.rev
	detrytus tryst --test $(TRYST_RESERVE_ROOT) -o $@

$(TRYST_PANICS): %.dti: %.tst $(TRYST_SOURCES) $(wildcard tryst/octets/*.tst) $(TRYST_LAYOUT) detrytus.rev
	detrytus tryst $< -o $@

# The runs of tryst-test, and for CI its halves of about the same steps, a
# job each: tryst-test-long is the longest image and one more, and
# tryst-test-rest every other run, so that a new one is in it unasked.
TRYST_RUNS := tryst-run-tests tryst-run-sweeps tryst-run-model tryst-run-power tryst-run-reserve tryst-run-panics tryst-run-fsd tryst-run-diskd tryst-run-netd tryst-run-ipd tryst-run-piped tryst-run-consd tryst-run-init tryst-run-logd tryst-run-httpd tryst-run-sshd tryst-run-octets tryst-carried
TRYST_LONG := tryst-run-sweeps tryst-run-tests

tryst-test: $(TRYST_RUNS)

tryst-test-long: $(TRYST_LONG)

tryst-test-rest: $(filter-out $(TRYST_LONG),$(TRYST_RUNS))

tryst-run-tests: $(TRYST_TESTS)
	detrytus run --max-steps $(TRYST_STEPS) $(TRYST_TESTS)

tryst-run-sweeps: $(TRYST_SWEEPS)
	detrytus run --max-steps $(TRYST_SWEEP_STEPS) $(TRYST_SWEEPS)

tryst-run-model: $(TRYST_MODEL)
	detrytus run --max-steps $(TRYST_MODEL_STEPS) $(TRYST_MODEL)

tryst-run-power: $(TRYST_POWER)
	detrytus run --max-steps $(TRYST_POWER_STEPS) $(TRYST_POWER)

tryst-run-reserve: $(TRYST_RESERVE)
	detrytus run --max-steps $(TRYST_RESERVE_STEPS) $(TRYST_RESERVE)

tryst-run-panics: $(TRYST_PANICS)
	tools/tryst-panics $(TRYST_PANIC_SOURCES)

tryst-run-fsd: $(TRYST_FSD_TESTS)
	detrytus run --max-steps $(TRYST_FSD_STEPS) $(TRYST_FSD_TESTS)

tryst-run-diskd: $(TRYST_DISKD_TESTS)
	detrytus run --max-steps $(TRYST_DISKD_STEPS) $(TRYST_DISKD_TESTS)

tryst-run-netd: $(TRYST_NETD_TESTS)
	detrytus run --max-steps $(TRYST_NETD_STEPS) $(TRYST_NETD_TESTS)

tryst-run-ipd: $(TRYST_IPD_TESTS)
	detrytus run --max-steps $(TRYST_IPD_STEPS) $(TRYST_IPD_TESTS)

tryst-run-piped: $(TRYST_PIPED_TESTS)
	detrytus run --max-steps $(TRYST_PIPED_STEPS) $(TRYST_PIPED_TESTS)

tryst-run-consd: $(TRYST_CONSD_TESTS)
	detrytus run --max-steps $(TRYST_CONSD_STEPS) $(TRYST_CONSD_TESTS)

tryst-run-init: $(TRYST_INIT_TESTS)
	detrytus run --max-steps $(TRYST_INIT_STEPS) $(TRYST_INIT_TESTS)

tryst-run-logd: $(TRYST_LOGD_TESTS)
	detrytus run --max-steps $(TRYST_LOGD_STEPS) $(TRYST_LOGD_TESTS)

tryst-run-httpd: $(TRYST_HTTPD_TESTS)
	detrytus run --ram-pages 300 --max-steps $(TRYST_HTTPD_STEPS) $(TRYST_HTTPD_TESTS)

tryst-run-sshd: $(TRYST_SSHD_TESTS)
	detrytus run --max-steps $(TRYST_SSHD_STEPS) $(TRYST_SSHD_TESTS)

tryst-run-octets: $(TRYST_OCTETS_TESTS)
	detrytus run --max-steps $(TRYST_OCTETS_STEPS) $(TRYST_OCTETS_TESTS)

tryst-carried:
	tools/tryst-carried $(TRYST_ROOTS)

# escape.tst against what tools/escape-tst.rs writes from the Unicode
# tables of the Rust rust-toolchain.toml pins: they part when that Rust
# moves, or when escape.tst is edited by hand. It needs that pinned
# Rust, so CI runs it in the `checks` job, which always installs it.
TRYST_ESCAPE := $(TRYST_TRYFS)/escape-tst

tryst-escape:
	rustc --edition 2021 -o $(TRYST_ESCAPE) tools/escape-tst.rs
	$(TRYST_ESCAPE) | diff -u $(TRYST_TRYFS)/escape.tst -

clean:
	rm -f $(DISK) $(DISK).tmp $(KERNEL_RUST) $(KERNEL_TRYST) servers/*/*-rust.s $(FSD_TRYST) $(DISKD_TRYST) $(NETD_TRYST) $(IPD_TRYST) $(PIPED_TRYST) $(CONSD_TRYST) $(INIT_TRYST) $(TRYST_LAYOUT) $(TRYST_TESTS) $(TRYST_SWEEPS) $(TRYST_MODEL) $(TRYST_POWER) $(TRYST_RESERVE) $(TRYST_PANICS) $(TRYST_FSD_ASM) $(TRYST_FSD_TESTS) $(TRYST_DISKD_TESTS) $(TRYST_NETD_TESTS) $(TRYST_IPD_TESTS) $(TRYST_PIPED_TESTS) $(TRYST_CONSD_TESTS) $(TRYST_INIT_TESTS) $(TRYST_LOGD_TESTS) $(TRYST_HTTPD_TESTS) $(TRYST_SSHD_TESTS) $(TRYST_OCTETS_TESTS) $(TRYST_ESCAPE)

clean-rust:
	tools/clean-rust
