// The status line's keys, and the `:` commands typed there.

use editor::Editor;
use editor::Mode;
use normal::run_keys;
use trystd::keys::CR;
use trystd::keys::CTRL_C;
use trystd::keys::CTRL_H;
use trystd::keys::ESC;

// A key while a command or a search is typed after `prompt`.
pub fn command_key(inout ed: Editor, prompt: Tryte, key: Tryte) {
    match key {
        ESC | CTRL_C => {
            ed.msg.clear();
            leave(inout ed);
        }
        CTRL_H => {
            if ed.cmd.pop().is_none() {
                leave(inout ed);
            }
        }
        CR => {
            ed.mode = Mode::Normal;
            let cmd = replace(inout ed.cmd, Vec::new());
            if prompt == ':' {
                ed.msg.clear();
                ex(inout ed, cmd[..]);
                return;
            }
            // A search: the motion it ends becomes n, the way it went.
            if !cmd.is_empty() {
                ed.pattern = cmd;
            }
            ed.back = prompt == '?';
            let _ = ed.keys.pop();
            ed.keys.push('n');
            run_keys(inout ed);
        }
        _ => {
            if key >= ' ' {
                ed.cmd.push(key);
            }
        }
    }
}

fn leave(inout ed: Editor) {
    ed.mode = Mode::Normal;
    ed.keys.truncate(0);
}

fn trim(s: [Tryte]) -> [Tryte] from s {
    let start = s.position(fn(t) t != ' ').unwrap_or(s.len());
    let end = s.rposition(fn(t) t != ' ').unwrap_or(s.len() - 1) + 1;
    s[start..end]
}

// Run a `:` command.
pub fn ex(inout ed: Editor, typed: [Tryte]) {
    let cmd = trim(typed);
    let n = cmd.position(fn(t) t == ' ').unwrap_or(cmd.len());
    let word = cmd[..n];
    let to = trim(cmd[n..]);
    if word.same("w") {
        let _ = ed.write(to);
    } else if word.same("wq") {
        ed.quit = ed.write(to);
    } else if word.same("x") {
        ed.quit = (!ed.changed && to.len() == 0) || ed.write(to);
    } else if word.same("q!") || (word.same("q") && !ed.changed) {
        ed.quit = true;
    } else if word.same("q") {
        ed.say("No write since last change (add ! to override)");
    } else if word.same("$") {
        ed.go(ed.text.last());
    } else if word.len() > 0 {
        let digits = word.len() <= 9 && word.all(fn(t) t >= '0' && t <= '9');
        match parse_word(if digits { word } else { "" }) {
            Some(n) => ed.go(n - 1),
            None => ed.msg = format("Not an editor command: {}", cmd),
        }
    }
}
