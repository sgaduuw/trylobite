// sshunimp USER PASSWORD: sign in to sbin/sshd on this machine
// (10.0.0.2) with a password, send two messages it does not know, and
// say the number each SSH_MSG_UNIMPLEMENTED it answers names
// (tests/test_ssh.py). RFC 4253 11.4: the sequence number of the packet
// refused, not its message type (#259). Then ask for a program before a
// channel is open, and say the type of the answer.

use trystd::env;
use trystd::io;
use trystd::net;
use trystd::net::Address;
use tryssh::fault::Fault;
use tryssh::kex;
use tryssh::msg::CHANNEL_REQUEST;
use tryssh::msg::DISCONNECT_BY_APPLICATION;
use tryssh::msg::EXT_INFO;
use tryssh::msg::SERVICE_ACCEPT;
use tryssh::msg::SERVICE_REQUEST;
use tryssh::msg::UNIMPLEMENTED;
use tryssh::msg::USERAUTH_BANNER;
use tryssh::msg::USERAUTH_REQUEST;
use tryssh::msg::USERAUTH_SUCCESS;
use tryssh::transport::Receiver;
use tryssh::wire::Message;
use tryssh::wire::Reader;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    if args.count() != 3 {
        io::eprint("usage: sshunimp USER PASSWORD");
        return 2;
    }
    match try_it(args.at(1), args.at(2)) {
        Ok(_) => 0,
        Err(why) => {
            io::eprint(format("sshunimp: {}", why)[..]);
            1
        }
    }
}

fn try_it(user: [Tryte], password: [Tryte]) -> Result[(), Fault] {
    let to = Address::parse("10.0.0.2").unwrap();
    let stream = net::connect(to, 22).map_err(fn(e) Fault::Call(e))?;
    let (session, _) = kex::client(stream.fd())?;
    let mut s = session;
    let mut m = Message::of(SERVICE_REQUEST);
    m.string("ssh-userauth");
    s.tx.send(m.octets[..])?;
    if s.rx.next()? != SERVICE_ACCEPT {
        return Err(Fault::because("no user authentication"));
    }
    let mut m = Message::of(USERAUTH_REQUEST);
    m.string(user);
    m.string("ssh-connection");
    m.string("password");
    m.flag(false);
    m.string(password);
    s.tx.send(m.octets[..])?;
    loop {
        match s.rx.next()? {
            USERAUTH_SUCCESS => break,
            EXT_INFO | USERAUTH_BANNER => {}
            _ => return Err(Fault::because("not signed in")),
        }
    }
    // Types sshd does not know: from the range RFC 4250 4.1.2 keeps for
    // local extensions, and far from the sequence numbers they get.
    for kind in [199, 198][..] {
        s.tx.send([kind as Tryte][..])?;
        let seq = unimplemented(inout s.rx)?;
        println("type {} unimplemented {}", kind, seq);
    }
    let mut m = Message::of(CHANNEL_REQUEST);
    m.u32(0);
    m.string("exec");
    m.flag(true);
    m.string("echo ran");
    s.tx.send(m.octets[..])?;
    println("early exec answered {}", s.rx.next()? as Word);
    s.tx.disconnect(DISCONNECT_BY_APPLICATION, "done");
    Ok(())
}

// The number the next SSH_MSG_UNIMPLEMENTED names: `next` drops them, so
// read packets as they come.
fn unimplemented(inout rx: Receiver) -> Result[Word, Fault] {
    loop {
        if rx.packet()? == UNIMPLEMENTED {
            let mut r = Reader::new(rx.message(), 1);
            return r.u32();
        }
    }
}
