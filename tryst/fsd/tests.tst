// The file server's test image (make tryst-test): its modules that hold
// logic a test can reach without the kernel, and the table test of mode
// bits. lib.tst, the server's root, is not this image's: its statics are
// the server's, and its fsd_main the section's entry. host.s stands in
// for what the modules take of servers/fsd/fsd.s.

mod sys;
mod mode;
mod who;
mod win;
mod mode_table;
mod mode_tests;
