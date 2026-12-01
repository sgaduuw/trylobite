"""A setgid web root keeps giving its group through tar x: a directory
tar makes there keeps the setgid bit it inherited, so what tar then puts
in it takes the root's group too (GNU tar keeps an inherited setgid on a
directory it made, unless asked to restore exact permissions)."""

import re

from tests.test_permissions import said, shell  # noqa: F401 (fixture)


def test_tar_x_into_a_setgid_directory_keeps_its_group_all_the_way_down(shell):  # noqa: F811
    out = said(
        shell,
        "mkdir /src\nmkdir /src/site\nmkdir /src/site/css\n"
        "echo body > /src/site/css/a.css\necho hi > /src/site/index.html\n"
        "cd /src\ntar -c -f /site.tar site\ncd /\n"
        "mkdir /www\nchown 0:5 /www\nchmod 2777 /www\nls -l /\n"
        "asuser 7 7 sh -c 'cd /www && tar -x -f /site.tar'\n"
        "ls -l /www\nls -l /www/site\nls -l /www/site/css\n",
    )
    assert re.search(r"^drwxrwsrwx .* www/$", out, re.M), out
    assert "tar:" not in out, out
    rows = re.findall(
        r"^([-d][-rwxsStT]{9})\s+\d+\s+(\d+)\s+(\d+)\s+\d+ (\S+)$", out, re.M
    )
    made = {name: (mode, uid, gid) for mode, uid, gid, name in rows if uid == "7"}
    assert set(made) == {"site/", "css/", "index.html", "a.css"}, out
    for name, (_mode, _uid, gid) in made.items():
        assert gid == "5", (name, out)
    assert made["site/"][0] == "drwxr-sr-x", out
    assert made["css/"][0] == "drwxr-sr-x", out
