// id [USER]: say the user and group ids of this process, or of USER
// from /etc/passwd and /etc/group, on standard output, as Unix's id
// does: `uid=0(root) gid=0(root) groups=0(root),5(wheel)`, each id
// with its name where the files give one, and euid= or egid= as well
// when the effective id is not the real one. Exit with 0; with 1 for a
// USER that is not there (said on standard error) or failing output.

use trystd::env;
use trystd::io;
use trystd::io::Out;
use trystd::users;
use trystd::users::Table;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    if args.count() > 2 {
        io::eprint("usage: id [USER]");
        return 2;
    }
    let known = users::users();
    let groups = users::groups();
    let mut out = Out::to(io::STDOUT);
    if args.count() == 2 {
        let name = args.at(1);
        let user = match known.named(name) {
            Some(row) => row,
            None => {
                let mut err = Out::to(io::STDERR);
                write(inout err, "id: {}: no such user", name);
                let _ = err.line();
                return 1;
            }
        };
        let gid = known.number(user, users::USER_GID);
        write(inout out, "uid={}({})", known.number(user, users::UID), name);
        say(inout out, " gid=", groups, gid);
        say(inout out, " groups=", groups, gid);
        let mut at = 0;
        while let Some(row) = groups.next(inout at) {
            let g = groups.number(row, users::GID);
            if g != gid && groups.lists(row, name) {
                say(inout out, ",", groups, g);
            }
        }
    } else {
        let c = users::own();
        say(inout out, "uid=", known, c.ruid());
        say(inout out, " gid=", groups, c.rgid());
        if c.euid() != c.ruid() {
            say(inout out, " euid=", known, c.euid());
        }
        if c.egid() != c.rgid() {
            say(inout out, " egid=", groups, c.egid());
        }
        say(inout out, " groups=", groups, c.rgid());
        for g in c.groups() {
            if g != c.rgid() {
                say(inout out, ",", groups, g);
            }
        }
    }
    if out.line().is_ok() { 0 } else { 1 }
}

// `what`, the id `n` and its name in brackets, if `table` has one.
fn say(inout out: Out, what: [Tryte], table: Table, n: Word) {
    write(inout out, "{}{}", what, n);
    if let Some(row) = table.with(n) {
        write(inout out, "({})", table.field(row, users::NAME));
    }
}
