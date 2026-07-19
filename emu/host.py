#!/usr/bin/env python3
"""OpenComputers/OpenOS emulator host.

Boots an unmodified OpenOS filesystem tree in a real terminal, outside the
game. Embeds real Lua 5.3 via lupa; the OC machine layer is implemented in
machine.lua. This host only provides: terminal output (ANSI/VT), keyboard
input (translated to OC key signals), the filesystem backend, and timing.

Exit codes: 0 = shutdown, 42 = reboot requested (run.bat loops), 1 = crash.
"""

import argparse
import atexit
import ctypes
import glob
import os
import shutil
import signal
import socket as socketlib
import sys
import threading
import time
import urllib.error
import urllib.request
from collections import deque

IS_WINDOWS = os.name == "nt"
if IS_WINDOWS:
    import msvcrt

EMU_DIR = os.path.dirname(os.path.abspath(__file__))

# extra hard disk: persistent, quota-enforced; the directory name is the
# component address (same convention as the boot filesystem / game saves)
HDD_ADDR = "d15c0001-8f2e-4b8a-9d10-52310cf00d02"
HDD_SIZE = 2 * 1024 * 1024  # 2 MB

# ---------------------------------------------------------------------------
# key translation: console input -> OpenComputers (char, LWJGL/DIK code)

DIK = {
    'a': 0x1E, 'b': 0x30, 'c': 0x2E, 'd': 0x20, 'e': 0x12, 'f': 0x21,
    'g': 0x22, 'h': 0x23, 'i': 0x17, 'j': 0x24, 'k': 0x25, 'l': 0x26,
    'm': 0x32, 'n': 0x31, 'o': 0x18, 'p': 0x19, 'q': 0x10, 'r': 0x13,
    's': 0x1F, 't': 0x14, 'u': 0x16, 'v': 0x2F, 'w': 0x11, 'x': 0x2D,
    'y': 0x15, 'z': 0x2C,
    '1': 0x02, '2': 0x03, '3': 0x04, '4': 0x05, '5': 0x06, '6': 0x07,
    '7': 0x08, '8': 0x09, '9': 0x0A, '0': 0x0B,
    ' ': 0x39, '-': 0x0C, '=': 0x0D, '[': 0x1A, ']': 0x1B, '\\': 0x2B,
    ';': 0x27, "'": 0x28, '`': 0x29, ',': 0x33, '.': 0x34, '/': 0x35,
}
SHIFTED = {
    '!': '1', '@': '2', '#': '3', '$': '4', '%': '5', '^': '6', '&': '7',
    '*': '8', '(': '9', ')': '0', '_': '-', '+': '=', '{': '[', '}': ']',
    '|': '\\', ':': ';', '"': "'", '~': '`', '<': ',', '>': '.', '?': '/',
}

# second byte after \x00 / \xe0 prefix -> (char, code, with_ctrl)
SPECIAL = {
    'H': (0, 0xC8, False),   # up
    'P': (0, 0xD0, False),   # down
    'K': (0, 0xCB, False),   # left
    'M': (0, 0xCD, False),   # right
    'G': (0, 0xC7, False),   # home
    'O': (0, 0xCF, False),   # end
    'I': (0, 0xC9, False),   # page up
    'Q': (0, 0xD1, False),   # page down
    'R': (0, 0xD2, False),   # insert
    'S': (127, 0xD3, False), # delete
    's': (0, 0xCB, True),    # ctrl+left
    't': (0, 0xCD, True),    # ctrl+right
    '\x8d': (0, 0xC8, True), # ctrl+up
    '\x91': (0, 0xD0, True), # ctrl+down
    'w': (0, 0xC7, True),    # ctrl+home
    'u': (0, 0xCF, True),    # ctrl+end
    '\x93': (127, 0xD3, True),  # ctrl+delete
    ';': (0, 0x3B, False), '<': (0, 0x3C, False), '=': (0, 0x3D, False),
    '>': (0, 0x3E, False), '?': (0, 0x3F, False), '@': (0, 0x40, False),
    'A': (0, 0x41, False), 'B': (0, 0x42, False), 'C': (0, 0x43, False),
    'D': (0, 0x44, False),                          # F1..F10
    '\x85': (0, 0x57, False), '\x86': (0, 0x58, False),  # F11, F12
}

KEY_LCONTROL = 0x1D
KEY_LMENU = 0x38


def base_code(ch):
    lower = ch.lower()
    if lower in DIK:
        return DIK[lower]
    if ch in SHIFTED:
        return DIK[SHIFTED[ch]]
    return 0


class NetConn:
    """One HTTP request or TCP connection, fed by a background thread.
    Reads never block: pending -> b"", finished -> None, failure -> error."""

    def __init__(self):
        self.buf = deque()
        self.eof = False
        self.error = None       # bytes
        self.connected = False
        self.response = None    # (code, reason bytes, headers encoded bytes)
        self.sock = None
        self.closed = False


def _encode_pairs(pairs):
    return b"\x02".join(k + b"\x01" + v for k, v in pairs)


def _decode_pairs(data):
    pairs = []
    if data:
        for entry in data.split(b"\x02"):
            k, _, v = entry.partition(b"\x01")
            if k:
                pairs.append((k.decode("utf-8", "replace"), v.decode("utf-8", "replace")))
    return pairs


class Host:
    def __init__(self, args):
        self.args = args
        self.t0 = time.monotonic()
        self.keys = deque()          # (kind, a, b): 1 down / 0 up / 2 clipboard
        self.delayed = deque()       # (fire_time, key_tuple) pending key-ups
        self.hard_irq = False        # machine-level kill switch (Ctrl+\)
        self.handles = {}
        self.next_handle = 4
        self.space_cache = {}
        self.log_file = None
        self.interactive_in = IS_WINDOWS and sys.stdin.isatty()
        self.tty_out = sys.stdout.isatty()
        self.out = sys.stdout.buffer
        self.term_restored = True

        os_dir = os.path.abspath(args.os_dir)
        tmp_dir = os.path.join(EMU_DIR, ".tmpfs")
        shutil.rmtree(tmp_dir, ignore_errors=True)
        os.makedirs(tmp_dir, exist_ok=True)
        hdd_dir = os.path.join(os.path.dirname(EMU_DIR), "opencomputers", HDD_ADDR)
        os.makedirs(hdd_dir, exist_ok=True)
        fs3_dir = os.path.join(os.path.dirname(EMU_DIR), "opencomputers", "799f9b82-3a20-41d9-9524-822a000ebe5d")
        os.makedirs(fs3_dir, exist_ok=True)
        self.roots = {1: os_dir, 2: tmp_dir, 3: hdd_dir, 4: fs3_dir}
        # capacities matching the upgraded server (boot 1MB, tmp 64KB, data 12MB)
        self.limits = {1: 1024 * 1024, 2: 64 * 1024, 3: HDD_SIZE, 4: 12 * 1024 * 1024}
        self.handle_roots = {}         # open handle -> root id
        self.nets = {}                 # internet card connections
        self.net_next = 1
        self.stdin_lines = deque()     # piped stdin, delivered line by line
        self.boot_addr = os.path.basename(os_dir.rstrip("\\/"))

        # scripted input: [(fire_time, text)]
        self.scripted = []
        for i, text in enumerate(args.type or []):
            at = args.type_at[i] if i < len(args.type_at or []) else 8.0 + 2.0 * i
            self.scripted.append([at, text.replace("\\n", "\n")])

    # -- time ---------------------------------------------------------------

    def uptime(self):
        return time.monotonic() - self.t0

    def sleep(self, seconds):
        try:
            if seconds and seconds > 0:
                time.sleep(min(float(seconds), 0.05))
        except (KeyboardInterrupt, InterruptedError):
            self.push_ctrl_key('c')

    # -- terminal -----------------------------------------------------------

    def setup_terminal(self):
        if IS_WINDOWS:
            k32 = ctypes.windll.kernel32
            k32.SetConsoleOutputCP(65001)
            if self.tty_out:
                h = k32.GetStdHandle(-11)
                mode = ctypes.c_uint32()
                if k32.GetConsoleMode(h, ctypes.byref(mode)):
                    k32.SetConsoleMode(h, mode.value | 0x0004)  # VT processing
        if self.tty_out:
            # alt screen, hide cursor, disable autowrap
            self.out.write(b"\x1b[?1049h\x1b[?25l\x1b[?7l\x1b[0m\x1b[2J\x1b[H")
            self.out.flush()
            self.term_restored = False

    def restore_terminal(self):
        if not self.term_restored:
            self.term_restored = True
            try:
                self.out.write(b"\x1b[0m\x1b[?7h\x1b[?25h\x1b[?1049l")
                self.out.flush()
            except Exception:
                pass

    def term_size(self):
        if self.args.cols and self.args.rows:
            return (self.args.cols, self.args.rows)
        if self.tty_out:
            size = shutil.get_terminal_size(fallback=(100, 30))
            return (size.columns, size.lines)
        return (100, 30)

    def write(self, data):
        try:
            self.out.write(data)
            self.out.flush()
        except (KeyboardInterrupt, InterruptedError):
            self.push_ctrl_key('c')

    # -- logging ------------------------------------------------------------

    def log(self, data):
        if self.log_file is None:
            self.log_file = open(os.path.join(EMU_DIR, "emu.log"), "ab")
        if isinstance(data, str):
            data = data.encode("utf-8", "replace")
        self.log_file.write(b"[%8.3f] " % self.uptime() + data + b"\n")
        self.log_file.flush()

    # -- keyboard -----------------------------------------------------------

    def push_key(self, char, code):
        self.keys.append((1, char, code))
        self.keys.append((0, char, code))

    def push_ctrl_key(self, letter, alt=False):
        """Synthesize Ctrl[+Alt]+letter. Key-up events are delayed so that
        OpenOS's pressed-key state checks (event.lua) reliably see them held."""
        code = DIK.get(letter, 0)
        char = ord(letter) - 96  # control character
        self.keys.append((1, 0, KEY_LCONTROL))
        if alt:
            self.keys.append((1, 0, KEY_LMENU))
        self.keys.append((1, char, code))
        release = self.uptime() + 1.2
        self.delayed.append((release, (0, char, code)))
        if alt:
            self.delayed.append((release, (0, 0, KEY_LMENU)))
        self.delayed.append((release, (0, 0, KEY_LCONTROL)))

    def handle_char(self, ch):
        cp = ord(ch)
        if ch == '\x1d':                       # Ctrl+] -> quit emulator
            self.quit(0)
        elif ch == '\x1c':                     # Ctrl+\ -> hard interrupt
            self.hard_irq = True
        elif ch == '\r' or ch == '\n':
            self.push_key(13, 0x1C)
        elif ch == '\t':
            self.push_key(9, 0x0F)
        elif ch == '\x08':
            self.push_key(8, 0x0E)
        elif ch == '\x7f':                     # ctrl+backspace
            self.keys.append((1, 0, KEY_LCONTROL))
            self.push_key(8, 0x0E)
            self.keys.append((0, 0, KEY_LCONTROL))
        elif ch == '\x1b':
            self.push_key(27, 0x01)
        elif 1 <= cp <= 26:                    # Ctrl+A .. Ctrl+Z
            self.push_ctrl_key(chr(cp + 96))
        elif cp >= 32:
            self.push_key(cp, base_code(ch))

    def handle_special(self, ch):
        entry = SPECIAL.get(ch)
        if not entry:
            return
        char, code, with_ctrl = entry
        if with_ctrl:
            self.keys.append((1, 0, KEY_LCONTROL))
            self.push_key(char, code)
            self.keys.append((0, 0, KEY_LCONTROL))
        else:
            self.push_key(char, code)

    def pump_console(self):
        if not self.interactive_in:
            return
        try:
            while msvcrt.kbhit():
                ch = msvcrt.getwch()
                if ch in ('\x00', '\xe0'):
                    self.handle_special(msvcrt.getwch())
                else:
                    self.handle_char(ch)
        except (KeyboardInterrupt, InterruptedError):
            self.push_ctrl_key('c')
        except Exception:
            pass

    def push_scripted_text(self, text):
        """Feed text as clipboard chunks; control chars 1..26 (except \\t \\n \\r)
        become Ctrl+<letter> key events so tests can drive Ctrl+C/S/W etc."""
        chunk = []
        for ch in text:
            cp = ord(ch)
            if cp == 28:                       # \x1c -> hard interrupt
                if chunk:
                    self.keys.append((2, "".join(chunk).encode("utf-8"), 0))
                    chunk = []
                self.hard_irq = True
            elif ch == "\t":                   # real tab key (completion)
                if chunk:
                    self.keys.append((2, "".join(chunk).encode("utf-8"), 0))
                    chunk = []
                self.push_key(9, 0x0F)
            elif 1 <= cp <= 26 and ch not in "\n\r":
                if chunk:
                    self.keys.append((2, "".join(chunk).encode("utf-8"), 0))
                    chunk = []
                self.push_ctrl_key(chr(cp + 96))
            else:
                chunk.append(ch)
        if chunk:
            self.keys.append((2, "".join(chunk).encode("utf-8"), 0))

    def pump_scripted(self):
        now = self.uptime()
        for entry in self.scripted:
            if entry[1] is not None and now >= entry[0]:
                self.push_scripted_text(entry[1])
                entry[1] = None

    def poll_key(self):
        if self.args.quit_at and self.uptime() >= self.args.quit_at:
            self.quit(0)
        self.pump_console()
        self.pump_scripted()
        while self.delayed and self.delayed[0][0] <= self.uptime():
            self.keys.append(self.delayed.popleft()[1])
        if self.keys:
            return self.keys.popleft()
        return None

    def take_hard_interrupt(self):
        v = self.hard_irq
        self.hard_irq = False
        return v

    def next_stdin(self):
        """One pending piped-stdin line, or None. The machine layer asks for
        these only when OpenOS is waiting at an interactive read (cursor blink
        detection), so lines are never eaten by os.sleep signal pulls."""
        if self.uptime() < self.args.stdin_at:
            return None
        if self.stdin_lines:
            return self.stdin_lines.popleft()
        return None

    def start_stdin_thread(self):
        if self.interactive_in or sys.stdin is None:
            return

        def reader():
            try:
                data = sys.stdin.buffer.read()
            except Exception:
                return
            if not data:
                return
            data = data.replace(b"\r\n", b"\n").replace(b"\r", b"\n")
            for line in data.splitlines(True):
                self.stdin_lines.append(line)

        threading.Thread(target=reader, daemon=True).start()

    # -- shutdown -----------------------------------------------------------

    def quit(self, code):
        self.restore_terminal()
        if self.log_file:
            try:
                self.log_file.flush()
            except Exception:
                pass
        os._exit(code)

    def shutdown(self, reboot):
        self.quit(42 if reboot else 0)

    # -- filesystem backend ---------------------------------------------------

    def _real(self, root, path):
        if isinstance(path, bytes):
            path = path.decode("utf-8", "replace")
        parts = []
        for seg in path.replace("\\", "/").split("/"):
            if seg in ("", "."):
                continue
            if seg == "..":
                if parts:
                    parts.pop()
                continue
            parts.append(seg)
        return os.path.join(self.roots[int(root)], *parts)

    def fs_open(self, root, path, mode):
        p = self._real(root, path)
        m = (mode or b"r")
        if isinstance(m, bytes):
            m = m.decode("ascii", "replace")
        m = m.replace("b", "")
        if m not in ("r", "w", "a"):
            return (None, b"unsupported mode")
        try:
            if m in ("w", "a"):
                os.makedirs(os.path.dirname(p), exist_ok=True)
            f = open(p, m + "b")
        except OSError as e:
            return (None, str(e).encode("utf-8", "replace"))
        h = self.next_handle
        self.next_handle += 1
        self.handles[h] = f
        self.handle_roots[h] = int(root)
        self.space_cache.pop(int(root), None)
        return h

    def fs_read(self, h, n):
        f = self.handles.get(int(h))
        if f is None:
            return (None, b"bad file descriptor")
        try:
            data = f.read(max(0, int(min(n, 1 << 20))))
        except OSError as e:
            return (None, str(e).encode("utf-8", "replace"))
        if not data:
            return None
        return data

    def fs_write(self, h, data):
        f = self.handles.get(int(h))
        if f is None:
            return (None, b"bad file descriptor")
        root = self.handle_roots.get(int(h))
        limit = self.limits.get(root)
        if limit is not None:
            try:
                pos = f.tell()
                fsize = os.fstat(f.fileno()).st_size
            except OSError:
                pos, fsize = 0, 0
            growth = pos + len(data) - fsize
            if growth > 0:
                self.space_cache.pop(root, None)  # quota needs a fresh count
                if self.fs_space(root) + growth > limit:
                    return (None, b"not enough space")
        try:
            f.write(data)
            return True
        except OSError as e:
            return (None, str(e).encode("utf-8", "replace"))

    def fs_seek(self, h, whence, offset):
        f = self.handles.get(int(h))
        if f is None:
            return (None, b"bad file descriptor")
        w = {b"set": 0, b"cur": 1, b"end": 2}.get(whence, 1)
        try:
            return f.seek(int(offset), w)
        except OSError as e:
            return (None, str(e).encode("utf-8", "replace"))

    def fs_close(self, h):
        f = self.handles.pop(int(h), None)
        self.handle_roots.pop(int(h), None)
        if f is not None:
            try:
                f.close()
            except OSError:
                pass
        return True

    def fs_list(self, root, path):
        p = self._real(root, path)
        try:
            names = os.listdir(p)
        except OSError as e:
            return (None, str(e).encode("utf-8", "replace"))
        result = []
        for name in names:
            if os.path.isdir(os.path.join(p, name)):
                name += "/"
            result.append(name)
        return "\n".join(result).encode("utf-8", "replace")

    def fs_exists(self, root, path):
        return os.path.exists(self._real(root, path))

    def fs_isdir(self, root, path):
        return os.path.isdir(self._real(root, path))

    def fs_size(self, root, path):
        p = self._real(root, path)
        try:
            if os.path.isfile(p):
                return os.path.getsize(p)
        except OSError:
            pass
        return 0

    def fs_mtime(self, root, path):
        try:
            return int(os.path.getmtime(self._real(root, path)) * 1000)
        except OSError:
            return 0

    def fs_mkdir(self, root, path):
        p = self._real(root, path)
        if os.path.exists(p):
            return False
        try:
            os.makedirs(p)
            return True
        except OSError:
            return False

    def fs_remove(self, root, path):
        p = self._real(root, path)
        try:
            if os.path.isdir(p):
                shutil.rmtree(p)
            elif os.path.exists(p):
                os.remove(p)
            else:
                return False
            self.space_cache.pop(int(root), None)
            return True
        except OSError:
            return False

    def fs_rename(self, root, a, b):
        try:
            os.replace(self._real(root, a), self._real(root, b))
            return True
        except OSError:
            return False

    def fs_space(self, root):
        root = int(root)
        cached = self.space_cache.get(root)
        now = time.monotonic()
        if cached and now - cached[0] < 5.0:
            return cached[1]
        total = 0
        for dirpath, _dirnames, filenames in os.walk(self.roots[root]):
            for name in filenames:
                try:
                    total += os.path.getsize(os.path.join(dirpath, name))
                except OSError:
                    pass
        self.space_cache[root] = (now, total)
        return total

    # -- internet card backend ----------------------------------------------

    def _new_conn(self):
        conn = NetConn()
        cid = self.net_next
        self.net_next += 1
        self.nets[cid] = conn
        return cid, conn

    def _http_worker(self, conn, url, post, headers, method):
        resp = None
        try:
            # empty ProxyHandler: the system-registry proxy on this machine is broken
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            req = urllib.request.Request(url, data=post if post else None,
                                         method=method or None)
            have_ua = False
            for k, v in headers:
                if k.lower() == "user-agent":
                    have_ua = True
                req.add_header(k, v)
            if not have_ua:
                req.add_header("User-Agent", "OpenComputers-Emulator/1.0")
            try:
                resp = opener.open(req, timeout=15)
            except urllib.error.HTTPError as e:
                resp = e  # non-2xx still carries code/headers/body
            code = int(getattr(resp, "code", None) or getattr(resp, "status", 0) or 0)
            reason = str(getattr(resp, "reason", "") or "")
            pairs = [(str(k).encode("utf-8", "replace"), str(v).encode("utf-8", "replace"))
                     for k, v in resp.headers.items()]
            conn.response = (code, reason.encode("utf-8", "replace"), _encode_pairs(pairs))
            conn.connected = True
            # read1 returns as soon as any data arrives (needed for SSE streaming)
            reader = getattr(resp, "read1", None) or resp.read
            while not conn.closed:
                chunk = reader(8192)
                if not chunk:
                    break
                conn.buf.append(chunk)
        except Exception as e:
            conn.error = str(e).encode("utf-8", "replace")
        finally:
            conn.eof = True
            try:
                if resp is not None:
                    resp.close()
            except Exception:
                pass

    def _tcp_worker(self, conn, host, port):
        try:
            sock = socketlib.create_connection((host, port), timeout=15)
            sock.settimeout(None)
            conn.sock = sock
            conn.connected = True
            while not conn.closed:
                data = sock.recv(8192)
                if not data:
                    break
                conn.buf.append(data)
        except Exception as e:
            if not conn.closed:
                conn.error = str(e).encode("utf-8", "replace")
        finally:
            conn.eof = True

    def inet_request(self, url, post, headers_enc, method):
        url_s = url.decode("utf-8", "replace")
        if not url_s.lower().startswith(("http://", "https://")):
            return (None, b"unsupported protocol")
        cid, conn = self._new_conn()
        headers = _decode_pairs(headers_enc or b"")
        method_s = method.decode("ascii", "replace") if method else None
        threading.Thread(target=self._http_worker,
                         args=(conn, url_s, post, headers, method_s),
                         daemon=True).start()
        return cid

    def inet_connect(self, host, port):
        cid, conn = self._new_conn()
        threading.Thread(target=self._tcp_worker,
                         args=(conn, host.decode("utf-8", "replace"), int(port)),
                         daemon=True).start()
        return cid

    def inet_read(self, cid, n):
        conn = self.nets.get(int(cid))
        if conn is None:
            return (None, b"bad connection descriptor")
        try:
            n = int(min(max(int(n), 0), 1 << 20))
        except (ValueError, OverflowError):
            n = 8192
        out, total = [], 0
        while conn.buf and total < n:
            chunk = conn.buf[0]
            take = min(len(chunk), n - total)
            if take == len(chunk):
                out.append(conn.buf.popleft())
            else:
                out.append(chunk[:take])
                conn.buf[0] = chunk[take:]
            total += take
        if out:
            return b"".join(out)
        if conn.error:
            return (None, conn.error)
        if conn.eof or conn.closed:
            return None
        return b""

    def inet_write(self, cid, data):
        conn = self.nets.get(int(cid))
        if conn is None:
            return (None, b"bad connection descriptor")
        deadline = time.monotonic() + 15
        while not conn.connected and not conn.error and not conn.closed:
            if time.monotonic() > deadline:
                return (None, b"connection timed out")
            time.sleep(0.05)
        if conn.error:
            return (None, conn.error)
        if conn.closed or conn.sock is None:
            return (None, b"connection is closed")
        try:
            conn.sock.sendall(data)
            return len(data)
        except OSError as e:
            return (None, str(e).encode("utf-8", "replace"))

    def inet_finish(self, cid):
        conn = self.nets.get(int(cid))
        if conn is None:
            return (None, b"bad connection descriptor")
        if conn.error:
            return (None, conn.error)
        if conn.connected:
            return True
        if conn.eof or conn.closed:
            return (None, b"connection failed")
        return False

    def inet_response(self, cid):
        conn = self.nets.get(int(cid))
        if conn is None or conn.response is None:
            return None
        return conn.response

    def inet_close(self, cid):
        conn = self.nets.get(int(cid))
        if conn is None:
            return True
        conn.closed = True
        if conn.sock is not None:
            try:
                conn.sock.close()
            except OSError:
                pass
        return True


def find_default_os_dir():
    base = os.path.dirname(EMU_DIR)
    for init in sorted(glob.glob(os.path.join(base, "opencomputers", "*", "init.lua"))):
        return os.path.dirname(init)
    return None


def main():
    parser = argparse.ArgumentParser(description="Boot OpenOS outside the game")
    parser.add_argument("--os-dir", default=None, help="OpenOS filesystem root (default: auto-detect)")
    parser.add_argument("--cols", type=int, default=None, help="force screen width")
    parser.add_argument("--rows", type=int, default=None, help="force screen height")
    parser.add_argument("--debug", action="store_true", help="write machine debug info to emu/emu.log")
    parser.add_argument("--type", action="append", help="script keyboard input (repeatable, \\n = enter)")
    parser.add_argument("--type-at", type=float, action="append", default=[],
                        help="uptime seconds at which the matching --type fires")
    parser.add_argument("--quit-at", type=float, default=None, help="exit automatically at this uptime")
    parser.add_argument("--stdin-at", type=float, default=6.0,
                        help="uptime at which piped stdin lines start being delivered")
    args = parser.parse_args()

    if not args.os_dir:
        args.os_dir = find_default_os_dir()
    if not args.os_dir or not os.path.isfile(os.path.join(args.os_dir, "init.lua")):
        sys.stderr.write("error: no OpenOS directory found (missing init.lua); use --os-dir\n")
        return 2

    host = Host(args)

    # Ctrl+C -> OpenOS soft interrupt instead of killing the emulator
    if host.interactive_in:
        signal.signal(signal.SIGINT, lambda *_: host.push_ctrl_key('c'))
        if hasattr(signal, "SIGBREAK"):
            # Ctrl+Break -> hard interrupt (kills the foreground OpenOS process)
            signal.signal(signal.SIGBREAK, lambda *_: setattr(host, "hard_irq", True))

    from lupa import lua53
    lua = lua53.LuaRuntime(encoding=None, unpack_returned_tuples=True)
    g = lua.globals()

    g[b"EMU_BOOT_ADDR"] = host.boot_addr.encode("utf-8")
    g[b"EMU_HDD_ADDR"] = HDD_ADDR.encode("utf-8")
    g[b"EMU_HDD_SIZE"] = HDD_SIZE
    g[b"EMU_DEBUG"] = bool(args.debug)

    exports = {
        b"host_uptime": host.uptime,
        b"host_sleep": host.sleep,
        b"host_write": host.write,
        b"host_term_size": host.term_size,
        b"host_poll_key": host.poll_key,
        b"host_next_stdin": host.next_stdin,
        b"host_take_hard_interrupt": host.take_hard_interrupt,
        b"host_shutdown": host.shutdown,
        b"host_exit": host.quit,
        b"host_log": host.log,
        b"fs_open": host.fs_open,
        b"fs_read": host.fs_read,
        b"fs_write": host.fs_write,
        b"fs_seek": host.fs_seek,
        b"fs_close": host.fs_close,
        b"fs_list": host.fs_list,
        b"fs_exists": host.fs_exists,
        b"fs_isdir": host.fs_isdir,
        b"fs_size": host.fs_size,
        b"fs_mtime": host.fs_mtime,
        b"fs_mkdir": host.fs_mkdir,
        b"fs_remove": host.fs_remove,
        b"fs_rename": host.fs_rename,
        b"fs_space": host.fs_space,
        b"inet_request": host.inet_request,
        b"inet_connect": host.inet_connect,
        b"inet_read": host.inet_read,
        b"inet_write": host.inet_write,
        b"inet_finish": host.inet_finish,
        b"inet_response": host.inet_response,
        b"inet_close": host.inet_close,
    }
    for name, fn in exports.items():
        g[name] = fn

    with open(os.path.join(EMU_DIR, "machine.lua"), "rb") as f:
        machine_src = f.read()

    host.start_stdin_thread()
    host.setup_terminal()
    atexit.register(host.restore_terminal)

    try:
        lua.execute(machine_src)
    except BaseException as e:  # machine bug or fatal lua error
        host.restore_terminal()
        sys.stderr.write("emulator fatal error:\n%s\n" % e)
        host.log("fatal: %s" % e)
        return 3
    finally:
        host.restore_terminal()

    return 0


if __name__ == "__main__":
    sys.exit(main())
