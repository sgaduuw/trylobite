// The network server's test image (make tryst-test): the modules that
// need no kernel. lib.tst, the server's root, is tested by
// tests/test_net.py, tests/test_net_arm.py, tests/test_net_ended.py and
// tests/test_net_queue.py, on the machine.

mod queue;
mod flight;
mod arrival;
