# The file server's search of a leaf, alone in a file so that a test can
# assemble it without the server (tests/test_fs_find.py): servers/fsd/fsd.s
# includes it.
#
# Slots (#201). A leaf's items sit end to end, so finding one by walking
# costs a few dozen steps an item. Each of the server's block windows
# also has a slot array, in memory only, with nothing on the disk: the
# word offset of each item of the leaf in the window, in key order, a
# tryte each. fs_find binary-searches it. The array is made by
# fs_slot_verify, the walk node::verify makes over a leaf's items when
# it is read from the disk (the Rust asks it of the store, node.rs), or,
# for a leaf made here (a split's right half), by the first search of
# it. It is kept up to date by the three calls below, which the Rust
# makes as it puts an item in, takes one out or resizes one
# (crates/tryfs/src/node.rs, through the Store trait, servers/fsd/
# src/win.rs). Each window has a record of three words and the array:
# n (the items the array has, SL_NONE for none yet, SL_OFF for a leaf not
# to be slotted), used (N_USED as the array saw it) and id (the window's
# residency number, below), then FS_SLOT_CAP trytes: 1,104 trytes in all.
# The residency number is what ties an array to its leaf: the Rust gives
# every block it puts in a window a number no other has had (win.rs, not
# the tree's generation of CONTEXT.md, the leaf cursor), passes it at out
# + 6 to fs_find and fs_slot_verify, and keeps it when a leaf is copied to
# another block. A search first compares the record's id with it, so an
# array can never be used for another leaf, whatever the Rust forgot; then
# n and used against the leaf's N_COUNT and N_USED, which show a split's
# cut leaf, and makes the array again if any differs. A leaf of more than
# FS_SLOT_CAP items has no array, and is walked.
        .equ  FS_SLOT_CAP, 1092        # items an array holds: a leaf of 6
                                       # words an item, the least a real key
                                       # and value make
        .equ  FS_SLOT_STRIDE, 3 + (FS_SLOT_CAP + 3) / 3  # words a record takes
        .equ  FS_ROOM, BLOCK_WORDS - N_ITEMS  # words a leaf's items may take (node::ROOM)
        .equ  SL_N, 0                  # the record's words
        .equ  SL_USED, 1
        .equ  SL_ID, 2                 # whose leaf it is: the window's residency number
        .equ  SL_ARR, 9                # and the array's first tryte
        .equ  SL_NONE, -1              # no array yet: build it at the next search
        .equ  SL_OFF, -2               # too many items, or not a leaf: walk

# fs_find(node, key, n, strict, out, k): fs_walk's answer for the leaf in
# window k, by its slots, and 0 in a0; a k below 0 walks. The walk's start,
# at out on entry, is not used; the window's residency number is at out + 6.
# If the window has no array that is the leaf's, 1, and no answer: the caller
# calls fs_slot_verify and asks again. A k of NWIN or more walks too.
# Clobbers the temporaries and arguments.
fs_find:
        bltz  a5, fs_walk
        li    t0, NWIN
        bge   a5, t0, fs_walk
        li    t0, 3 * FS_SLOT_STRIDE
        mul   t6, a5, t0
        la    t0, fs_slots
        add   t6, t6, t0               # t6: the window's record
        lw    t4, 3 * SL_ID(t6)
        lw    t5, 6(a4)                # t5: the window's residency number
        bne   t4, t5, 5f               # another leaf's array: make it again
        lw    t1, 3 * SL_N(t6)
        lw    t2, 3 * N_COUNT(a0)      # t2: the items the leaf says it has
        lw    t3, 3 * N_USED(a0)       # t3: the words they take
        li    t4, SL_OFF
        beq   t1, t4, fs_walk
        bne   t1, t2, 5f               # not the array's: build it again
        lw    t4, 3 * SL_USED(t6)
        beq   t4, t3, 6f
# Build: a leaf nothing has verified (made here, or changed by a split),
# or whose array the calls missed: nothing is searched, a0 is 1, and the
# caller makes the array (fs_slot_verify) and asks again.
fs_slot_build:
5:      li    a0, 1
        ret
# Search: lo, hi and whether the last hi's item is the key, in s1 to s3.
fs_slot_search:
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
        li    a0, 0
        ret

# fs_slot_verify(node, k, out): 1 if the items of the leaf at node, in window
# k, are as crates/tryfs/src/node.rs's verify wants them (0 to N_USED items
# in N_COUNT, N_USED at most ROOM, both full words; each item with a key of
# KEY_MAX words or fewer and a value of ROOM or fewer, one after another, from
# N_ITEMS to where N_USED says they end), and then window k's array is the
# leaf's, for the residency number at out + 6; 0 if not, and SL_OFF either way
# for a leaf of more than FS_SLOT_CAP items. It does not rely on the Rust's
# check of the header, which sees a word as 32 bits. Clobbers the temporaries
# and a1 to a4.
fs_slot_verify:
        addi  sp, sp, -15
        sw    s1, 0(sp)
        sw    s2, 3(sp)
        sw    s3, 6(sp)
        sw    s4, 9(sp)
        sw    s5, 12(sp)
        li    t0, 3 * FS_SLOT_STRIDE
        mul   s1, a1, t0
        la    t0, fs_slots
        add   s1, s1, t0               # s1: the window's record
        lw    t4, 6(a2)
        sw    t4, 3 * SL_ID(s1)
        lw    s2, 3 * N_COUNT(a0)      # s2: items
        lw    t3, 3 * N_USED(a0)       # t3: words they take
        li    t4, FS_ROOM
        bltz  s2, 7f                   # a count below 0, or past the used words,
        bgt   s2, t3, 7f               # or used past what a leaf may take:
        bgt   t3, t4, 7f               # nothing to walk safely
        addi  s3, t3, N_ITEMS          # s3: where they end
        li    t0, N_ITEMS              # t0: the item's position
        addi  t1, s1, SL_ARR           # t1: where its entry goes
        li    s4, 1                    # s4: how far an entry takes it on
        li    t2, FS_SLOT_CAP
        ble   s2, t2, 1f
        li    s4, 0                    # more than an array holds: none kept
1:      li    t5, KEY_MAX
        li    t6, FS_ROOM
        mv    s5, s2                   # s5: items to go
        beqz  s5, 3f
2:      addi  t4, t0, IT_KEY
        bgt   t4, s3, 7f               # no room for its lengths
        st    t0, 0(t1)
        add   t1, t1, s4
        shi   t4, t0, 1
        add   t4, t4, a0               # t4: its first word
        lw    a2, 3 * IT_KLEN(t4)
        lw    a3, 3 * IT_VLEN(t4)
        bgt   a2, t5, 7f               # a key too long
        bgt   a3, t6, 7f               # a value too long
        min   a4, a2, a3
        bltz  a4, 7f                   # or a length below 0
        add   a2, a2, a3
        addi  a2, a2, IT_KEY
        add   t0, t0, a2
        addi  s5, s5, -1
        bnez  s5, 2b
3:      bne   t0, s3, 7f               # they do not end where N_USED says
        li    a0, 1
        beqz  s4, 8f
        sw    s2, 3 * SL_N(s1)
        sw    t3, 3 * SL_USED(s1)
        j     9f
7:      li    a0, 0
8:      li    t4, SL_OFF
        sw    t4, 3 * SL_N(s1)
9:      lw    s1, 0(sp)
        lw    s2, 3(sp)
        lw    s3, 6(sp)
        lw    s4, 9(sp)
        lw    s5, 12(sp)
        addi  sp, sp, 15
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
# the leaf in window k: its slot goes, and those after move back. The slot
# is found by a binary search of the array, which is sorted by position as
# it is by key (fs_slot_search's search is for a key, read from the leaf;
# this one has the position itself to compare, so it does not share that
# loop, only its shape: lo, hi and a middle by div). The shift after it
# visits only the entries after pos. A pos no slot has, in a leaf this
# window's array is not of, leaves the record SL_NONE.
fs_slot_del:
        li    t0, 3 * FS_SLOT_STRIDE
        mul   t0, t0, a0
        la    t1, fs_slots
        add   t0, t0, t1               # t0: the record
        lw    t1, 3 * SL_N(t0)
        bltz  t1, 9f
        addi  t2, t0, SL_ARR           # t2: the array
        li    t3, 0                    # t3: lo, and t4 hi: the first entry
        mv    t4, t1                   # at or after pos is in lo to hi
        li    a3, 2
1:      bge   t3, t4, 2f
        add   t5, t3, t4
        div   t5, t5, a3               # t5: the middle one
        add   t6, t2, t5
        lt    t6, 0(t6)
        blt   t6, a1, 5f
        mv    t4, t5                   # at or after pos: it or one before
        j     1b
5:      addi  t3, t5, 1                # before pos: the answer is after it
        j     1b
2:      bge   t3, t1, 8f               # none at or after pos
        add   t6, t2, t3               # t6: that entry
        lt    t4, 0(t6)
        bne   t4, a1, 8f               # no slot at pos: not this leaf's
        add   t3, t2, t1               # t3: past the last entry
        mv    t2, t6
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

# fs_walk(node, key, n, strict, out): 0 in a0, and in the leaf whose first word is at
# node, the first item whose key is the n words at key or more (more
# with strict), as crates/tryfs/src/node.rs's find_from: its position,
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
        li    a0, 0
        ret
