# Milestone 3: the kernel starts init, which starts the servers and then
# the shell, /bin/sh, that runs the programs typed at it. The shell and
# every program but pingpong live on the disk: put bin/ on one and give
# the shell something to read with --input:
#
#   tools/fs.py new disk.img 84 $(tools/fs.py programs bin)
#   printf 'hello\nfail\npingpong\n' > session.txt
#   detrytus run shell.s --input session.txt --disk disk.img
#
# The kernel asks the machine how much RAM it has, so any --ram-pages
# works, from enough for the programs to the most the emulator allows.

        .equ  NPROG, 10                # init, ping, pong, pingpong, the file
                                       # server, the disk server, the console
                                       # server, the pipe server, the network
                                       # server and the IP server
        .equ  INIT_FSD, 4              # the programs init starts, by number
        .equ  INIT_DISKD, 5
        .equ  INIT_CONSD, 6
        .equ  INIT_PIPED, 7
        .equ  INIT_NETD, 8
        .equ  INIT_IPD, 9
        .equ  INIT_SH, 0               # the shell: 0 for /bin/sh on the disk
                                       # (bin/sh/main.tst); tests give a program
                                       # of the image instead

        .include "include/kernel.s"
        .section prog0, P_PROG0 * PAGE, V_USER
        .include "servers/init/init.s"
        .include "examples/ping.s"
        .include "examples/pong.s"
        .include "examples/pingpong.s"
        .section prog4, (P_PROG0 + 4) * PAGE, V_USER
        .include "servers/fsd/fsd.s"
        .section prog5, (P_PROG0 + 5 + FS_PAGES - 1) * PAGE, V_USER
        .include "servers/diskd/diskd.s"
        .section prog6, (P_PROG0 + 6 + FS_PAGES - 1) * PAGE, V_USER
        .include "servers/consd/consd.s"
        .section prog7, (P_PROG0 + 7 + FS_PAGES - 1) * PAGE, V_USER
        .include "servers/piped/piped.s"
        .section prog8, (P_PROG0 + 8 + FS_PAGES - 1) * PAGE, V_USER
        .include "servers/netd/netd.s"
        .section prog9, (P_PROG0 + 9 + FS_PAGES - 1) * PAGE, V_USER
        .include "servers/ipd/ipd.s"
# A program after the IP server would start IP_PAGES - 1 pages further on
# too, at (P_PROG0 + n + FS_PAGES - 1 + IP_PAGES - 1) * PAGE, as
# tests/test_init.py's do: its image takes more than one.
