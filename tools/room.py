#!/usr/bin/env python3
"""How much room the kernel has left (make kernel).

    tools/room.py [SOURCE]    assemble SOURCE (default demo.s) and say how
                              full the kernel's code and data pages are

The kernel's code may run up to the firmware at the end of its NKCODE
pages, its data up to KSTACK_ROOM below the stack's top; include/kernel.s
and kernel/data.s assert both. A kernel that has outgrown either fails to
assemble, with the assert's message, and so does this.
"""

from __future__ import annotations

import json
import struct
import sys
from pathlib import Path

try:
    from tools import fs
except ImportError:  # run as a script: tools/ is on the path, not the repository
    import fs  # type: ignore[no-redef]

ROOT = Path(__file__).resolve().parent.parent


def metadata(image: bytes) -> dict:
    """A detrytus image's (.dti) metadata: its symbols and labels."""
    if image[:4] != fs.DTI_MAGIC:
        raise fs.FsError("not a detrytus image")
    (length,) = struct.unpack_from("<I", image, 4)
    return json.loads(image[8 : 8 + length])


def room(image: bytes) -> str:
    """The kernel's room in an assembled image, as make kernel reports it."""
    meta = metadata(image)
    k, labels = meta["symbols"], meta["labels"]
    code_start = k["P_KCODE"] * k["PAGE"] - 9840 - k["KOFF"]  # include/kernel.s
    code_limit = k["FW_BOOT"] - 1 - k["KOFF"]  # ... and its assert
    used = labels["kcode_end"] - code_start
    size = code_limit - code_start
    data = k["kstack_top"] - k["KSTACK_ROOM"] - labels["kdata_end"]
    return (
        f"kernel code: {used:,} of {size:,} trytes, {size - used:,} spare;"
        f" data: {data:,} spare"
    )


def main() -> int:
    source = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "demo.s"
    try:
        print(room(fs.assemble(source.resolve())))
    except fs.FsError as e:
        print(f"tools/room.py: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
