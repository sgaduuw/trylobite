# The firmware and the kernel, without programs: not something to run on
# its own. Include it from a file that first defines NPROG,
# then adds NPROG programs in sections prog0, prog1 and so on, program 0
# loaded at P_PROG0 * PAGE and each next one in the page after the
# last one's, all run at V_USER (see demo.s): a page each, unless a
# program says it takes more (IMAGE_PAGES). The kernel starts program 0;
# programs start others with SYS_SPAWN.

        .assert defined(NPROG), "include/kernel.s is not run on its own: run a file that sets NPROG and includes it, such as demo.s or shell.s"
        .assert (NPROG >= 1) * (NPROG <= NPROG_MAX), "NPROG says how many programs the build adds, from 1 to NPROG_MAX (27)"

        .include "layout.s"
        # Before the firmware: an .assert is checked where it stands, kcode_end
        # being known from the first pass, so code that has outgrown its pages
        # says so here, ahead of the "assembled twice" its first tryte on the
        # firmware would give.
        .assert kcode_end <= FW_BOOT - 1 - KOFF, "the kernel's code runs into the firmware at the end of its NKCODE pages: raise NKCODE (AGENTS.md)"
        .include "../firmware/boot.s"            # the boot page, from address 0

        # Code from the bottom of its first page (NKCODE of them): loaded at a physical address, run
        # (and labelled) at the virtual one, KOFF lower.
        .section kernel, P_KCODE * PAGE - 9840, P_KCODE * PAGE - 9840 - KOFF
        .gp   kgp
        .include "../kernel/entry.s"
        .include "../kernel/trap.s"
        .include "../kernel/syscall.s"
        .include "../kernel/sched.s"
        .include "../kernel/console.s"
        .include "../kernel/lock.s"
        .include "../kernel/harts.s"
        .include "../kernel/rt.s"

        # The Tryst part (tools/kernel.py builds it), code and data both in this
        # section: so before kernel/data.s, which changes to its own.
        .include "../kernel/kernel-tryst.s"
        .include "../kernel/checks.s"       # after KCHECKS, which it reads

        .include "../kernel/data.s"
        # The Rust part (tools/kernel.py builds it): its code goes on in the
        # kernel section, its data at the end of the data section.
        .include "../kernel/trykern.s"
kcode_end:                                      # checked above, before the firmware
        .section kdata
kdata_end:                                      # checked in kernel/data.s
        .include "../kernel/pagetables.s"
