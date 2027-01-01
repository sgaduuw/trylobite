# say(a0 = text, a1 = its length): write it to standard output.
say:    mv    a2, a0
        mv    a3, a1
        li    a0, SYS_WRITE
        li    a1, 1
        sys
        ret
