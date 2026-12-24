# 2026-12-04 · The kernel's code has six pages

Reserve and fill ([A descriptor is reserved before the work it
names](2026-12-03-a-descriptor-is-reserved-before-the-work-it-names.md))
left 102 trytes of the kernel's three code pages free: too little for
batch D of the audit, or for a pass that trades size for speed. `NKCODE`
goes from 3 to 6 (Eelco's call, from Dax's ruling over 6, 5 and 4).

- **Layout**: `KOFF` is 23 pages, so the kernel's data is at virtual
  page −22 and its code at −21 to −16, still just below the
  coprocessor's −15. The kernel's leaf table lists the three extra code
  pages word by word (the assembler has no repeat directive), pinned by
  its asserts. Physically the code is pages 2 to 7, the firmware at the
  end of page 7 (`FW_BOOT` 147,381), the boot tables 8 to 10 and the
  images from 11. Disks keep their format; the boot area takes 3 more
  blocks (the smallest build disk went from 139 blocks to 142) and the
  kernel 3 more pages of RAM.
- **Room**: `make kernel` now assembles `demo.s` and prints it
  (`tools/room.py`): 58,703 of 117,854 trytes of code, 59,151 spare;
  data 14,736 spare (one tryte less: the Rust's data is aligned on
  virtual addresses, and `KOFF` moved by an odd number). An overflow
  fails that step with the assert's message, so it is CI's first build
  step that says so. The data's assert moved to the top of the kdata
  section, as the code's did, so a data overflow names its cause rather
  than "assembled twice".
- **Rejected**: a size threshold in a test (the asserts are the limit);
  moving the firmware's boundary (it has 243 trytes, and less costs the
  data's safety); splitting the code (no gain). Another opt-level, by
  Dax's measure of the kernel's code against `"z"`: `"s"` +12%, 2 +36%,
  1 +44%. LTO (fat) was −2.9%, untested at run time, and is shelved.
- **Tests**: two were calibrated in absolute pages of RAM and lost their
  margin to the kernel's 3 pages; they count from `P_PROG0` now
  (httpd's streaming session at `P_PROG0` + 141, where + 140 cannot
  start a program; the block window test at `P_PROG0` + 27 plus the
  table's pages).
- **Cost**: `make benchmark` took 405,720,163 steps against
  405,990,010 (−0.07%), and the shell's scripted run 14,407,107 against
  14,406,528; without svcd, 10,225,842 against 10,224,503 (each on a
  fresh disk). The console output is the same but for the free count.
