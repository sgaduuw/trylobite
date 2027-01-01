// svcparent: a service that waits a while, then says its parent's (svcd's)
// real user id, group ids and supplementary groups, for
// tests/test_svcd_review.py: svcd must have put its own back after
// starting each service.

use trystd::os;
use trystd::process;
use trystd::time;
use trystd::users;

pub fn run(_argc: Word, _argv: Word) -> Word {
    let parent = os::process(process::id()).unwrap().parent().unwrap();
    time::sleep_until(time::ticks() + 2000000);
    let c = users::cred(parent).unwrap();
    println(
        "svcparent uid={},{},{} gid={},{},{} groups={}",
        c.ruid(), c.euid(), c.suid(), c.rgid(), c.egid(), c.sgid(), c.groups().len(),
    );
    0
}
