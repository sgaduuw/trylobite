# adev: /dev from assembly, for tests/test_devices.py: writes three
# trytes to /dev/null and prints how many it took, then reads up to nine
# back and prints how many came (0: a read of /dev/null is at its end).

        .include "../include/layout.s"
        .section adev, V_USER, V_USER

adev:   call  fs_server
        mv    a1, a0
        li    a0, SYS_CALL
        li    a2, FS_OPEN
        la    a3, adev$path
        li    a4, O_RDWR
        sys
        mv    s1, a0                   # s1: /dev/null's descriptor
        li    a0, SYS_WRITE
        mv    a1, s1
        la    a2, adev$path
        li    a3, 3
        sys
        call  adev$say
        li    a0, SYS_READ
        mv    a1, s1
        la    a2, adev$buf
        li    a3, 9
        sys
        call  adev$say
        li    a0, SYS_EXIT
        li    a1, 0
        sys

# adev$say: print a0, one digit, and a newline.
adev$say:
        addi  a0, a0, '0'
        la    a2, adev$line
        st    a0, 0(a2)
        li    a0, SYS_WRITE
        li    a1, STDOUT
        li    a3, 2
        sys
        ret

        .include "../lib/fs.s"
adev$path: .string "/dev/null"
adev$line: .tryte 0, '\n'
adev$buf:  .zero 9
