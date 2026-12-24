// Insert mode's keys.

use editor::Editor;
use editor::FAR;
use editor::Mode;
use text::Pos;
use trystd::keys::CR;
use trystd::keys::CTRL_C;
use trystd::keys::CTRL_H;
use trystd::keys::DELETE;
use trystd::keys::DOWN;
use trystd::keys::END;
use trystd::keys::ESC;
use trystd::keys::HOME;
use trystd::keys::LEFT;
use trystd::keys::RIGHT;
use trystd::keys::UP;

pub fn insert_key(inout ed: Editor, key: Tryte) {
    let p = ed.at;
    match key {
        ESC | CTRL_C => {
            ed.left_insert = Some((p.x, ed.want));
            ed.mode = Mode::Normal;
            ed.msg.clear();
            ed.set_x(p.x - 1);
        }
        CR => {
            let rest = ed.text.split(p);
            ed.text.lines.insert(p.y + 1, rest);
            ed.at.y += 1;
            ed.set_x(0);
        }
        CTRL_H => {
            if p.x > 0 {
                let _ = ed.text.lines[p.y].remove(p.x - 1);
                ed.set_x(p.x - 1);
            } else if p.y > 0 {
                let line = ed.text.lines.remove(p.y);
                ed.at.y -= 1;
                ed.set_x(FAR);
                ed.text.lines[p.y - 1].append(line[..]);
            }
        }
        DELETE => {
            if p.x < ed.line().len() {
                let _ = ed.text.lines[p.y].remove(p.x);
            }
        }
        LEFT => ed.set_x(p.x - 1),
        RIGHT => ed.set_x(p.x + 1),
        HOME => ed.set_x(0),
        END => ed.set_x(FAR),
        UP => ed.to_line(p.y - 1),
        DOWN => ed.to_line(p.y + 1),
        _ => {
            if key >= ' ' || key == '\t' {
                ed.text.lines[p.y].insert(p.x, key);
                ed.set_x(p.x + 1);
            }
        }
    }
}
