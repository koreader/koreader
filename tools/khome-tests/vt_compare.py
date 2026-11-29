#!/usr/bin/env python3
"""Compare InkTerm's VT engine with pyte (reference emulator) on the same bytes.

Synthetic edge cases plus real output captured from programs run in a pty
(vim, busybox vi, nano, less, top) at a fixed size.
Usage: python3 vt_compare.py <plugin_dir>
"""
import fcntl, os, pty, select, struct, subprocess, sys, tempfile, termios, time
import pyte

PLUGIN = sys.argv[1]
HERE = os.path.dirname(os.path.abspath(__file__))


class RefScreen(pyte.Screen):
    # pyte crashes on private SGR (e.g. vim's CSI > 4;2 m); xterm ignores it, so do we.
    def select_graphic_rendition(self, *attrs, private=False, **kw):
        if not private:
            super().select_graphic_rendition(*attrs)


def pyte_dump(rows, cols, data):
    screen = RefScreen(cols, rows)
    stream = pyte.ByteStream(screen)
    stream.feed(data)
    out = []
    for y in range(rows):
        line = screen.buffer[y]
        text = "".join(line[x].data for x in range(cols)).rstrip()
        attrs = []
        for x in range(cols):
            ch = line[x]
            if ch.data != " ":
                f = ("b" if ch.bold else "") + ("u" if ch.underscore else "") + ("r" if ch.reverse else "")
                if f:
                    attrs.append(f"{x + 1}{f}")
        out.append(text + "\t" + ",".join(attrs))
    out.append(f"cursor {screen.cursor.y + 1} {min(screen.cursor.x + 1, cols)}")
    return out


def ours_dump(rows, cols, data, chunk=7):
    with tempfile.NamedTemporaryFile(delete=False) as f:
        f.write(data)
        path = f.name
    res = subprocess.run(["luajit", os.path.join(HERE, "vt_dump.lua"), PLUGIN, str(rows), str(cols), path, str(chunk)],
                         capture_output=True, text=True)
    os.unlink(path)
    if res.returncode != 0:
        raise RuntimeError(res.stderr)
    lines = res.stdout.rstrip("\n").split("\n")
    return lines[:-1], lines[-1]


def capture(cmd, keys, rows, cols, settle=1.0):
    """Run cmd in a pty of rows x cols, type keys (list of (bytes, delay)), return all output."""
    pid, fd = pty.fork()
    if pid == 0:
        env = dict(os.environ, TERM="xterm", LANG="C.UTF-8", LC_ALL="C.UTF-8", COLUMNS=str(cols), LINES=str(rows))
        os.execvpe(cmd[0], cmd, env)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
    out = b""

    def drain(t):
        nonlocal out
        end = time.time() + t
        while time.time() < end:
            r, _, _ = select.select([fd], [], [], 0.05)
            if r:
                try:
                    out += os.read(fd, 65536)
                except OSError:
                    return
    drain(settle)
    for k, delay in keys:
        os.write(fd, k)
        drain(delay)
    try:
        os.kill(pid, 9)
        os.waitpid(pid, 0)
    except OSError:
        pass
    return out


SAMPLE = "\n".join(f"line {i:03d} The quick brown fox jumps over the lazy dog {i * 7}" for i in range(1, 200)) + "\n"
sample_path = os.path.join(tempfile.gettempdir(), "vt_sample.txt")
with open(sample_path, "w") as f:
    f.write(SAMPLE)

E = b"\x1b"
CASES = [
    ("plain text and wrap", 5, 10, b"hello world, this wraps around\r\nnext"),
    ("deferred wrap at last column", 3, 5, b"abcde\rX" + b"12345" + b"6"),
    ("CR LF BS TAB", 4, 20, b"a\tb\tc\r\nxyz\x08\x08Q\r\n\tT"),
    ("cursor movement", 6, 20, E + b"[3;5HA" + E + b"[2AB" + E + b"[10CC" + E + b"[3DD" + E + b"[BE" + E + b"[GF" + E + b"[5;20HZ"),
    ("erase in line/display", 4, 10, b"0123456789" * 4 + E + b"[2;5H" + E + b"[K" + E + b"[3;3H" + E + b"[1K" + E + b"[4;5H" + E + b"[2K" + E + b"[1;5H" + E + b"[1J"),
    ("erase below", 4, 10, b"0123456789" * 4 + E + b"[2;5H" + E + b"[J"),
    ("insert/delete chars", 2, 12, b"abcdefghij" + E + b"[1;3H" + E + b"[2@XY" + E + b"[1;8H" + E + b"[3P" + E + b"[2;1Hhello" + E + b"[2;2H" + E + b"[3X"),
    ("insert/delete lines", 6, 8, b"1\r\n2\r\n3\r\n4\r\n5\r\n6" + E + b"[2;1H" + E + b"[2L" + E + b"[5;1H" + E + b"[1M"),
    ("scroll region", 6, 10, E + b"[2;4r" + E + b"[4;1H" + b"a\nb\nc\nd" + E + b"[r" + E + b"[6;1Hend"),
    ("reverse index at top of region", 5, 10, b"1\r\n2\r\n3\r\n4\r\n5" + E + b"[2;4r" + E + b"[2;1H" + E + b"M" + E + b"Mx"),
    # pyte lacks SU/SD (CSI S/T), SCOSC/SCORC (CSI s/u) and clamps CUP wrongly in origin mode.
    ("scroll up/down (SU/SD)", 4, 6, b"a\r\nb\r\nc\r\nd" + E + b"[1S" + E + b"[2T", ["", "", "b", "c", "cursor 4 2"]),
    ("SGR attributes", 2, 30, E + b"[1mBold" + E + b"[0m " + E + b"[4mUnder" + E + b"[24m " + E + b"[7mRev" + E + b"[27m " + E + b"[1;4;7mAll" + E + b"[m n"),
    ("colours + reset", 1, 30, E + b"[31;42mRG" + E + b"[38;5;200mX" + E + b"[38;2;10;20;30mY" + E + b"[39;49mZ"),
    ("save/restore cursor", 3, 10, b"ab" + E + b"7" + E + b"[3;5Hxx" + E + b"8cd" + E + b"[s" + E + b"[1;1Hq" + E + b"[u!", ["qbcd!", "", "    xx", "cursor 1 6"]),
    ("origin mode", 6, 10, E + b"[2;5r" + E + b"[?6h" + E + b"[1;1HO" + E + b"[10;1HB" + E + b"[?6l" + E + b"[1;1HT", ["T", "O", "", "", "B", "", "cursor 1 2"]),
    ("autowrap off", 2, 5, E + b"[?7labcdefgh" + E + b"[?7h"),
    ("insert mode", 1, 10, b"abcdef" + E + b"[1;3H" + E + b"[4hXY" + E + b"[4lZ"),
    # pyte doesn't translate DEC graphics in UTF-8 mode; xterm does. Expected screens given.
    ("DEC line drawing", 3, 10, E + b"(0lqqk\r\nx  x\r\nmqqj" + E + b"(B", ["┌──┐", "│  │", "└──┘", "cursor 3 5"]),
    ("SO/SI charsets", 1, 10, E + b")0a\x0eqq\x0fq", ["a──q", "cursor 1 5"]),
    ("UTF-8 split across chunks", 1, 10, "héllo – ✓".encode()),
    ("tab stops set/clear", 2, 30, E + b"[3g" + E + b"[1;5H" + E + b"H" + E + b"[1;12H" + E + b"H\r\tA\tB\r\n\tC"),
    # pyte lacks HPA (CSI `) and REP (CSI b); xterm has both.
    ("CHA/VPA/HPA", 4, 10, E + b"[3dV" + E + b"[7GH" + E + b"[2`P", ["", "", "VP    H", "", "cursor 3 3"]),
    ("repeat char (REP)", 1, 10, b"x" + E + b"[4b", ["xxxxx", "cursor 1 6"]),
    ("DECALN", 3, 4, E + b"#8"),
    ("cursor report", 5, 10, E + b"[3;4H" + E + b"[6n" + E + b"[5n" + E + b"[c"),
    ("OSC title is ignored", 1, 20, E + b"]0;my title\x07after" + E + b"]2;t2" + E + b"\\more"),
    ("CAN aborts sequence", 1, 10, E + b"[3\x18ok"),
    ("CR at deferred wrap", 2, 4, b"abcd\rX"),
    ("backspace at deferred wrap", 2, 4, b"abcd\x08X"),
    ("full reset", 3, 10, b"junk" + E + b"[1m" + E + b"cclean"),
]

PROGRAMS = [
    ("busybox vi: open, move, insert", 24, 80, ["busybox", "vi", sample_path],
     [(b"10G", 0.3), (b"ix", 0.2), (b"INSERTED TEXT ", 0.3), (E, 0.3), (b"\x04", 0.3), (b"0", 0.3)]),
    ("vim: open, scroll, search, split", 24, 80, ["vim", "-u", "NONE", "-N", sample_path],
     [(b"30G", 0.4), (b"/fox 42\r", 0.5), (b"\x06", 0.4), (b"oNEW LINE", 0.3), (E, 0.3), (b":sp\r", 0.5), (b"\x04", 0.4)]),
    ("nano: open, page down, type", 24, 80, ["nano", "--ignorercfiles", sample_path],
     [(b"\x16", 0.5), (b"typed here", 0.4), (b"\x1b[B\x1b[B", 0.3)]),
    ("less: page, search", 24, 80, ["less", sample_path],
     [(b" ", 0.4), (b" ", 0.4), (b"/lazy dog 140\r", 0.5), (b"b", 0.4)]),
    ("busybox less", 24, 80, ["busybox", "less", sample_path],
     [(b" ", 0.4), (b"j", 0.3), (b"jjjj", 0.4)]),
    ("vim at 40 columns", 30, 40, ["vim", "-u", "NONE", "-N", sample_path],
     [(b"$", 0.3), (b"50%", 0.4), (b"dd", 0.3), (b"u", 0.3)]),
]

fails = 0
total = 0


def compare(name, rows, cols, data, chunks=(1, 7, 4096), expected=None):
    global fails, total
    if expected:
        ref = [e if e.startswith("cursor") else e + "\t" for e in expected]
        strip_attrs = True
    else:
        ref = pyte_dump(rows, cols, data)
        strip_attrs = False
    for chunk in chunks:
        total += 1
        ours, replies = ours_dump(rows, cols, data, chunk)
        if strip_attrs:
            ours = [o if o.startswith("cursor") else o.split("\t")[0] + "\t" for o in ours]
        if ours == ref:
            continue
        fails += 1
        print(f"  FAIL {name} (chunk {chunk})")
        for i, (a, b) in enumerate(zip(ours, ref)):
            if a != b:
                print(f"     row {i + 1}:\n       ours: {a!r}\n       pyte: {b!r}")
        return False
    print(f"  ok   {name}" + (f"   [{replies}]" if replies.strip() != "replies" else ""))
    return True


print("Synthetic cases")
for case in CASES:
    name, rows, cols, data = case[:4]
    compare(name, rows, cols, data, expected=case[4] if len(case) > 4 else None)

print("Real programs (output captured in a pty, then fed to both emulators)")
for name, rows, cols, cmd, keys in PROGRAMS:
    if subprocess.run(["which", cmd[0]], capture_output=True).returncode != 0:
        print(f"  skip {name} ({cmd[0]} not installed)")
        continue
    data = capture(cmd, keys, rows, cols)
    compare(f"{name} ({len(data)} bytes)", rows, cols, data, chunks=(1, 64, 65536))

print(f"\npassed: {total - fails}  failed: {fails}")
sys.exit(1 if fails else 0)
