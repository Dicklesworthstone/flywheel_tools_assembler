"""pack.py [--check] [NAME..]: br's fixed texts, br/text/NAME.txt, packed into br/include/NAME_data.h. Needs the lz4 command.

A line `#### KEY` in the text file begins a page, and the page is what follows up to the next one. The header has
    NAME_packed   all pages one behind the other as one LZ4 block, for unpack.S, and 16 bytes more, since that reads 16 at a time
    NAME_off      where each page begins in the unpacked text, and the end of the last
For help the key is `ID long` or `ID short`, by the ids of line.h, and help_at[ID] is the number of the long page, with bit 15 if a short
page follows it.
--check makes nothing: it says whether the headers are what the text files give (exit 1 if one isn't).
"""
import pathlib
import re
import struct
import subprocess
import sys

BR = pathlib.Path(__file__).resolve().parent.parent


def pages(name):
    parts = re.split(r"^#### (.*)\n", (BR / "text" / f"{name}.txt").read_bytes().decode("utf-8"), flags=re.M)
    assert parts[0] == "", "text before the first page"
    return list(zip(parts[1::2], (text.encode("utf-8") for text in parts[2::2])))


def packed(data):
    """The one block in the frame that lz4 writes."""
    frame = subprocess.run(["lz4", "-12", "-B7", "--no-frame-crc", "-c"], input=data, capture_output=True, check=True).stdout
    assert frame[:4] == b"\x04\x22\x4d\x18"
    at = 7 + (8 if frame[4] & 8 else 0)
    size, = struct.unpack_from("<I", frame, at)
    block = frame[at + 4:at + 4 + size]
    assert not size >> 31 and struct.unpack_from("<I", frame, at + 4 + size) == (0,) and unpacked(block) == data
    return block


def unpacked(block):
    """As unpack.S does it."""
    out, at = bytearray(), 0

    def count_of(half):
        nonlocal at
        count = more = half
        while more in (15, 255) and (more == 255 or count == 15):
            more = block[at]
            at += 1
            count += more
            if more != 255:
                break
        return count
    while True:
        token = block[at]
        at += 1
        count = count_of(token >> 4)
        out += block[at:at + count]
        at += count
        if at == len(block):
            return bytes(out)
        back, = struct.unpack_from("<H", block, at)
        at += 2
        for _ in range(count_of(token & 15) + 4):
            out.append(out[-back])


def header(name):
    found = pages(name)
    data = b"".join(text for _, text in found)
    block = packed(data)
    lines = [f"/* {name}_data.h: made by tools/pack.py from text/{name}.txt: {len(found)} pages, {len(data)} bytes, packed {len(block)}. Don't edit. */",
             f"{name}_packed:"]
    for at in range(0, len(block), 64):
        lines.append('    .ascii "' + "".join(f"\\{byte:03o}" for byte in block[at:at + 64]) + '"')
    lines += ["    .zero 16", "    .p2align 2", f"{name}_off:"]
    at, places = 0, [0]
    for _, text in found:
        at += len(text)
        places.append(at)
    lines += ["    .word " + ", ".join(map(str, places[n:n + 16])) for n in range(0, len(places), 16)]
    if name == "help":
        order = {key: n for n, (key, _) in enumerate(found)}
        table = []
        for command in range(sum(key.endswith("long") for key in order)):
            place = order[f"{command} long"]
            short = order.get(f"{command} short")
            assert short in (None, place + 1)
            table.append(place | (0x8000 if short else 0))
        lines += [f"{name}_at:"] + ["    .hword " + ", ".join(map(str, table[n:n + 16])) for n in range(0, len(table), 16)]
    return "\n".join(lines) + "\n"


def main():
    names = [word for word in sys.argv[1:] if word != "--check"] or sorted(path.stem for path in (BR / "text").glob("*.txt"))
    stale = 0
    for name in names:
        text, path = header(name), BR / "include" / f"{name}_data.h"
        if "--check" in sys.argv:
            same = path.is_file() and path.read_text() == text
            stale += not same
            print(f"{name}: {'as the text file gives it' if same else 'NOT what the text file gives'}")
        else:
            path.write_text(text)
            print(text.split("\n", 1)[0])
    sys.exit(1 if stale else 0)


main()
