# 2026-11-21 · A timer slice starts when a process is resumed

`on_timer` used to be the only place that armed the next slice, so the
kernel's time between that interrupt and the next `resume` (other
processes' system calls on the same hart) came out of the next
process's slice. With a busy neighbour making a system call after every
step, a process could be resumed with its slice already over, take the
timer at once and never advance. `resume` now gives every process a
whole `QUANTUM` from the moment it runs.
