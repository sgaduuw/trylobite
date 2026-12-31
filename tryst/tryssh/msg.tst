// SSH's message numbers (RFC 4250, 4.1).

pub const DISCONNECT: Tryte = 1;
pub const IGNORE: Tryte = 2;
pub const UNIMPLEMENTED: Tryte = 3;
pub const DEBUG: Tryte = 4;
pub const SERVICE_REQUEST: Tryte = 5;
pub const SERVICE_ACCEPT: Tryte = 6;
pub const EXT_INFO: Tryte = 7;
pub const KEXINIT: Tryte = 20;
pub const NEWKEYS: Tryte = 21;
pub const KEX_ECDH_INIT: Tryte = 30;
pub const KEX_ECDH_REPLY: Tryte = 31;
pub const USERAUTH_REQUEST: Tryte = 50;
pub const USERAUTH_FAILURE: Tryte = 51;
pub const USERAUTH_SUCCESS: Tryte = 52;
pub const USERAUTH_BANNER: Tryte = 53;
pub const USERAUTH_PK_OK: Tryte = 60;
pub const GLOBAL_REQUEST: Tryte = 80;
pub const REQUEST_SUCCESS: Tryte = 81;
pub const REQUEST_FAILURE: Tryte = 82;
pub const CHANNEL_OPEN: Tryte = 90;
pub const CHANNEL_OPEN_CONFIRMATION: Tryte = 91;
pub const CHANNEL_OPEN_FAILURE: Tryte = 92;
pub const CHANNEL_WINDOW_ADJUST: Tryte = 93;
pub const CHANNEL_DATA: Tryte = 94;
pub const CHANNEL_EXTENDED_DATA: Tryte = 95;
pub const CHANNEL_EOF: Tryte = 96;
pub const CHANNEL_CLOSE: Tryte = 97;
pub const CHANNEL_REQUEST: Tryte = 98;
pub const CHANNEL_SUCCESS: Tryte = 99;
pub const CHANNEL_FAILURE: Tryte = 100;

// DISCONNECT reasons used here (RFC 4250, 4.2.2).
pub const DISCONNECT_PROTOCOL_ERROR: Word = 2;
pub const DISCONNECT_SERVICE_NOT_AVAILABLE: Word = 7;
pub const DISCONNECT_HOST_KEY_NOT_VERIFIABLE: Word = 9;
pub const DISCONNECT_BY_APPLICATION: Word = 11;
pub const DISCONNECT_NO_MORE_AUTH_METHODS: Word = 14;

// CHANNEL_OPEN_FAILURE reasons.
pub const OPEN_ADMINISTRATIVELY_PROHIBITED: Word = 1;
pub const OPEN_UNKNOWN_CHANNEL_TYPE: Word = 3;
