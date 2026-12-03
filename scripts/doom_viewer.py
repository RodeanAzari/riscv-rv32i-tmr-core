#!/usr/bin/env python3
"""Doom on the board, played from the PC: shows the frames the SoC streams over
the UART and sends the keys back (the protocol: sw/doom/stream.h).

  doom_viewer.py [--port auto] [--load doom_play.bin] [--scale 3]
                 [--script keys.txt] [--shots DIR] [--frames N] [--headless]
  doom_viewer.py --check <packets> <frames>      (make doom-stream-check)

make doom-play runs it in WSL, make doom-play-win on Windows, each in a
virtualenv of its own (pygame-ce, pyserial: scripts/doom_viewer_requirements.txt).
Play from Windows: through usbipd, WSL loses about one packet in ten at
this rate (the FTDI's buffer overflows while USB/IP stalls; measured
2026-12-02), Windows' own driver none (with a 1 MiB buffer, set here).
A lost packet costs a frame: the viewer asks for a whole one and goes on. The board runs the Doom bitstream
(make impl DDR=1, make prog) with the WAD in its flash (make flash-wad);
--load sends doom_play.bin through the bootloader first (scripts/load.py).

Keys: arrows move and turn, Ctrl fires, Space opens doors, Shift runs, Alt
strafes (with the arrows), , and . strafe, Enter / Escape / Y / N for the
menus, 1-7 pick weapons, Tab the map, F1-F12 Doom's own. Close the window
to quit.

The console's text goes to the terminal, with a line of stream statistics
every 128 frames from the board (stream.c's view: drawing, coding, waiting
for the line) and the viewer's own frame rate in the window's title.

--script plays keys from a file, a line per event, "<seconds> +<key>" for
a press and "<seconds> -<key>" for a release (key names as pygame's,
e.g. return, up, left ctrl, space), timed from the first frame. --shots
saves a PNG of every 35th frame and the last; --frames stops after that
many; --headless opens no window (with --script and --shots, a run with no
one at the keyboard).
"""
import argparse
import os
import sys
import time

MARK = 0xFF
W, H = 320, 200
PIXELS = W * H

# stream.h's key codes for the keys Doom codes at 0x80 and above
KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT = 1, 2, 3, 4
KEY_FIRE, KEY_USE, KEY_RUN, KEY_STRAFE = 5, 6, 7, 8
KEY_STRAFE_L, KEY_STRAFE_R = 10, 11
KEY_F1 = 14


def decode_frame(code, prev):
    """stream.h's frame code against prev (None for a 'K' frame) -> the frame, bytearray."""
    out = bytearray(prev) if prev is not None else bytearray(PIXELS)
    pos = 0                                   # in pixels
    i = 0
    n = len(code)
    while i < n:
        op = code[i]
        i += 1
        if op < 0x80:
            if prev is None:
                raise ValueError("an unchanged run in a 'K' frame")
            pos += 2 * (op + 1)
        elif op < 0xC0:
            k = (op & 0x3F) + 1
            data = code[i:i + k]
            out[pos:pos + 2 * k:2] = data
            out[pos + 1:pos + 2 * k:2] = data
            pos += 2 * k
            i += k
        else:
            k = (op & 0x3F) + 1
            out[pos:pos + 2 * k] = code[i:i + 2 * k]
            pos += 2 * k
            i += 2 * k
        if pos > PIXELS or i > n:
            raise ValueError("code runs past the frame")
    if pos != PIXELS:
        raise ValueError(f"code covers {pos} pixels, not {PIXELS}")
    return out


class Stream:
    """Splits the board's byte stream into text and packets, as it arrives."""

    def __init__(self):
        self.buf = bytearray()
        self.text = bytearray()

    def feed(self, data):
        """Yields ('text', line), ('packet', type, payload) and ('bad', type, why)."""
        self.buf += data
        b = self.buf
        while b:
            if b[0] != MARK:
                j = b.find(MARK)
                j = len(b) if j < 0 else j
                self.text += b[:j]
                del b[:j]
                while b"\n" in self.text:
                    line, _, rest = self.text.partition(b"\n")
                    self.text = bytearray(rest)
                    yield ("text", line.decode(errors="replace").rstrip("\r"))
                continue
            if len(b) < 5:
                return
            ptype = b[1]
            length = b[2] | b[3] << 8 | b[4] << 16
            if ptype not in b"PKF" or length > 4 * PIXELS:
                yield ("bad", ptype, f"header {bytes(b[:5]).hex()}")
                del b[:1]                     # resynchronise on the next marker
                continue
            if len(b) < 5 + length + 2:
                return
            payload = bytes(b[5:5 + length])
            want = b[5 + length] | b[6 + length] << 8
            del b[:7 + length]
            if sum(payload) & 0xFFFF != want:
                yield ("bad", ptype, "sum")
                continue
            yield ("packet", ptype, payload)


def check(packets_path, frames_path):
    """make doom-stream-check: decode stream_check's packets, compare with its frames."""
    data = open(packets_path, "rb").read()
    raw = open(frames_path, "rb").read()
    want = [raw[i:i + PIXELS] for i in range(0, len(raw), PIXELS)]
    s = Stream()
    frames, texts, palettes, prev = [], [], 0, None
    for ev in s.feed(data):
        if ev[0] == "text":
            texts.append(ev[1])
        elif ev[0] == "bad":
            sys.exit(f"check: bad packet ({ev[2]})")
        elif ev[1] == ord("P"):
            assert len(ev[2]) == 768, "palette length"
            palettes += 1
        else:
            prev = decode_frame(ev[2], None if ev[1] == ord("K") else prev)
            frames.append(bytes(prev))
    assert palettes == 1, f"{palettes} palettes"
    assert len(frames) == len(want), f"{len(frames)} frames decoded, {len(want)} written"
    for i, (got, exp) in enumerate(zip(frames, want)):
        if got != exp:
            bad = next(k for k in range(PIXELS) if got[k] != exp[k])
            sys.exit(f"check: frame {i} differs, first at pixel {bad}")
    assert texts == [f"text after frame {i}" for i in range(len(want))], "console text lost"
    print(f"doom-stream-check: {len(frames)} frames decoded equal, {len(data)} bytes, text intact")


def key_code(pg, key):
    """stream.h's code for a pygame key, or None."""
    special = {
        pg.K_UP: KEY_UP, pg.K_DOWN: KEY_DOWN, pg.K_LEFT: KEY_LEFT, pg.K_RIGHT: KEY_RIGHT,
        pg.K_LCTRL: KEY_FIRE, pg.K_RCTRL: KEY_FIRE, pg.K_SPACE: KEY_USE,
        pg.K_LSHIFT: KEY_RUN, pg.K_RSHIFT: KEY_RUN, pg.K_LALT: KEY_STRAFE, pg.K_RALT: KEY_STRAFE,
        pg.K_COMMA: KEY_STRAFE_L, pg.K_PERIOD: KEY_STRAFE_R,
        pg.K_RETURN: 13, pg.K_KP_ENTER: 13, pg.K_ESCAPE: 27, pg.K_TAB: 9, pg.K_BACKSPACE: 0x7F,
    }
    for i in range(12):
        special[getattr(pg, f"K_F{i + 1}")] = KEY_F1 + i
    if key in special:
        return special[key]
    if 0x20 < key < 0x7F:                     # letters, digits, - = and the like
        return key
    return None


def find_port():
    """The Arty's UART: its FTDI's second interface (the first is JTAG)."""
    from serial.tools import list_ports
    ports = sorted((p for p in list_ports.comports() if p.vid == 0x0403 and p.pid == 0x6010),
                   key=lambda p: p.device)
    if not ports:
        sys.exit("viewer: no Arty (FTDI 0403:6010) found; is it attached here (usbipd)?")
    uart = [p for p in ports if (p.location or "").endswith(".1")]
    return (uart or ports)[-1].device


def load_script(path, pg):
    events = []
    for n, line in enumerate(open(path), 1):
        line = line.split("#", 1)[0].strip()
        if not line:
            continue
        t, ev = line.split(None, 1)
        down = ev[0] == "+"
        if ev[0] not in "+-":
            sys.exit(f"{path}:{n}: expected +key or -key")
        code = key_code(pg, pg.key.key_code(ev[1:].strip()))
        if code is None:
            sys.exit(f"{path}:{n}: no stream key for {ev[1:]!r}")
        events.append((float(t), code | (0x80 if down else 0)))
    return sorted(events)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--check", nargs=2, metavar=("PACKETS", "FRAMES"))
    ap.add_argument("--port", default="auto", help="the Arty's serial port; auto finds it (FTDI 0403:6010)")
    ap.add_argument("--baud", type=int, default=4000000)
    ap.add_argument("--load", metavar="BIN")
    ap.add_argument("--scale", type=int, default=3)
    ap.add_argument("--script")
    ap.add_argument("--shots")
    ap.add_argument("--frames", type=int, default=0)
    ap.add_argument("--headless", action="store_true")
    ap.add_argument("--until", metavar="TEXT", help="quit after a console line starting with TEXT")
    ap.add_argument("--record", metavar="FILE", help="also save every byte received")
    ap.add_argument("--replay", metavar="FILE", help="read the stream from a file (e.g. the ISA model's output)")
    args = ap.parse_args()
    if args.check:
        check(*args.check)
        return

    if args.headless:
        os.environ["SDL_VIDEODRIVER"] = "dummy"
    import pygame as pg
    import serial
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import load as loader

    pg.init()
    size = (W * args.scale, H * args.scale * 6 // 5)    # Doom's pixels are 5:6, the screen 4:3
    screen = pg.display.set_mode(size)
    pg.display.set_caption("Doom on the RV32IM SoC")
    surf = pg.Surface((W, H), depth=8)
    script = load_script(args.script, pg) if args.script else []
    if args.shots:
        os.makedirs(args.shots, exist_ok=True)

    if args.replay:
        class Replay:                        # a recorded stream: no keys go back
            def __init__(self, path):
                self.f = open(path, "rb")
            def read(self, n):
                d = self.f.read(n)
                if not d:
                    raise EOFError
                return d
            def write(self, b):
                pass
        port = Replay(args.replay)
    else:
        if args.port == "auto":
            args.port = find_port()
            print(f"viewer: the Arty is on {args.port}", flush=True)
        port = serial.Serial(args.port, args.baud, timeout=0)
        if hasattr(port, "set_buffer_size"):  # Windows: a driver buffer for ~2.5 s of stream
            port.set_buffer_size(rx_size=1 << 20, tx_size=4096)
        else:                                 # Linux: the FTDI driver's 1 ms latency timer
            try:
                port.set_low_latency_mode(True)
            except (OSError, ValueError) as e:
                print(f"viewer: no low-latency mode ({e})", flush=True)
    first = b""
    if args.load:
        port.timeout = 0.1
        first = loader.load(port, open(args.load, "rb").read())
        if first is None:
            sys.exit(1)
        port.timeout = 0
    port.write(b"\x00")                       # a whole frame first

    record = open(args.record, "wb") if args.record else None
    stream = Stream()
    frame, palette_set = None, False
    frames, t0, t_first, last_title = 0, time.monotonic(), None, 0.0
    rx_bytes, bad = 0, 0
    pending = list(script)
    data = first
    running = True
    while running:
        rx_bytes += len(data)
        if record:
            record.write(data)
        shown = False
        for ev in stream.feed(data):
            if ev[0] == "text":
                if ev[1].isprintable():          # not a lost packet's bytes
                    print(ev[1], flush=True)
                    if args.until and ev[1].startswith(args.until):
                        running = False
            elif ev[0] == "bad":
                bad += 1
                print(f"viewer: bad packet ({ev[2]}), asking for a whole frame", flush=True)
                port.write(b"\x00")
                frame = None
            elif ev[1] == ord("P"):
                p = ev[2]
                surf.set_palette([(p[3 * i], p[3 * i + 1], p[3 * i + 2]) for i in range(256)])
                palette_set = True
            elif ev[1] == ord("F") and frame is None:
                pass                          # the whole frame asked for is on its way
            else:
                try:
                    frame = decode_frame(ev[2], None if ev[1] == ord("K") else frame)
                except ValueError as e:
                    bad += 1
                    print(f"viewer: {e}, asking for a whole frame", flush=True)
                    port.write(b"\x00")
                    frame = None
                    continue
                frames += 1
                shown = True
                if t_first is None:
                    t_first = time.monotonic()
        if shown and palette_set:
            surf.get_buffer().write(bytes(frame))
            screen.blit(pg.transform.scale(surf, size), (0, 0))
            pg.display.flip()
            if args.shots and frames % 35 == 0:
                pg.image.save(surf, os.path.join(args.shots, f"frame{frames:05d}.png"))
        now = time.monotonic()
        if now - last_title > 1.0 and t_first is not None:
            fps = frames / max(now - t_first, 1e-6)
            pg.display.set_caption(f"Doom on the RV32IM SoC - {fps:.1f} fps, "
                                   f"{rx_bytes / max(now - t0, 1e-6) / 1000:.0f} kB/s, {bad} bad")
            last_title = now
        for e in pg.event.get():
            if e.type == pg.QUIT:
                running = False
            elif e.type in (pg.KEYDOWN, pg.KEYUP):
                code = key_code(pg, e.key)
                if code is not None:
                    port.write(bytes([code | (0x80 if e.type == pg.KEYDOWN else 0)]))
        if t_first is not None:
            while pending and pending[0][0] <= now - t_first:
                port.write(bytes([pending.pop(0)[1]]))
        if args.frames and frames >= args.frames:
            running = False
        try:
            data = port.read(1 << 16)
        except EOFError:
            running = False
            data = b""
        if not data:
            time.sleep(0.002)
    if args.shots and frame is not None and palette_set:
        surf.get_buffer().write(bytes(frame))
        pg.image.save(surf, os.path.join(args.shots, "last.png"))
    elapsed = time.monotonic() - (t_first or t0)
    print(f"viewer: {frames} frames in {elapsed:.1f} s, {frames / max(elapsed, 1e-6):.1f} fps, "
          f"{bad} bad packets", flush=True)
    pg.quit()


if __name__ == "__main__":
    main()
