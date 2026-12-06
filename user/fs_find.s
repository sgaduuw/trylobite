# The file server's search of a leaf, alone in a file so that a test can
# assemble it without the server (tests/test_fs_find.py): user/fsd.s
# includes it.
#
# Slots (#201). A leaf's items sit end to end, so finding one by walking
# costs a few dozen steps an item. Each of the server's block windows
# also has a slot array, in memory only, with nothing on the disk: the
# word offset of each item of the leaf in the window, in key order, a
# tryte each. fs_find binary-searches it. The array is built by one walk
# the first time a window's leaf is searched, and kept up to date by the
# three calls below, which the Rust makes as it puts an item in, takes
# one out or resizes one (lib/rust/tryfs/src/node.rs, through the Store
# trait, user/rust/fsd/src/win.rs); fs_slot_drop forgets it, when the
# window gets another block. Each window has a record: two words, n (the
# items the array has, SL_NONE for no array yet, SL_OFF for a leaf not to
# be slotted) and used (N_USED as the array saw it), then the array. A
# search first checks n and used against the leaf's N_COUNT and N_USED,
# and builds the array again if they differ: a change the calls missed
# shows as a rebuild, not as a wrong answer, unless it kept both numbers.
# A leaf of more than FS_SLOT_CAP items has no array, and is walked.
        .equ  FS_SLOT_CAP, 1092        # items an array holds: a leaf of 6
                                       # words an item, the least a real key
                                       # and value make
        .equ  FS_SLOT_STRIDE, 2 + (FS_SLOT_CAP + 3) / 3  # words a record takes
        .equ  SL_N, 0                  # the record's words
        .equ  SL_USED, 1
        .equ  SL_ARR, 6                # and the array's first tryte
        .equ  SL_NONE, -1              # no array yet: build it at the next search
        .equ  SL_OFF, -2               # too many items, or not a leaf: walk

# fs_find(node, key, n, strict, out, k): fs_walk's answer for the leaf in
# window k, by its slots; a k below 0 walks. The walk's start, at out on
# entry, is not used. Clobbers the temporaries and arguments.
fs_find:
        bltz  a5, fs_walk
        li    t0, 3 * FS_SLOT_STRIDE
        mul   t6, a5, t0
        la    t0, fs_slots
        add   t6, t6, t0               # t6: the window's record
        lw    t1, 3 * SL_N(t6)
        lw    t2, 3 * N_COUNT(a0)      # t2: the items the leaf says it has
        lw    t3, 3 * N_USED(a0)       # t3: the words they take
        li    t4, SL_OFF
        beq   t1, t4, fs_walk
        bne   t1, t2, 5f               # not the array's: build it again
        lw    t4, 3 * SL_USED(t6)
        beq   t4, t3, 6f
# Build: walk the items once, noting where each starts.
5:      li    t4, FS_SLOT_CAP
        bgt   t2, t4, 4f               # more than an array holds
        addi  sp, sp, -6
        sw    a2, 0(sp)
        sw    a4, 3(sp)
        addi  t5, t3, N_ITEMS          # t5: where the items end
        li    t0, N_ITEMS              # t0: the item's position
        addi  t1, t6, SL_ARR           # t1: where its entry goes
        addi  a5, t1, FS_SLOT_CAP      # a5: past the array
7:      bge   t0, t5, 8f
        bge   t1, a5, 3f
        st    t0, 0(t1)
        addi  t1, t1, 1
        shi   t4, t0, 1
        add   t4, t4, a0               # t4: the item's first word
        lw    a2, 3 * IT_KLEN(t4)
        lw    a4, 3 * IT_VLEN(t4)
        add   a2, a2, a4
        addi  a2, a2, IT_KEY           # a2: the words it takes
        add   t0, t0, a2
        j     7b
8:      bne   t0, t5, 3f               # the items did not end at N_USED
        sub   t1, t1, t6
        addi  t1, t1, -SL_ARR          # t1: how many
        bne   t1, t2, 3f               # or were not N_COUNT
        sw    t1, 3 * SL_N(t6)
        sw    t3, 3 * SL_USED(t6)
        lw    a2, 0(sp)
        lw    a4, 3(sp)
        addi  sp, sp, 6
        j     6f
3:      lw    a2, 0(sp)
        lw    a4, 3(sp)
        addi  sp, sp, 6
4:      li    t4, SL_OFF               # no array, until the window is reloaded
        sw    t4, 3 * SL_N(t6)
        j     fs_walk
# Search: lo, hi and whether the last hi's item is the key, in s1 to s3.
6:      addi  sp, sp, -12
        sw    s1, 0(sp)
        sw    s2, 3(sp)
        sw    s3, 6(sp)
        sw    a4, 9(sp)                # out, while a4 compares
        mv    s2, t2                   # hi: the items
        li    s1, 0
        li    s3, 0
        addi  t6, t6, SL_ARR           # t6: the array
10:     bge   s1, s2, 20f
        add   t0, s1, s2
        li    t1, 2
        div   t0, t0, t1               # t0: the middle one
        add   t1, t6, t0
        lt    t1, 0(t1)
        shi   t1, t1, 1
        add   t1, t1, a0               # t1: its first word
        lw    t2, 3 * IT_KLEN(t1)      # t2: its key's length
        min   t5, t2, a2               # t5: words to compare
        shi   t5, t5, 1
        addi  t3, t1, 3 * IT_KEY       # t3: its key
        mv    t4, a1                   # t4: the key looked for
        add   t5, t5, t3               # t5: where the compared part ends
11:     bge   t3, t5, 14f
        lw    a4, 0(t3)
        lw    a5, 0(t4)
        bne   a4, a5, 12f
        addi  t3, t3, 3
        addi  t4, t4, 3
        j     11b
12:     blt   a4, a5, 15f              # less: the answer is after it
13:     mv    s2, t0                   # more: it or one before
        li    s3, 0
        j     10b
14:     blt   t2, a2, 15f              # a shorter key comes first
        bgt   t2, a2, 13b
        bnez  a3, 15f                  # the same: past it when strict
        mv    s2, t0
        li    s3, 1
        j     10b
15:     addi  s1, t0, 1
        j     10b
20:     lw    t2, 3 * N_COUNT(a0)
        bge   s1, t2, 21f              # past the last: where the items end
        add   t1, t6, s1
        lt    t1, 0(t1)                # t1: the item's position
        mv    t2, s3
        j     22f
21:     lw    t1, 3 * N_USED(a0)
        addi  t1, t1, N_ITEMS
        li    t2, 0
22:     lw    a4, 9(sp)
        sw    t1, 0(a4)
        sw    t2, 3(a4)
        lw    s1, 0(sp)
        lw    s2, 3(sp)
        lw    s3, 6(sp)
        addi  sp, sp, 12
        ret

# fs_slot_drop(k): window k holds another block: no array yet.
fs_slot_drop:
        li    t0, 3 * FS_SLOT_STRIDE
        mul   t0, t0, a0
        la    t1, fs_slots
        add   t0, t0, t1
        li    t1, SL_NONE
        sw    t1, 3 * SL_N(t0)
        ret

# fs_slot_add(k, pos, size): an item of size words is to go in at pos in
# the leaf in window k: its slot goes in, and those after move along.
fs_slot_add:
        li    t0, 3 * FS_SLOT_STRIDE
        mul   t0, t0, a0
        la    t1, fs_slots
        add   t0, t0, t1               # t0: the record
        lw    t1, 3 * SL_N(t0)
        bltz  t1, 9f                   # no array to keep
        li    t2, FS_SLOT_CAP
        bge   t1, t2, 8f               # full: it no longer fits one
        addi  t2, t0, SL_ARR           # t2: the array
        add   t3, t2, t1               # t3: where the entry after the last goes
1:      ble   t3, t2, 2f
        lt    t4, -1(t3)
        blt   t4, a1, 2f               # before pos: stays
        add   t4, t4, a2
        st    t4, 0(t3)                # at or after: one on, size words later
        addi  t3, t3, -1
        j     1b
2:      st    a1, 0(t3)
        addi  t1, t1, 1
        sw    t1, 3 * SL_N(t0)
        lw    t4, 3 * SL_USED(t0)
        add   t4, t4, a2
        sw    t4, 3 * SL_USED(t0)
9:      ret
8:      li    t1, SL_OFF
        sw    t1, 3 * SL_N(t0)
        ret

# fs_slot_del(k, pos, size): the item of size words at pos is to go from
# the leaf in window k: its slot goes, and those after move back.
fs_slot_del:
        li    t0, 3 * FS_SLOT_STRIDE
        mul   t0, t0, a0
        la    t1, fs_slots
        add   t0, t0, t1               # t0: the record
        lw    t1, 3 * SL_N(t0)
        bltz  t1, 9f
        addi  t2, t0, SL_ARR           # t2: the array
        add   t3, t2, t1               # t3: past its last entry
1:      bge   t2, t3, 8f
        lt    t4, 0(t2)
        bge   t4, a1, 2f
        addi  t2, t2, 1
        j     1b
2:      bne   t4, a1, 8f               # no slot at pos: not this leaf's
3:      addi  t2, t2, 1
        bge   t2, t3, 4f
        lt    t4, 0(t2)
        sub   t4, t4, a2
        st    t4, -1(t2)
        j     3b
4:      addi  t1, t1, -1
        sw    t1, 3 * SL_N(t0)
        lw    t4, 3 * SL_USED(t0)
        sub   t4, t4, a2
        sw    t4, 3 * SL_USED(t0)
9:      ret
8:      li    t1, SL_NONE
        sw    t1, 3 * SL_N(t0)
        ret

# fs_slot_resize(k, pos, old, new): the item at pos in the leaf in window
# k goes from old words to new: those after it move by the difference.
fs_slot_resize:
        li    t0, 3 * FS_SLOT_STRIDE
        mul   t0, t0, a0
        la    t1, fs_slots
        add   t0, t0, t1               # t0: the record
        lw    t1, 3 * SL_N(t0)
        bltz  t1, 9f
        sub   a2, a3, a2               # a2: the difference
        addi  t2, t0, SL_ARR           # t2: the array
        add   t3, t2, t1               # t3: past its last entry
1:      ble   t3, t2, 8f
        lt    t4, -1(t3)
        ble   t4, a1, 2f
        add   t4, t4, a2
        st    t4, -1(t3)
        addi  t3, t3, -1
        j     1b
2:      bne   t4, a1, 8f               # no slot at pos: not this leaf's
        lw    t4, 3 * SL_USED(t0)
        add   t4, t4, a2
        sw    t4, 3 * SL_USED(t0)
9:      ret
8:      li    t1, SL_NONE
        sw    t1, 3 * SL_N(t0)
        ret

# fs_walk(node, key, n, strict, out): in the leaf whose first word is at
# node, the first item whose key is the n words at key or more (more
# with strict), as lib/rust/tryfs/src/node.rs's find_from: its position,
# or where the items end, at out, and 1 at out + 3 if its key is key.
# The walk starts at the position at out on entry, N_ITEMS or an item's
# (N_ITEMS for one at or past the end), and from N_ITEMS again if the
# item there is past the key. The Rust
# takes dozens of steps an item, masking and splitting every number;
# this takes a few.
fs_walk:
        addi  sp, sp, -3
        sw    a4, 0(sp)                # out, while a4 compares
        lw    t0, 3 * N_USED(a0)
        addi  t0, t0, N_ITEMS          # t0: where the items end
        lw    t1, 0(a4)                # t1: the item's position
        blt   t1, t0, 1f
        li    t1, N_ITEMS              # at or past the end: from the first
        sw    t1, 0(a4)
1:      bge   t1, t0, 8f
        li    t2, 3
        mul   t2, t2, t1
        add   t2, t2, a0               # t2: the item's first word
        lw    t3, 3 * IT_KLEN(t2)      # t3: its key's length
        min   t4, t3, a2               # t4: words to compare
        addi  t5, t2, 3 * IT_KEY       # t5: its key
        mv    t6, a1                   # t6: the key looked for
2:      beqz  t4, 4f
        lw    a5, 0(t5)
        lw    a4, 0(t6)
        blt   a5, a4, 6f               # less: on to the next
        bgt   a5, a4, 7f               # more: here
        addi  t5, t5, 3
        addi  t6, t6, 3
        addi  t4, t4, -1
        j     2b
4:      blt   t3, a2, 6f               # a shorter key comes first
        bgt   t3, a2, 7f
        bnez  a3, 6f                   # the same: past it when strict
        li    t2, 1
        j     9f
6:      lw    t4, 3 * IT_VLEN(t2)
        add   t1, t1, t3
        add   t1, t1, t4
        addi  t1, t1, IT_KEY
        j     1b
8:      mv    t1, t0                   # none: where the items end
7:      lw    a4, 0(sp)
        lw    a5, 0(a4)                # where the walk started
        bne   t1, a5, 10f              # past it: here
        li    a5, N_ITEMS
        beq   t1, a5, 10f              # at the first item: here
        sw    a5, 0(a4)                # past the key at the start: again
        mv    t1, a5                   # from the first
        j     1b
10:     li    t2, 0
9:      lw    a4, 0(sp)
        addi  sp, sp, 3
        sw    t1, 0(a4)
        sw    t2, 3(a4)
        ret
