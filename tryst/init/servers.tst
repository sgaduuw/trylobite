// The servers init can start, in the order they start: one that needs
// another comes after it. The first BOOT always start; the rest when
// /etc/init names them. Which program of the image each is, the host says
// (sys::program).

use layout::CONSOLE_PROTOCOL;
use layout::DEVICES_FD;
use layout::DISK_FD;
use layout::DISK_PROTOCOL;
use layout::DK_OPEN;
use layout::FS_DEVICES;
use layout::FS_PROTOCOL;
use layout::IP_PROTOCOL;
use layout::NET_FD;
use layout::NET_PROTOCOL;
use layout::NT_OPEN;
use layout::PIPE_PROTOCOL;

pub const COUNT: Word = 6;
pub const BOOT: Word = 3; // what reading /etc/init takes
pub const CONSOLE: Word = 0;
const DISK: Word = 1;
pub const FS: Word = 2;
pub const PIPE: Word = 3;
const NET: Word = 4;
pub const NONE: Word = -1;

pub struct Server {
    pub name: [Tryte; 8], // it registers, ended by a 0
    pub version: Word, // the protocol version it must register
    pub need: Word, // the server it needs up, or NONE
    // Init asks it for a descriptor with the call `open`, and keeps that as
    // `keeps`, or NONE. Of init's children only the server that needs this
    // one inherits it: the file server the disk's, and the IP server the
    // network's, which those give to init alone (docs/kernel.md, The disk,
    // The network). Nobody inherits the file server's, which grants the
    // names of /dev.
    pub open: Word,
    pub keeps: Word,
}

pub static SERVERS: [Server; COUNT] = [
    Server {
        name: ['c', 'o', 'n', 's', 'o', 'l', 'e', 0],
        version: CONSOLE_PROTOCOL,
        need: NONE,
        open: NONE,
        keeps: NONE,
    },
    Server {
        name: ['d', 'i', 's', 'k', 0, 0, 0, 0],
        version: DISK_PROTOCOL,
        need: NONE,
        open: DK_OPEN,
        keeps: DISK_FD,
    },
    Server {
        name: ['f', 's', 0, 0, 0, 0, 0, 0],
        version: FS_PROTOCOL,
        need: DISK,
        open: FS_DEVICES,
        keeps: DEVICES_FD,
    },
    Server {
        name: ['p', 'i', 'p', 'e', 0, 0, 0, 0],
        version: PIPE_PROTOCOL,
        need: NONE,
        open: NONE,
        keeps: NONE,
    },
    Server {
        name: ['n', 'e', 't', 0, 0, 0, 0, 0],
        version: NET_PROTOCOL,
        need: NONE,
        open: NT_OPEN,
        keeps: NET_FD,
    },
    Server {
        name: ['i', 'p', 0, 0, 0, 0, 0, 0],
        version: IP_PROTOCOL,
        need: NET,
        open: NONE,
        keeps: NONE,
    },
];
