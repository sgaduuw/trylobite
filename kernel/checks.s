# Which entry of kernel/lock.s's checked routines a call reaches. Each has
# two: NAME_c checks, then falls into NAME_f, which does the work. A build
# with checks (KCHECKS, tools/kernel.py --checks) calls NAME_c, one without
# NAME_f, so it runs none of the checks' instructions, not even a branch
# past them: they are on every trap's path (#234). The assembler has no
# conditional assembly, and an .equ names only what is defined above it,
# so this comes after kernel/kernel-tryst.s, which defines KCHECKS.
        .equ  ltake, ltake_c * KCHECKS + ltake_f * (1 - KCHECKS)
        .equ  lgive, lgive_c * KCHECKS + lgive_f * (1 - KCHECKS)
        .equ  klock_give, klock_give_c * KCHECKS + klock_give_f * (1 - KCHECKS)
        .equ  ptake, ptake_c * KCHECKS + ltake_f * (1 - KCHECKS)
        .equ  pgive, pgive_c * KCHECKS + lgive_f * (1 - KCHECKS)
        .equ  hopen, hopen_c * KCHECKS + hopen_f * (1 - KCHECKS)
        .equ  hclose, hclose_c * KCHECKS + hclose_f * (1 - KCHECKS)
        .equ  lfold, lfold_c * KCHECKS + lfold_f * (1 - KCHECKS)
