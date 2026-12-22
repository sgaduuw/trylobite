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
#                  755 and 644), in /var/www; and kernel/trykern.s
#                  and servers/fsd/fsd-rust.s and servers/ipd/ipd-rust.s, the Rust parts
#                  of the kernel, the file server and the IP server
#   make kernel    kernel/trykern.s and the servers' Rust, servers/fsd/fsd-rust.s
#                  and servers/ipd/ipd-rust.s (tools/kernel.py, tools/server.py),
#                  the file server's Tryst, servers/fsd/fsd-tryst.s, and
#                  servers/fsd/fsd-impl.s, which says which of the two
#                  servers/fsd/fsd.s includes (FSD_IMPL, below), then assemble
#                  demo.s and say how much room the kernel's code and data
#                  have left (tools/room.py): a kernel that has outgrown its
#                  pages fails here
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
#                  Tryst tree (tools/layout-tst), the tree's four test
#                  images, tryst/tryfs/tests.dti, sweeps_image.dti,
#                  model_image.dti and power_image.dti (detrytus tryst
#                  --test), its programs that must panic, panic_*.dti, and
#                  the file server's, tryst/fsd/tests.dti
#   make tryst-test run those on the emulator: the port of crates/tryfs to
#                  Tryst, its tests carried from the Rust (tryst/tryfs/lib.tst),
#                  each program that must panic (tools/tryst-panics), and the
#                  Tryst file server's tests (tryst/fsd/tests.tst);
#                  make -j runs the images side by side. And check that
#                  every Rust test is carried or listed in
#                  tryst/tryfs/STAGE3.md (tools/tryst-carried)
#   make tryst-escape check that tryst/tryfs/escape.tst is what
#                  tools/escape-tst.rs writes (needs rustc)
#   make clean     remove disk.img, kernel/trykern.s, servers/*/*-rust.s,
#                  servers/fsd/fsd-tryst.s and fsd-impl.s, and the Tryst
#                  tree's layout.tst, images and escape-tst, and
#                  tryst/fsd/tests.s and tests.dti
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
# FSD_IMPL says which file server the kernel image includes: rust (the
# default, servers/fsd) or tryst (tryst/fsd, where the port to Tryst is
# made); both are built, and servers/fsd/fsd-impl.s names the one in use.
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
# detrytus' default (59,049). Building the Rust programs needs rustup,
# which installs the Rust that rust-toolchain.toml pins
# (tools/toolchain.py), and so does the kernel: build kernel/trykern.s
# and the servers' servers/*/*-rust.s before assembling shell.s or demo.s.
# tools/fs.py builds tools/rust/tryfs, the host's disk tool, with cargo,
# and stamps what it makes 2026-01-01 (TRYFS_TIME, #304): the same tree
# builds the same disk.img on any day.

BLOCKS ?= 243
DISK ?= disk.img
NET ?= user
RAM_PAGES ?=
FSD_IMPL ?= rust

KERNEL_RUST := kernel/trykern.s
KERNEL_SOURCES := $(shell find kernel/rust -type f -not -path '*/target/*') crates/trystd/build.rs include/layout.s
FSD_RUST := servers/fsd/fsd-rust.s
FSD_SOURCES := $(shell find servers/fsd crates/tryfs crates/trysys crates/trynum -type f -not -path '*/target/*' -not -name '*.s') crates/trystd/build.rs include/layout.s lib/rust-sys.s
IPD_RUST := servers/ipd/ipd-rust.s
IPD_SOURCES := $(shell find servers/ipd crates/trysys crates/trynum -type f -not -path '*/target/*' -not -name '*.s') crates/trystd/build.rs include/layout.s lib/rust-sys.s
SERVERS_RUST := $(FSD_RUST) $(IPD_RUST)
FSD_TRYST := servers/fsd/fsd-tryst.s
FSD_INCLUDE := servers/fsd/fsd-impl.s
# What the kernel image takes of the servers: the Rust ones, the file
# server's Tryst, and which of the two it includes.
SERVERS_BUILT := $(SERVERS_RUST) $(FSD_TRYST) $(FSD_INCLUDE)

# One directory a program, named as the program is on the disk, with its
# main file in it (bin/ls/main.rs is /bin/ls).
PROGRAMS := $(sort $(wildcard bin/*/main.s bin/*/main.tc bin/*/main.rs))
# The system's programs: daemons that /etc/init starts, and tools for
# running the machine (fsck, ifconfig). They go in /sbin.
SYSTEM := $(sort $(wildcard sbin/*/main.s sbin/*/main.tc sbin/*/main.rs))
# The modules beside a program's main file, such as bin/sh/'s.
MODULES := $(shell find bin sbin -mindepth 2 -type f -name "*.rs")
# What a program can include, import or link against.
SOURCES := $(shell find lib crates include -type f -not -path '*/target/*')
# What the kernel on the disk is built from.
BOOT_SOURCES := shell.s $(wildcard firmware/*.s kernel/*.s servers/*/*.s examples/*.s) $(KERNEL_RUST) $(SERVERS_BUILT)

.PHONY: all disk kernel force run benchmark fsbench tryst tryst-test tryst-run-tests tryst-run-sweeps tryst-run-model tryst-run-power tryst-run-panics tryst-run-fsd tryst-carried tryst-escape clean clean-rust

all: disk kernel

disk: $(DISK)

kernel: $(KERNEL_RUST) $(SERVERS_BUILT)
	tools/room.py

$(KERNEL_RUST): $(KERNEL_SOURCES) tools/kernel.py
	tools/kernel.py -o $@

$(FSD_RUST): $(FSD_SOURCES) tools/server.py
	tools/server.py --server fsd -o $@

$(IPD_RUST): $(IPD_SOURCES) tools/server.py
	tools/server.py --server ipd -o $@

# The file server's include is written afresh each time, and only changes
# (so only rebuilds the disk) when FSD_IMPL does.
$(FSD_INCLUDE): force
	tools/server.py --server fsd --include $(FSD_IMPL) -o $@

force:

# The services ship off, in /usr/share/svc; the build enables these in
# /etc/svc.d (svctl enable does the same on a running machine).
SERVICES := $(sort $(wildcard usr/share/svc/*))
ENABLED := dhcp sshd

# /var/www, which httpd serves when no wwwroot says otherwise.
WWW := $(shell find var/www -type f)

$(DISK): Makefile $(PROGRAMS) $(SYSTEM) $(MODULES) $(SOURCES) $(BOOT_SOURCES) etc/init etc/passwd etc/group etc/shadow $(SERVICES) $(WWW) tools/fs.py $(shell find tools/rust -type f -not -path '*/target/*')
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

benchmark: $(DISK) $(KERNEL_RUST)
	tools/benchmark.py $(DISK) $(BENCH)

fsbench: $(KERNEL_RUST) $(SERVERS_BUILT)
	tools/fsbench.py -- $(BENCH)

httpbench: $(DISK)
	tools/httpbench.py $(DISK) $(HTTPBENCH)

# The Tryst tree: crates/tryfs ported to Tryst (tryst/tryfs/lib.tst says
# how far). A module's paths start at its root, so a root and its `mod`s
# are one test image, whose tests run in the order of the `mod`s. There
# are four: lib.tst's; sweeps_image.tst's, tests.rs's two sweeps;
# model_image.tst's, model_tests.rs's random calls; and power_image.tst's,
# power.rs's script cut at every write. Apart so that make -j runs them
# side by side, each no longer than the sweeps, the longest. Each run's
# budget is in steps, past detrytus' default 10 million for a scripted
# run, from detrytus --stats (2026-12-21, at detrytus.rev 8834845), with
# about a fifth to spare, so a test that runs away fails on it:
# TRYST_STEPS for 69,450,076,121 steps (five minutes), TRYST_SWEEP_STEPS
# for 100,136,536,695 (six minutes), TRYST_MODEL_STEPS for
# 57,174,950,886 (three minutes), TRYST_POWER_STEPS for 65,234,996,717
# (five minutes).
TRYST_TRYFS := tryst/tryfs
TRYST_LAYOUT := $(TRYST_TRYFS)/layout.tst
TRYST_SOURCES := $(filter-out $(TRYST_LAYOUT),$(wildcard $(TRYST_TRYFS)/*.tst))
# Each image's root, its image and its budget. TRYST_ROOTS are the roots
# the images are built from, which tools/tryst-carried checks every test
# module is in.
TRYST_TESTS_ROOT := $(TRYST_TRYFS)/lib.tst
TRYST_TESTS := $(TRYST_TRYFS)/tests.dti
TRYST_STEPS := 83500000000
TRYST_SWEEPS_ROOT := $(TRYST_TRYFS)/sweeps_image.tst
TRYST_SWEEPS := $(TRYST_TRYFS)/sweeps_image.dti
TRYST_SWEEP_STEPS := 120000000000
TRYST_MODEL_ROOT := $(TRYST_TRYFS)/model_image.tst
TRYST_MODEL := $(TRYST_TRYFS)/model_image.dti
TRYST_MODEL_STEPS := 69000000000
TRYST_POWER_ROOT := $(TRYST_TRYFS)/power_image.tst
TRYST_POWER := $(TRYST_TRYFS)/power_image.dti
TRYST_POWER_STEPS := 78500000000
TRYST_ROOTS := $(TRYST_TESTS_ROOT) $(TRYST_SWEEPS_ROOT) $(TRYST_MODEL_ROOT) $(TRYST_POWER_ROOT)
# Programs that must panic, standing for Rust #[should_panic] tests,
# which a Tryst test cannot be: each panic_*.tst is built as a program
# and run by tools/tryst-panics, which says what passes.
TRYST_PANIC_SOURCES := $(wildcard $(TRYST_TRYFS)/panic_*.tst)
TRYST_PANICS := $(TRYST_PANIC_SOURCES:.tst=.dti)

# The file server in Tryst (FSD_IMPL=tryst): tryst/fsd as a section of the
# kernel image (tools/server.py --tryst), with the tryfs port it names.
$(FSD_TRYST): $(wildcard tryst/fsd/*.tst) $(TRYST_SOURCES) $(TRYST_LAYOUT) tools/server.py detrytus.rev
	tools/server.py --server fsd --tryst -o $@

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

tryst: $(TRYST_TESTS) $(TRYST_SWEEPS) $(TRYST_MODEL) $(TRYST_POWER) $(TRYST_PANICS) $(TRYST_FSD_TESTS)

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

$(TRYST_PANICS): %.dti: %.tst $(TRYST_SOURCES) $(TRYST_LAYOUT) detrytus.rev
	detrytus tryst $< -o $@

tryst-test: tryst-run-tests tryst-run-sweeps tryst-run-model tryst-run-power tryst-run-panics tryst-run-fsd tryst-carried

tryst-run-tests: $(TRYST_TESTS)
	detrytus run --max-steps $(TRYST_STEPS) $(TRYST_TESTS)

tryst-run-sweeps: $(TRYST_SWEEPS)
	detrytus run --max-steps $(TRYST_SWEEP_STEPS) $(TRYST_SWEEPS)

tryst-run-model: $(TRYST_MODEL)
	detrytus run --max-steps $(TRYST_MODEL_STEPS) $(TRYST_MODEL)

tryst-run-power: $(TRYST_POWER)
	detrytus run --max-steps $(TRYST_POWER_STEPS) $(TRYST_POWER)

tryst-run-panics: $(TRYST_PANICS)
	tools/tryst-panics $(TRYST_PANIC_SOURCES)

tryst-run-fsd: $(TRYST_FSD_TESTS)
	detrytus run --max-steps $(TRYST_FSD_STEPS) $(TRYST_FSD_TESTS)

tryst-carried:
	tools/tryst-carried $(TRYST_ROOTS)

# escape.tst against what tools/escape-tst.rs writes from the Unicode
# tables of the Rust rust-toolchain.toml pins: they part when that Rust
# moves, or when escape.tst is edited by hand. It needs that pinned
# Rust, so CI runs it in the `test` job, the one that always installs it.
TRYST_ESCAPE := $(TRYST_TRYFS)/escape-tst

tryst-escape:
	rustc --edition 2021 -o $(TRYST_ESCAPE) tools/escape-tst.rs
	$(TRYST_ESCAPE) | diff -u $(TRYST_TRYFS)/escape.tst -

clean:
	rm -f $(DISK) $(DISK).tmp $(KERNEL_RUST) servers/*/*-rust.s $(FSD_TRYST) $(FSD_INCLUDE) $(TRYST_LAYOUT) $(TRYST_TESTS) $(TRYST_SWEEPS) $(TRYST_MODEL) $(TRYST_POWER) $(TRYST_PANICS) $(TRYST_FSD_ASM) $(TRYST_FSD_TESTS) $(TRYST_ESCAPE)

clean-rust:
	tools/clean-rust
