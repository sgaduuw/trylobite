// Tests of allowed.tst.

use allowed::Allowed;
use trystd::net::Address;

// 2026-12-31 18:30:15 UTC.
const NOW: Word = 1798741815;

fn by(options: [Tryte]) -> Result[Allowed, String] {
    Allowed::by(options, Address::parse("10.1.2.3"), NOW)
}

fn lets_in(options: [Tryte]) -> bool { by(options).is_ok() }

fn has_terminal(options: [Tryte]) -> bool { by(options).unwrap().terminal }

fn runs(options: [Tryte], command: [Tryte]) -> bool {
    by(options).unwrap().command.is_some_and(fn(c) c[..].same(command))
}

#[test]
fn no_options_allow_everything() {
    let all = by("").unwrap();
    assert(all.command.is_none());
    assert(all.terminal);
}

#[test]
fn a_command_is_what_its_quotes_hold() {
    assert(runs("command=\"echo a,b=c d\"", "echo a,b=c d"));
    assert(runs("no-pty,COMMAND=\"echo \\\"x\\\" \\n\",no-user-rc", "echo \"x\" \\n"));
    assert(runs("command=\"\"", ""));
}

#[test]
fn a_terminal_is_given_unless_an_option_says_not() {
    assert(!has_terminal("no-pty"));
    assert(!has_terminal("Restrict"));
    assert(has_terminal("restrict,pty"));
    assert(!has_terminal("pty,restrict"));
    assert(has_terminal("no-port-forwarding,no-X11-forwarding,no-agent-forwarding"));
}

#[test]
fn a_line_with_what_is_not_understood_is_not_used() {
    assert(!lets_in("no-such-option"));
    assert(!lets_in("from"));
    assert(!lets_in("command"));
    assert(!lets_in("command=echo"));
    assert(!lets_in("command=\"echo"));
    assert(!lets_in("command=\"echo\"x"));
    assert(!lets_in("command=\"a\",command=\"b\""));
    assert(!lets_in("from=\"*\",from=\"*\""));
    assert(!lets_in("no-pty,"));
    assert(!lets_in(",no-pty"));
    assert(!lets_in("no-pty,,no-user-rc"));
    assert(!lets_in("no-pty=\"yes\""));
    assert(!lets_in("no-pty no-user-rc"));
    assert(!lets_in("cert-authority"));
    assert(!lets_in("=\"\""));
}

#[test]
fn what_sshd_does_not_do_changes_nothing() {
    assert(lets_in("permitopen=\"a:1\",permitopen=\"b:2\",environment=\"A=b\",tunnel=\"0\""));
    assert(lets_in("principals=\"x\",permitlisten=\"1\",verify-required,no-touch-required"));
}

#[test]
fn from_lets_in_those_it_names() {
    assert(lets_in("from=\"10.1.2.3\""));
    assert(lets_in("from=\"192.168.0.1,10.1.*\""));
    assert(lets_in("from=\"10.1.2.?\""));
    assert(lets_in("from=\"10.1.0.0/16\""));
    assert(lets_in("from=\"10.1.2.3/32\""));
    assert(lets_in("from=\"0.0.0.0/0\""));
    assert(lets_in("from=\"fd00::/8,10.0.0.0/8,!10.1.2.4\""));
    assert(!lets_in("from=\"\""));
    assert(!lets_in("from=\"10.1.2.4\""));
    assert(!lets_in("from=\"10.1.2\""));
    assert(!lets_in("from=\"10.1.3.0/24\""));
    assert(!lets_in("from=\"10.1.2.2/32\""));
    assert(!lets_in("from=\"host.example\""));
    assert(!lets_in("from=\"[1]0.1.2.3\"")); // no pattern of OpenSSH's
}

#[test]
fn a_not_in_from_keeps_out_whatever_else_matches() {
    assert(!lets_in("from=\"*,!10.1.2.3\""));
    assert(!lets_in("from=\"!10.1.0.0/16,*\""));
    assert(!lets_in("from=\"!10.9.9.9\"")); // and alone lets nobody in
}

#[test]
fn a_network_that_is_none_uses_the_key_for_nobody() {
    assert(!lets_in("from=\"*,!10.1.2.3/16\""));
    assert(!lets_in("from=\"*,!10.1/16\""));
    assert(!lets_in("from=\"*,10.0.0.0/33\""));
    assert(!lets_in("from=\"*,10.0.0.0/\""));
    assert(!lets_in("from=\"*,/8\""));
}

#[test]
fn an_empty_entry_in_from_uses_the_key_for_nobody() {
    assert(!lets_in("from=\"10.1.2.3,\""));
    assert(!lets_in("from=\"10.1.2.3,,10.0.0.0/8\""));
    assert(!lets_in("from=\"*,!\""));
}

#[test]
fn a_space_in_from_uses_the_key_for_nobody() {
    assert(!lets_in("from=\"*, !10.1.2.3\""));
    assert(!lets_in("from=\"10.1.2.3, 192.168.0.1\""));
    assert(!lets_in("from=\"10.1.2.3,192.168.0.1\t\""));
}

#[test]
fn a_network_is_the_bits_of_its_prefix() {
    let peer = Address::parse("203.0.113.9");
    assert(Allowed::by("from=\"203.0.113.8/31\"", peer, NOW).is_ok());
    assert(Allowed::by("from=\"203.0.113.10/31\"", peer, NOW).is_err());
    assert(Allowed::by("from=\"128.0.0.0/1\"", peer, NOW).is_ok());
    assert(Allowed::by("from=\"0.0.0.0/1\"", peer, NOW).is_err());
    assert(Allowed::by("from=\"0.0.0.0/0,!203.0.113.8/29\"", peer, NOW).is_err());
}

#[test]
fn a_client_at_an_address_not_known_is_from_nowhere() {
    assert(Allowed::by("from=\"*\"", None, NOW).is_err());
    assert(Allowed::by("no-pty", None, NOW).is_ok());
}

#[test]
fn a_key_expires_after_its_moment() {
    assert(lets_in("expiry-time=\"20270101\""));
    assert(lets_in("expiry-time=\"202612311831\""));
    assert(lets_in("expiry-time=\"20261231183015Z\""));
    assert(!lets_in("expiry-time=\"20261231183014Z\""));
    assert(!lets_in("expiry-time=\"202612311830\""));
    assert(!lets_in("expiry-time=\"20261231\""));
    assert(!lets_in("expiry-time=\"19991231\""));
    assert(!lets_in("expiry-time=\"20270101\",expiry-time=\"20260101\""));
    assert(!lets_in("expiry-time=\"\""));
    assert(!lets_in("expiry-time=\"Z\""));
    assert(!lets_in("expiry-time=\"2027\""));
    assert(!lets_in("expiry-time=\"2027010\""));
    assert(!lets_in("expiry-time=\"20271301\""));
    assert(!lets_in("expiry-time=\"20270132\""));
    assert(!lets_in("expiry-time=\"20270001\""));
    assert(!lets_in("expiry-time=\"202701012400\""));
    assert(!lets_in("expiry-time=\"202701010060\""));
    assert(!lets_in("expiry-time=\"20270101000060\""));
    assert(!lets_in("expiry-time=\"2027010a\""));
    assert(!lets_in("expiry-time=\"20270101 1200\""));
    assert(!lets_in("expiry-time=\"-2027010\""));
}
