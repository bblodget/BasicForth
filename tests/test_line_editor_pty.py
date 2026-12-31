#!/usr/bin/env python3
# BasicForth — Line-editor PTY tests
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
#
# The line editor only engages on a real terminal, and horizontal scrolling only
# triggers when a line is wider than the terminal — neither of which the
# pipe-based integration suite can exercise. These tests run the REPL under a
# pseudo-terminal with a deliberately narrow window so the editor scrolls.
#
# Usage: test_line_editor_pty.py <forth-command...>
#   e.g. ./test_line_editor_pty.py ./src/arch/x86/basicforth
#        ./test_line_editor_pty.py qemu-aarch64-static ./src/arch/arm64/basicforth

import pty, os, re, sys, select, signal, time, struct, fcntl, termios

if len(sys.argv) < 2:
    print("usage: test_line_editor_pty.py <forth-command...>")
    sys.exit(2)
CMD = sys.argv[1:]
COLS = 16                      # narrow terminal: any line > ~13 chars scrolls

# Point the library search at this checkout, so a `require` inside a test
# resolves from the tree under test rather than from whatever the caller
# happened to export. Without it these tests silently depended on a sourced
# setup.sh — green in a set-up shell, three failures in a bare one.
REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
os.environ["BASICFORTH_PATH"] = os.path.join(REPO_ROOT, "src", "forth")
# ...and keep a developer's own ~/.basicforth/lib out of the run: a path that
# does not exist counts as "set", so the HOME default never applies.
os.environ["BASICFORTH_PACKAGES"] = os.path.join(REPO_ROOT, "tests",
                                             ".no-user-packages")

UP = b"\x1b[A"; DOWN = b"\x1b[B"; LEFT = b"\x1b[D"; RIGHT = b"\x1b[C"
CTRL_A = b"\x01"; CTRL_E = b"\x05"; BS = b"\x7f"

passed = failed = 0

def spawn(rows=24):
    pid, fd = pty.fork()
    if pid == 0:
        os.execvp(CMD[0], CMD); os._exit(1)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, COLS, 0, 0))
    time.sleep(0.5)
    drain(fd)                  # discard the banner
    return fd

def drain(fd, t=0.5):
    out = b""; end = time.time() + t
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.15)
        if not r:
            continue
        try:
            d = os.read(fd, 4096)
        except OSError:
            break
        if not d:
            break
        out += d
    return out

def send(fd, data, t=0.25):
    os.write(fd, data)
    return drain(fd, t)

def send_until_done(fd, data, timeout=60.0):
    # For steps whose duration depends on the host — the help scan walks the
    # whole reference corpus, which takes seconds of emulated CPU under qemu
    # and grows with the docs. A fixed drain is a guess that rots; instead
    # queue a sentinel line behind the command and read until its output
    # appears. The sentinel is echoed/executed only after the command
    # finishes, so this is deterministic at any host speed. Not safe for
    # steps that can hit the pager pause (it would eat sentinel chars).
    os.write(fd, data)
    os.write(fd, b'." PTY-STEP-DONE" cr\r')
    out = b""; end = time.time() + timeout
    while time.time() < end and b"PTY-STEP-DONE" not in out:
        r, _, _ = select.select([fd], [], [], 0.15)
        if not r:
            continue
        try:
            d = os.read(fd, 4096)
        except OSError:
            break
        if not d:
            break
        out += d
    return out

# A PTY ECHOES WHAT IT IS SENT, so `out` holds the keystrokes as well as the
# program's answer. An assertion whose needle is part of what this test typed
# therefore passes even when the program did nothing -- the same defect swept
# out of the integration suite (see docs/TODO.md), and structurally worse here,
# because there is no prompt prefix to strip and so no assert_result to hide
# behind. Assert on something the program COMPUTES: a sum, a rendered prompt,
# an error, a file's contents. If the needle appears in a b"..." literal above
# the report(), the test proves nothing.
def report(name, ok, detail=""):
    global passed, failed
    if ok:
        passed += 1; print(f"  PASS  {name}")
    else:
        failed += 1; print(f"  FAIL  {name}  {detail}")

# 1) A line wider than the terminal is submitted whole (not truncated).
#    The check is the SUM, not the typed text: a PTY echoes what it is sent, so
#    asserting on any of the characters typed here would hold even if the line
#    were never submitted -- which is the one thing this test exists to prove.
#    111111 222222 + prints 333333, which appears nowhere in the input, and it
#    sits at the END of the line, so a truncated line cannot produce it.
fd = spawn()
out = send(fd, b'." ' + b"A" * (COLS * 2) + b'" 111111 222222 + .\r')
send(fd, b"bye\r"); os.close(fd)
report("long line submitted whole", "333333" in out.decode(errors="replace"),
       "the tail of a scrolled line did not run")

# 2) Editing a scrolled line: Home + prepend (scroll left) and End + append
#    (scroll right). 8 numbers + 7 '+' fully reduce to 44; prepend 1, append
#    '+ .' -> 9 numbers, 8 '+' -> 45. A wrong cursor landing would not give 45.
fd = spawn()
send(fd, b"2 3 4 5 6 7 8 9 + + + + + + +")
send(fd, CTRL_A); send(fd, b"1 ")
send(fd, CTRL_E); out = send(fd, b" + .\r")
send(fd, b"bye\r"); os.close(fd)
report("home/end edit on a scrolled line", "45  ok" in out.decode(errors="replace"))

# 3) Regression: recalling a SHORTER line after the window scrolled on a longer
#    one must still render it (a stale-high scroll offset used to blank it).
fd = spawn()
send(fd, b'." ZQX" cr\r')               # short, uniquely-marked -> history
send(fd, b"111111 222222 +")            # long in-progress line -> window scrolls
seg = send(fd, UP, 0.5)                 # recall the short line; capture only this redraw
send(fd, b"\rbye\r"); os.close(fd)
report("recalled short line renders after scroll",
       '." ZQX"' in seg.decode(errors="replace"),
       "recall redraw was blank")

# 4) Multi-line definition: a continuation prompt ("... ") appears while a
#    definition is open, and a continuation line wider than the terminal scrolls
#    and still compiles correctly.
fd = spawn()
after_colon = send(fd, b": bigsum\r")        # open def -> continuation prompt next
send(fd, b"1 2 + 3 + 4 + 5 +\r")             # long continuation line (scrolls)
send(fd, b";\r")
result = send(fd, b"bigsum .\r")
send(fd, b"bye\r"); send(fd, b"n")           # dirty-guard: discard bigsum
os.close(fd)
report("continuation prompt shown", "..." in after_colon.decode(errors="replace"))
report("long continuation line compiles", "15  ok" in result.decode(errors="replace"))

# --- Dirty-guard: the save-first prompt only engages at a real terminal, so its
#     interactive paths are tested here (the pipe suite covers the bookkeeping).

# 5) A dirty `bye` prompts; answering n discards and exits.
fd = spawn()
send(fd, b": gw1 1 ;\r")
out = send(fd, b"bye\r")
report("dirty bye prompts save-first", "save first? (y/n)" in out.decode(errors="replace"))
out = send(fd, b"n")
report("guard n discards and exits", "Goodbye" in out.decode(errors="replace"))
os.close(fd)

# 6) Any other key cancels (the session survives); y with no current file
#    cancels too, with a hint.
fd = spawn()
send(fd, b": gw2 2 ;\r")
send(fd, b"bye\r")
out = send(fd, b"q")
report("guard other-key cancels", "(canceled)" in out.decode(errors="replace"))
alive = send(fd, b"gw2 .\r")
report("canceled exit returns to the REPL", "2  ok" in alive.decode(errors="replace"))
send(fd, b"bye\r")
out = send(fd, b"y")
report("guard y without a current file cancels",
       "no current file" in out.decode(errors="replace"))
send(fd, b"bye\r"); send(fd, b"n"); os.close(fd)

# 7) y with a current file saves, then proceeds with the exit.
import shutil, tempfile
gfd, gpath = tempfile.mkstemp(suffix=".fs", prefix="bf-guard-")
os.close(gfd)
fd = spawn()
send(fd, ("save %s\r" % gpath).encode())     # sets the current file (log still empty)
send(fd, b": gw3 3 ;\r")
send(fd, b"bye\r")
out = send(fd, b"y", 0.7)
report("guard y saves then exits",
       "saved to" in out.decode(errors="replace") and "Goodbye" in out.decode(errors="replace"))
try:
    saved = open(gpath).read()
except OSError:
    saved = ""
report("guard y wrote the definition", ": gw3 3 ;" in saved)
try:
    os.remove(gpath)
except OSError:
    pass
os.close(fd)

# 7b) A library loaded only to be used: in a scratch session a typed `require`
#     on a line of its own is not unsaved work, so `bye` leaves without asking.
fd = spawn()
send(fd, b"require shellutil.fs\r", 0.7)
out = send(fd, b"bye\r", 0.7).decode(errors="replace")
report("bye after only a require does not ask",
       "Goodbye" in out and "save first" not in out, out)
os.close(fd)

# 7c) ...but a definition typed after it is, and the guard is back.
fd = spawn()
send(fd, b"require shellutil.fs\r", 0.7)
send(fd, b": gw4 4 ;\r")
out = send(fd, b"bye\r").decode(errors="replace")
report("a require then a definition still asks", "save first? (y/n)" in out, out)
send(fd, b"n"); os.close(fd)

# 7d) With a current file the require is a change to that module: it asks.
gfd, gpath = tempfile.mkstemp(suffix=".fs", prefix="bf-guard-")
os.close(gfd)
fd = spawn()
send(fd, ("save %s\r" % gpath).encode())     # sets the current file (log still empty)
send(fd, b"require shellutil.fs\r", 0.7)
out = send(fd, b"bye\r").decode(errors="replace")
report("a require typed into a module still asks", "save first? (y/n)" in out, out)
send(fd, b"n"); os.close(fd)
try:
    os.remove(gpath)
except OSError:
    pass

# 8) `new` is guarded the same way: cancel keeps the module, n discards it.
fd = spawn()
send(fd, b": gw4 4 ;\r")
out = send(fd, b"new\r")
report("dirty new prompts save-first", "save first? (y/n)" in out.decode(errors="replace"))
send(fd, b"q")
alive = send(fd, b"gw4 .\r")
report("canceled new keeps the module", "4  ok" in alive.decode(errors="replace"))
send(fd, b"new\r"); send(fd, b"n")
gone = send(fd, b"gw4 .\r")
report("n on new discards the module", "? gw4" in gone.decode(errors="replace"))
send(fd, b"bye\r"); os.close(fd)

# 8a) Ctrl-D on an empty line submits "bye", so it exits through the dirty
#     guard like a typed bye. Mid-line and on a continuation line it is
#     ignored (text there compiles into the open definition, so a stuffed
#     bye would not run). Terminal-only: pipes never reach the line editor.
fd = spawn()
send(fd, b": gw5 5 ;\r")
out = send(fd, b"\x04")
report("ctrl-d when dirty prompts save-first",
       "save first? (y/n)" in out.decode(errors="replace"))
out = send(fd, b"n")
report("ctrl-d guard n discards and exits", "Goodbye" in out.decode(errors="replace"))
os.close(fd)
fd = spawn()
out = send(fd, b"\x04")
report("ctrl-d on a clean session exits", "Goodbye" in out.decode(errors="replace"))
os.close(fd)
fd = spawn()
send(fd, b"7 8 +"); send(fd, b"\x04")
out = send(fd, b" .\r")
report("ctrl-d mid-line is ignored", "15  ok" in out.decode(errors="replace"))
send(fd, b": gw6\r"); send(fd, b"\x04"); send(fd, b"6 ;\r")
out = send(fd, b"gw6 .\r")
report("ctrl-d on a continuation line is ignored",
       "6  ok" in out.decode(errors="replace"))
# `[` interprets INSIDE an open definition (STATE=0, prompt "> "), so STATE
# alone can't gate the exit — the open definition's hidden header must too.
send(fd, b": gw7 [\r"); send(fd, b"\x04"); send(fd, b"] 7 ;\r")
out = send(fd, b"gw7 .\r")
report("ctrl-d inside [ ... ] is ignored",
       "7  ok" in out.decode(errors="replace"))
send(fd, b"bye\r"); send(fd, b"n"); os.close(fd)

# 7c) Regression: an ABORTED definition used to leave its half-built header as
#     LATEST with F_HIDDEN set, so the guard believed a definition was open for
#     the rest of the session and Ctrl-D silently did nothing — the feature was
#     dead after any typo inside a `:`. Both abort routes, and QUIT.
for label, setup in (("after an aborted definition", [b": gw8\r", b"nosuchword\r"]),
                     ("after cancel;",               [b": gw9\r", b"cancel;\r"]),
                     ("after quit in a definition",  [b": gw10 [ quit\r"])):
    fd = spawn()
    for line in setup:
        send(fd, line)
    out = send(fd, b"\x04", 0.6).decode(errors="replace")   # should submit bye
    if "save first? (y/n)" in out:          # abandoned work may or may not dirty
        out += send(fd, b"n", 0.6).decode(errors="replace")
    report("ctrl-d works %s" % label, "Goodbye" in out)
    try:
        os.close(fd)
    except OSError:
        pass

# 8b) Data laid down AFTER a `create` — rows of `l,` or `,` on their own lines —
#     used to be dropped from `save` silently, because capture only recorded a
#     line that moved LATEST. It now also records a line that moved HERE, so
#     both forms round-trip: the colon-word idiom the lessons teach, and the
#     bare rows. Only testable here: the log records interactive lines, not
#     piped ones.
mfd, mpath = tempfile.mkstemp(suffix=".fs", prefix="bf-art-")
os.close(mfd)
fd = spawn()
send(fd, b"require graphics.fs\r", 0.7)
send(fd, b"magenta constant __\r")
send(fd, b"green constant GG\r")
send(fd, b": inv-art\r")            # a multi-line colon def: captured as one group
send(fd, b"  __ l, GG l,\r")
send(fd, b"  GG l, __ l, ;\r")
send(fd, b"create inv inv-art\r")   # single line, moves LATEST: captured
send(fd, ("save %s\r" % mpath).encode(), 0.7)
try:
    art = open(mpath).read()
except OSError:
    art = ""
report("colon-built art table survives save",
       ": inv-art" in art and "__ l, GG l," in art and "create inv inv-art" in art)
# The bare form now round-trips too: `create` logs, and the rows log because
# they moved HERE. (Regression guard for the silent-data-loss bug.)
send(fd, b"create bare\r")
send(fd, b"  7 l, 8 l,\r")
send(fd, ("save %s\r" % mpath).encode(), 0.7)
try:
    art2 = open(mpath).read()
except OSError:
    art2 = ""
report("bare create keeps its data rows (HERE moved)",
       "create bare" in art2 and "7 l, 8 l," in art2)
send(fd, b"bye\r"); os.close(fd)
try:
    os.remove(mpath)
except OSError:
    pass

# 8c) The Bitmaps lesson's module flow: save, then change a word with :e and
#     see it MUTATED in place rather than appended. Terminal-only, because :e
#     needs an active session and the capture log only records typed lines.
bfd, bpath = tempfile.mkstemp(suffix=".fs", prefix="bf-bitmaps-")
os.close(bfd)
fd = spawn()
send(fd, b"require graphics.fs\r", 0.7)
send(fd, b': inv-art  s" ..####.." row,  s" .#....#." row, ;\r')
send(fd, b"create inv inv-art\r")
send(fd, ("save %s\r" % bpath).encode(), 0.7)
send(fd, b':e inv-art  s" ..####.." row,  s" #......#" row, ;\r', 0.9)
try:
    saved_bm = open(bpath).read()
except OSError:
    saved_bm = ""
# exactly one definition, carrying the NEW art -- a plain ':' would append a
# second copy and leave the old rows in the file.
report("lesson :e mutates art in place, not appended",
       saved_bm.count("\n: inv-art") + saved_bm.startswith(": inv-art") == 1
       and "#......#" in saved_bm and ".#....#." not in saved_bm)
send(fd, b"bye\r"); os.close(fd)
try:
    os.remove(bpath)
except OSError:
    pass

# 9) Markdown rendering is terminal-only, so it can only be tested here: on a
#    PTY, help output is rendered — the "## " heading comes out bold with the
#    hashes stripped, the indented example cyan, attributes reset by line end.
#    (The pipe suite asserts the complementary half: piped output stays plain.)
os.environ["BASICFORTH_DOCS"] = os.path.join(
    REPO_ROOT, "docs", "Language-Reference")
fd = spawn()
out = send_until_done(fd, b"help allot\r")
txt = out.decode(errors="replace")
report("help heading bold, hashes stripped",
       "\x1b[1mallot" in txt and "## allot" not in txt)
report("indented example cyan", "\x1b[36m" in txt)
report("attributes reset", "\x1b[0m" in txt)
out = send(fd, b': t9 s" a *b* c" (mk-span) cr ; t9\r')
report("*italic* span rendered",
       "\x1b[3mb\x1b[0m" in out.decode(errors="replace"))
send(fd, b"\r")                # continue past a pager pause, or just re-prompt
send(fd, b"bye\r"); os.close(fd)

#    A span may go on to the next line. It is reset at the end of each and set
#    again behind the indentation, and ends with its paragraph or list item.
md_dir = tempfile.mkdtemp(prefix="md-")
with open(os.path.join(md_dir, "Spans.md"), "w") as f:
    f.write("# Spans\n\nan *it one\nit two* plain\na **bo one\nbo two** plain\n"
            "a `co one\nco two` plain\n- **li one\n  li two** plain\n"
            "an **open one\n\nnew para\n- an **open two\n- new item\n"
            "- an **open three\n\n    code\n\nlast\n")
ref_docs = os.environ["BASICFORTH_DOCS"]
os.environ["BASICFORTH_DOCS"] = md_dir
fd = spawn(rows=60)
txt = send_until_done(fd, b"help spans\r").decode(errors="replace").replace("\r\n", "\n")
for name, want in [
        ("italic", "\x1b[3mit one\x1b[0m\n\x1b[3mit two\x1b[0m plain\x1b[0m\n"),
        ("bold", "\x1b[1mbo one\x1b[0m\n\x1b[1mbo two\x1b[0m plain\x1b[0m\n"),
        ("code", "\x1b[36mco one\x1b[0m\n\x1b[36mco two\x1b[0m plain\x1b[0m\n"),
        ("list item", "\x1b[1mli one\x1b[0m\n  \x1b[1mli two\x1b[0m plain\x1b[0m\n")]:
    report("a span goes on over a line break: %s" % name, want in txt, txt)
for name, want in [("a blank line", "\n\nnew para\n"), ("a list item", "\n- new item\n"),
                   ("a code block", "\n\x1b[36m    code\x1b[0m\n\nlast\n")]:
    report("a span left open ends at %s" % name, want in txt, txt)
send(fd, b"bye\r"); os.close(fd)
shutil.rmtree(md_dir)
os.environ["BASICFORTH_DOCS"] = ref_docs

# 10) The startup banner is gated on stdout being a terminal, so its extra
#     lines are invisible to the pipe suite and can only be checked here.
#     Line 1 is the version, line 2 the copyright + no-warranty notice that
#     points at `license`, line 3 what to type next. The pipe suite asserts
#     the complementary half: `-v` stays exactly one line for scripts.
pid, fd = pty.fork()
if pid == 0:
    os.execvp(CMD[0], CMD); os._exit(1)
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
time.sleep(0.5)
banner = drain(fd, 0.8).decode(errors="replace")
send(fd, b"bye\r"); os.close(fd)
report("banner line 1: version", "*** BasicForth" in banner)
report("banner line 2: copyright and no warranty",
       "Copyright (C) 2026 Brandon Blodget" in banner and "No warranty" in banner)
report("banner line 3: what to type next",
       "`license'" in banner and "`help'" in banner and "`bye'" in banner)

# 11) LIST pages the capture log, and the pause only exists on a terminal: the
#     pipe suite sees the text but never the --more-- bar, so the pause and the
#     q-quits path can only be tested here. A short window makes a nine-line
#     program overflow one screenful.
fd = spawn(rows=8)                          # pause after screen-height-1 = 7 lines
for i in range(1, 10):
    send(fd, (": a%d %d ;\r" % (i, i)).encode(), 0.2)
paged = send(fd, b"list\r", 0.8).decode(errors="replace")
after_q = send(fd, b"q", 0.5).decode(errors="replace")
still_live = send(fd, b"1 2 + .\r", 0.4).decode(errors="replace")
send(fd, b"bye\r"); send(fd, b"n\r"); os.close(fd)
report("list pauses at a screenful", "-- more" in paged,
       "no --more-- bar in: %r" % paged)
report("list q quits mid-program", ": a9 9 ;" not in after_q,
       "kept printing after q: %r" % after_q)
report("prompt is live after quitting the pager", "3  ok" in still_live,
       "got: %r" % still_live)

# 12) Bare `sh` opens $SHELL on the terminal, and exit comes back with the stack
#     intact. The directory has a space in it, and the link a name of its own: the
#     message must show that name, and the shell must be that program.
import shutil, tempfile
sroot = tempfile.mkdtemp(prefix="bf sub shell-")
slink = os.path.join(sroot, "my-shell")
os.symlink("/bin/sh", slink)
old_shell = os.environ.get("SHELL")
for val, want in ((slink, "my-shell"), ("", "sh")):
    os.environ["SHELL"] = val
    fd = spawn()
    send(fd, b"20 3\r")
    start = send(fd, b"sh\r", 1.0).decode(errors="replace")
    inside = send(fd, b'echo "[$0]" $((40+2))\r', 0.6).decode(errors="replace")
    back = send(fd, b"exit\r", 0.6) + send(fd, b"* .\r", 0.4)
    back = back.decode(errors="replace")
    send(fd, b"bye\r"); os.close(fd)
    label = "SHELL=%s" % (want if val else "(empty)")
    report("bare sh names the shell it starts, " + label,
           "Starting a %s sub-shell; type exit to return" % want in start, start)
    report("bare sh runs that shell, " + label,
           "[%s] 42" % (val or "/bin/sh") in inside, inside)
    report("exit returns to the prompt with the stack intact, " + label,
           "60  ok" in back, back)
if old_shell is None: del os.environ["SHELL"]
else: os.environ["SHELL"] = old_shell
shutil.rmtree(sroot, ignore_errors=True)

# 13) chip, the shell front door to pkg.fs: on a terminal a question waits for
#     a key, where the pipe suite can only show it going unanswered.
import shutil
croot = tempfile.mkdtemp(prefix="bf-chip-")
cpkg = os.path.join(croot, "cp")
os.makedirs(os.path.join(cpkg, "src"))
with open(os.path.join(cpkg, "package.info"), "w") as f:
    f.write("Package: cp\nVersion: 1\nEntry: src/cp.fs\n")
with open(os.path.join(cpkg, "src", "cp.fs"), "w") as f:
    f.write(": cp-hi ;\n")
cenv = dict(os.environ,
            BASICFORTH_PACKAGES=os.path.join(croot, "root"),
            BASICFORTH_BIN=os.path.join(croot, "bin"))

def chip(args, key):
    """Run chip on a pty; send `key` once it asks. Returns (output, status)."""
    pid, fd = pty.fork()
    if pid == 0:
        cmd = CMD + [os.path.join(REPO_ROOT, "bin", "chip")] + args
        os.execvpe(cmd[0], cmd, cenv); os._exit(1)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 200, 0, 0))
    out = b""; sent = False; end = time.time() + 60
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.3)
        if not r:
            continue
        try:
            d = os.read(fd, 4096)
        except OSError:
            break
        if not d:
            break
        out += d
        if not sent and b"(y/n)" in out:
            os.write(fd, key); sent = True
    _, st = os.waitpid(pid, 0)
    os.close(fd)
    return out.decode(errors="replace"), os.waitstatus_to_exitcode(st)

out, rc = chip(["install", cpkg], b"n")
report("chip on a terminal asks, and n does nothing",
       "Install? (y/n) n" in out and "Nothing done." in out and rc == 0
       and not os.path.exists(os.path.join(croot, "root", "lib", "cp")), out)
out, rc = chip(["install", cpkg], b"y")
report("chip on a terminal takes y and installs",
       "Install? (y/n) y" in out and "cp installed." in out and rc == 0
       and os.path.islink(os.path.join(croot, "root", "lib", "cp")), out)
shutil.rmtree(croot, ignore_errors=True)

# 14) Ctrl-C. It stops the program and not BasicForth, and a program may CATCH
#     it as -28. Every step waits for what it expects instead of for a fixed
#     time, since a loop printing under qemu is slow to drain. None of the
#     awaited text is ever typed: "interrupted", -28 and the sums come from the
#     program, and KEPT is checked by its length, printed as a number.
CTRL_C = b"\x03"
ctroot = tempfile.mkdtemp(prefix="bf-ctrl-c-")

class Session:
    """BasicForth on a terminal 100 columns wide."""
    def __init__(self, *args):
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            os.execvp(CMD[0], CMD + list(args)); os._exit(1)
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ,
                    struct.pack("HHHH", 24, 100, 0, 0))
        self.status = None
    def until(self, want, timeout=30.0):
        """Read until `want` shows up. Returns the tail that was read."""
        out = b""; end = time.time() + timeout
        while want not in out and time.time() < end:
            r, _, _ = select.select([self.fd], [], [], 0.1)
            if not r:
                continue
            try:
                d = os.read(self.fd, 65536)
            except OSError:
                break
            if not d:
                break
            out = (out + d)[-200000:]
        self.ok = want in out
        self.last = out[-300:]
        return self.ok
    def keys(self, data):
        os.write(self.fd, data)
    def run(self, line, want=b" ok\r\n> "):
        self.keys(line + b"\r")
        return self.until(want)
    def stop(self, want=b"interrupted\r\n> ", after=0.3):
        time.sleep(after)               # let the program get going
        self.keys(CTRL_C)
        return self.until(want)
    def alive(self, text=b"20 22 + .", want=b"42  ok"):
        """The prompt answers, and what was defined earlier is still there."""
        return self.run(text, want) and self.run(b"kept .", b"7531  ok")
    def ended(self, timeout=10.0):
        """Wait for the process to end; its exit code, or -signal."""
        end = time.time() + timeout
        while time.time() < end:
            pid, st = os.waitpid(self.pid, os.WNOHANG)
            if pid:
                return os.waitstatus_to_exitcode(st)
            drain(self.fd, 0.1)
        return None
    def close(self):
        try:
            os.kill(self.pid, 9); os.waitpid(self.pid, 0)
        except (OSError, ChildProcessError):
            pass
        os.close(self.fd)

def ctrl_c_file(name, text):
    path = os.path.join(ctroot, name)
    with open(path, "w") as f:
        f.write(text)
    return path

# The first session is started with SIGINT ignored, as a shell leaves it for
# anything run in the background. The terminal's Ctrl-C has to work all the same.
old_int = signal.signal(signal.SIGINT, signal.SIG_IGN)
t = Session(); t.until(b"> ")
signal.signal(signal.SIGINT, old_int)
for l in (b": kept 7500 31 + ;",
          b": hello  begin .\" Hi \" again ;",
          b": quiet  begin again ;",
          b": play  ['] hello catch  dup -28 = if  drop 1234 4321 + .  else  throw  then ;",
          b"variable round",
          b": tock  begin  round @ 40 + .  20 ms  again ;",
          b": deaf  0 round !  begin  1 round +!  ['] tock catch drop  again ;"):
    t.run(l)
t.run(b"hello", b"Hi Hi Hi")
report("ctrl-c stops a printing loop", t.stop(after=0) and t.alive(), t.last)
t.keys(b"quiet\r")
report("ctrl-c stops a silent loop", t.stop() and t.alive(), t.last)
# Nothing in this loop is a call: the primitives are copied into it, so the press
# lands in the code region, between any two of their instructions.
t.run(b": churn  1 2 3  begin rot swap over + 1- nip dup 2dup 2drop again ;")
churned = True
for i in range(5):
    t.keys(b"churn\r")
    churned = t.stop(after=0.05 + 0.03 * i) and t.alive() and churned
report("ctrl-c stops a loop of copied primitives, wherever it lands", churned, t.last)
# Caught, it gives back the stack as it was, with nothing, one item and two on it
# before. The first loop has three of its own there, and its top is anywhere; the
# second never touches the stack at all.
t.run(b": held  ['] churn catch .s ;  : idle  ['] quiet catch .s ;")
t.run(b": empty  depth 0 ?do drop loop ;")
held = True
for i in range(12):
    before, want = ((b"", b"<1> -28 "), (b"7 ", b"<2> 7 -28 "),
                    (b"7 8 ", b"<3> 7 8 -28 "))[i % 3]
    t.keys(before + (b"held\r" if i < 9 else b"idle\r"))
    held = t.stop(want + b" ok\r\n> ", 0.05 + 0.017 * i) and held
    t.run(b"empty")
report("a caught ctrl-c gives back the stack, wherever it lands", held, t.last)
# A counted loop has its items in registers while it runs. The depth is as it was, and
# with nothing to catch it the stack is empty.
t.run(b": turning  1 0 do rot 1+ -rot swap 1+ swap 1+ 0 +loop ;")
t.run(b": held2  ['] turning catch . depth . ;")
held = True
for i in range(5):
    t.keys(b"5 6 7 held2\r")
    held = t.stop(b"-28 3  ok\r\n> ", 0.05 + 0.017 * i) and held
    t.run(b"empty")
report("a caught ctrl-c gives back the depth in a counted loop", held, t.last)
# So it has its locals. They go with their frame, and the word with the CATCH has its own.
t.run(b": spins {: a b :} 1 0 do a 1+ to a b a xor to b 0 +loop a ;")
t.run(b": held3 {: a b :} a 1+ to a a b ['] spins catch . 2drop a . b . ;")
t.run(b"include " + os.path.join(REPO_ROOT, "tests", "rstack.fs").encode())
t.run(b"rs-mark")
held = True
for i in range(5):
    t.keys(b"5 9 held3 rs-back? . depth .\r")
    held = t.stop(b"-28 6 9 -1 0  ok\r\n> ", 0.05 + 0.017 * i) and held
report("a caught ctrl-c in a loop with locals leaves those of the catcher", held, t.last)
t.keys(b"5 6 7 turning\r")
report("ctrl-c stops a counted loop, and empties the stack",
       t.stop() and t.alive(b"depth 7500 + .", b"7500  ok"), t.last)
# Nearly all of the time here goes by inside FILL, in this program's own code.
t.run(b"40000000 allocate drop constant big")
t.run(b": filler  begin big 40000000 7 fill again ;")
t.keys(b"filler\r")
report("ctrl-c stops a loop inside a primitive", t.stop() and t.alive(), t.last)
# The whole of the code region counts as Forth: what follows is compiled in the last
# MB of it, by way of a dictionary record that says to go on from there.
t.run(b"create rec (dict-record) allot  rec (dict-save)")
t.run(b"(regions) 8 + @ 1048576 - rec 24 + !  rec (dict-restore)")
t.run(b": quiet2  begin again ;")
t.keys(b"quiet2\r")
report("ctrl-c stops a loop at the far end of the code region",
       t.stop() and t.alive(b"' quiet2 (regions) 8 + @ 1048577 - u> 43 + .", b"42  ok"), t.last)
t.keys(b"key drop\r")
report("ctrl-c stops a program waiting for a key", t.stop() and t.alive(), t.last)
t.keys(b"600000 ms\r")
report("ctrl-c stops a program that sleeps", t.stop() and t.alive(), t.last)
t.run(b"play", b"Hi Hi Hi")
report("a program can catch ctrl-c as -28", t.stop(b"5555  ok\r\n> ", 0)
       and t.alive(), t.last)
# `deaf` prints the number of its round over and over, 41 and then 42 and 43, so
# the next number says that a press was caught. The pause makes the second press
# a slow one, and the third follows as soon as the second has been answered.
t.run(b"deaf", b"41 ")
t.keys(CTRL_C)
caught_one = t.until(b"42 ") and b"interrupted" not in t.last
time.sleep(1.0)
t.keys(CTRL_C); caught_one = t.until(b"43 ") and caught_one
t.keys(CTRL_C)
report("two quick ctrl-c's beat a program that catches everything",
       caught_one and t.until(b"interrupted\r\n> ") and t.alive(), t.last)

# At the prompt it gives up the line, and leaves the stack alone.
t.run(b"11 22")
t.keys(b"33 44 half typed"); t.until(b"typed")
report("ctrl-c at the prompt drops the line and keeps the stack",
       t.stop(b"^C\r\n> ") and t.run(b"depth . + .", b"2 33  ok")
       and t.alive(), t.last)
t.run(b"5")
t.run(b": broken  if", b"... ")
report("ctrl-c in an open definition abandons it",
       t.stop(b"^C\r\n> ") and t.run(b"broken", b"? broken")
       and t.run(b"depth .", b"1  ok") and t.run(b"drop") and t.alive(), t.last)

# Half way through compiling, caught and not: nothing half built survives.
t.run(b": spin  begin again ; immediate")
t.run(b": load1  s\" : half 1 spin ;\" evaluate ;")
t.run(b": load2  ['] load1 catch . ;")
t.keys(b"load1\r")
report("ctrl-c inside a definition being loaded, uncaught",
       t.stop() and t.run(b"half", b"? half") and t.alive(), t.last)
t.keys(b"load2\r")
report("ctrl-c inside a definition being loaded, caught",
       t.stop(b"-28  ok\r\n> ") and t.run(b"half", b"? half") and t.alive(),
       t.last)

# A child process has the terminal: the key is the child's, not ours.
t.keys(b"sh sleep 600\r")
report("ctrl-c in a shell command ends the command only",
       t.stop(b" ok\r\n> ", 1.0) and t.alive(), t.last)
t.run(b"require shellutil.fs")
t.run(b": cap  (cmd0) s\" sleep 600\" (cmd+)  (cmd-line1) ;")
stopped = True
for i in range(10):                     # more than there are pipe slots
    t.keys(b"cap\r")
    stopped = t.stop(after=0.4) and stopped
t.run(b": cap2  (cmd0) s\" echo $((40+3))\" (cmd+)  (cmd-line1) drop  (cmd-ln) swap type cr ;")
report("ctrl-c while reading from a command leaks no pipes",
       stopped and t.run(b"cap2", b"43\r\n") and t.alive(), t.last)

# C code cannot be stopped part way: the break waits for it to return.
t.run(b"require ffi.fs")
t.run(b"s\" libc.so.6\" dlopen s\" usleep\" dlsym constant usleep")
t.run(b": naps  begin  2000 1 usleep (ccall) drop  again ;")
t.keys(b"naps\r")
report("ctrl-c stops a loop of C calls", t.stop() and t.alive(), t.last)

# A worker thread spinning beside the REPL must not swallow the signal.
t.run(b"require threads.fs")
t.run(b"' quiet thread 2drop")
t.keys(b"key drop\r")
report("ctrl-c reaches the program past a busy worker",
       t.stop() and t.alive(), t.last)
t.close()

# A C call that never returns: the break cannot be delivered, so a press says
# what another one will do, and the one after that does it.
t = Session(); t.until(b"> ")
t.run(b"require threads.fs")
t.run(b": quiet  begin again ;")
t.keys(b"' quiet thread drop join\r"); time.sleep(1.0)
t.keys(CTRL_C); time.sleep(0.8)
report("ctrl-c in a stuck C call warns first",
       t.stop(b"unsaved work is lost", 0) and t.ended(0.5) is None, t.last)
t.keys(CTRL_C)
report("...and then ends BasicForth", t.ended() == -2)
t.close()

# ON-START: the loop a file starts by itself can be stopped, and the session
# behind it is complete (the file is current, so RELOAD knows what to read).
boot = ctrl_c_file("boot.fs", ": kept 7500 31 + ;\n"
                   ": on-start  begin .\" Hi \" again ;\n")
t = Session(boot); t.until(b"Hi Hi Hi")
report("ctrl-c stops a loop started by on-start",
       t.stop(after=0) and t.alive(), t.last)
t.run(b"reload", b"Hi Hi Hi")
report("...and again after reload",
       t.stop(b"interrupted\r\n ok\r\n> ", 0) and t.alive(), t.last)
t.close()

# examples/intro.fs, the program of the introductory video: it asks a name, draws
# a border, and types the greeting a character at a time in changing colors until
# a key is pressed. With the escape sequences taken out, the greeting is there.
t = Session(os.path.join(REPO_ROOT, "examples", "intro.fs"))
t.until(b"What is your name? ")
asked = t.ok
t.keys(b"Ada\r")
t.until(b"!")                           # the end of a first title
time.sleep(0.5)                         # a few more of them
t.keys(b" ")
t.until(b"\x1b[2J\x1b[H> ") or t.until(b"> ")
shown = re.sub(rb"\x1b\[[0-9;?]*[A-Za-z]", b"", t.last)
report("examples/intro.fs asks a name and shows the greeting until a key",
       asked and t.ok and b"Hello, Ada!" in shown, t.last)
report("...and its words are there at the prompt afterwards",
       t.run(b"greet", b"Hello, Ada! ok"), t.last)
t.close()

# A file that runs its program while it loads is a script: it dies of SIGINT,
# unless it catches.
t = Session(ctrl_c_file("top.fs", ": go  begin .\" Hi \" again ;\ngo\n"))
t.until(b"Hi Hi Hi"); t.keys(CTRL_C)
report("ctrl-c ends a script", t.ended() == -2)
t.close()
t = Session(ctrl_c_file("top2.fs", ": go  begin .\" Hi \" again ;\n"
                        "' go catch negate 2 + bye-code\n"))
t.until(b"Hi Hi Hi"); t.keys(CTRL_C)
report("a script can catch ctrl-c", t.ended() == 30)
t.close()

# A word that ends by calling itself is a loop with the optimizations on. The
# second one ends in `recurse exit`, and holds a local.
t = Session(); t.until(b"> ")
t.run(b": kept 7500 31 + ;")
t.run(b"true (optimize) !")
t.run(b": spin  recurse ;")
t.run(b": spin2  {: a :} a 1+ recurse exit ;")
t.keys(b"spin\r")
report("ctrl-c stops an endless tail recursion", t.stop() and t.alive(), t.last)
t.keys(b"0 spin2\r")
report("...and one with a local, at exit", t.stop() and t.alive(), t.last)
t.close()

# A load cut short leaves nothing behind that stops the file, once corrected,
# from loading again. The retry must print a sum: "already loading -- skipped"
# would also come back with a clean prompt. The file prints 42 when it has got to
# its loop. The second of two quick presses may stop what the first one left, or
# find the prompt back, and there it takes the next key if none was being waited
# for. So what is typed next is a line that can lose its first one, and its
# answer says that both presses are over.
part = os.path.join(ctroot, "part.fs")
inc = b"include " + part.encode()
t = Session(); t.until(b"> ")
t.run(b": kept 7500 31 + ;")
t.run(b": inc  s\" " + part.encode() + b"\" included ;")
t.run(b": inc2  ['] inc catch .  (loading?) . ;")
for name, line, quick, want in (
        ("ctrl-c", inc, False, b"interrupted\r\n> "),
        ("two quick ctrl-c's", inc, True, b"63  ok\r\n> "),
        ("a caught ctrl-c", b"inc2", False, b"-28 0  ok\r\n> ")):
    ctrl_c_file("part.fs", ": spin  begin again ;\n21 2 * . spin\n")
    begun = t.run(line, b"42 ")
    t.keys(CTRL_C)
    if quick:
        time.sleep(0.05); t.keys(CTRL_C + b" 21 3 * .\r")
    stopped = t.until(want) and begun
    ctrl_c_file("part.fs", "600 60 + 6 + .\n")
    report("a file stopped by %s can be loaded again" % name,
           stopped and t.run(inc, b"666") and t.alive(), t.last)
t.close()

# A definition that is stopped half way gives back the string space its strings
# took, and its header and code, whoever drops it: the prompt, an uncaught break, or
# CATCH.
ctrl_c_file("part.fs", ": t  s\" lost lost\"\n  [ 21 2 * . spin ]\n")
t = Session(); t.until(b"> ")
for l in (b": old s\" older\" ;", b": kept 7500 31 + ;", b": spin  begin again ;",
          b": inc  s\" " + part.encode() + b"\" included ;",
          b": inc2  ['] inc catch . ;", b"variable n",
          b"variable nh  variable nc  variable nd  variable nl",
          b": used  (strings) nip n @ - (header-here) nh @ - + (code-here) nc @ - +",
          b"  here nd @ - + (latest@) nl @ - + 7000 + . ;",
          b"(strings) nip n !  (header-here) nh !  (code-here) nc !  here nd !  (latest@) nl !"):
    t.run(l)
lost = (b": t  s\" lost lost\"", b"  .\" more\"")
said = b"interrupted\r\n> "
for name, lines, typed, shown, after in (
        ("at the prompt", lost, b"half", b"half", b"^C\r\n> "),
        ("in brackets", lost, b"[ 21 2 * . spin ]\r", b"42 ", said),
        ("in a file", (), b"inc\r", b"42 ", said),
        ("in a file, caught", (), b"inc2\r", b"42 ", b"-28  ok\r\n> ")):
    began = all([t.run(l, b"... ") for l in lines])
    t.keys(typed)
    began = t.until(shown) and began
    stopped = t.stop(after)
    report("a definition stopped %s gives back all it took" % name,
           began and stopped and t.run(b"used", b"7000  ok") and t.alive(), t.last)
report("...and the ones before it are whole",
       t.run(b": new2 s\" ne\" ; new2 type old type", b"neolder ok"), t.last)
t.close()

# Any instruction can be the one interrupted. A loop that interprets, defines,
# copies and frames locals is stopped over and over at whatever moment it has
# reached, caught and uncaught by turns, and must leave a working system.
t = Session(); t.until(b"> ")
for l in (b": kept 7500 31 + ;", b"create buf 4000 allot",
          b": loc  {: a b :} a b + ;", b"create rec (dict-record) allot"):
    t.run(l)
for l in (b": work  begin  rec (dict-save)  buf buf 8 + 3000 move",
          b"  s\" 1 2 + drop\" evaluate  s\" : w1 1 2 + ;\" evaluate",
          b"  s\\\" : w0 c\\\" abc\\\" .\\\" def\\\" ;\" evaluate",
          b"  s\" create w2 5 , 7 constant w3 8 value w4 defer w5\" evaluate"):
    t.run(l, b"... ")
t.run(b"  3 4 loc drop  rec (dict-restore)  again ;")
t.run(b": work2  ['] work catch drop ;")
bad = ""
for i in range(60):
    caught = i % 2
    t.keys(b"work2\r" if caught else b"work\r")
    time.sleep(0.02 + (i * 7 % 23) / 500.0)
    t.keys(CTRL_C)
    if not t.until(b"> "):
        bad = "no prompt after break %d: %r" % (i, t.last); break
    if i % 10 == 9 and not (t.run(b": w6 20 22 + ; w6 .", b"42  ok")
                            and t.run(b"depth .", b"0  ok") and t.alive()):
        bad = "broken after break %d: %r" % (i, t.last); break
report("60 breaks at arbitrary moments leave a working system", not bad, bad)
t.close()

# 15. buffered output. What matters is WHEN a piece of output arrives, which
# only a reader on the other end can see. `idle` waits without asking the system
# for anything, so nothing is sent on its account.
def arrivals(s, marks, timeout=20.0):
    """When each mark was first seen, in seconds; None for one that never was."""
    out = b""; seen = {}; end = time.time() + timeout
    while len(seen) < len(marks) and time.time() < end:
        r, _, _ = select.select([s.fd], [], [], 0.1)
        if r:
            try:
                out += os.read(s.fd, 65536)
            except OSError:
                break
        for m in marks:
            if m in out and m not in seen:
                seen[m] = time.time()
    s.last = out[-300:]
    return [seen.get(m) for m in marks]

def gap(s, line, keys=None):
    """Seconds from `held` to `done`. `keys` are typed once `held` is here."""
    s.keys(line + b"\r")
    if keys:
        t0 = arrivals(s, [b"held"])[0]
        time.sleep(0.4); s.keys(keys)
        t1 = arrivals(s, [b"done", b"ok\r\n> "])[0]
    else:
        t0, t1, _ = arrivals(s, [b"held", b"done", b"ok\r\n> "])
    return None if t0 is None or t1 is None else t1 - t0

t = Session(); t.until(b"> ")
for l in (b"require ffi.fs",
          b": idle ( ms -- )  ms@ + begin ms@ over > until drop ;",
          b"variable p  variable n  0 n !",
          b"s\" libc.so.6\" dlopen s\" getpid\" dlsym value getpid"):
    t.run(l)
for name, words, early in (
        ("nothing sends it",        b"",                               False),
        ("cr does not send it",     b"cr 3 3 at-xy",                   False),
        ("a caught throw does not", b"['] boom catch drop",            False),
        ("flush sends it",          b"flush",                          True),
        ("unbuffered sends it",     b"unbuffered",                     True),
        ("key? sends it",           b"key? drop",                      True),
        ("ms sends it",             b"1 ms",                           True),
        ("stderr output sends it",  b"s\" !\" stderr write-file drop", True),
        ("a C call sends it",       b"0 getpid (ccall) drop",          True),
        ("open-pipe sends it",      b"s\" true\" r/o open-pipe drop p !", True),
        ("a full buffer sends it",  b"9000 0 do [char] x emit loop",   True)):
    t.run(b": boom 5 throw ;")
    t.run(b": t1  buffered .\" held\" " + words + b" 600 idle .\" done\" ;")
    g = gap(t, b"t1")
    report("buffered: " + name, g is not None and (g > 0.3) == early,
           "gap %r %r" % (g, t.last))
for name, words, keys in (
        ("key",       b"key drop",                       b"k"),
        ("accept",    b"pad 10 accept drop",             b"ab\r"),
        ("read-file", b"pad 1 stdin read-file 2drop",    b"k\r")):
    t.run(b": t1  buffered .\" held\" " + words + b" .\" done\" ;")
    g = gap(t, b"t1", keys)
    report("buffered: %s sends it before waiting" % name,
           g is not None and g > 0.3, "gap %r %r" % (g, t.last))
t.run(b": t1  buffered unbuffered .\" held\" 600 idle .\" done\" ;")
g = gap(t, b"t1")
report("unbuffered goes back to printing at once", g and g > 0.3, t.last)
t.run(b": on  buffered ;"); t.run(b"on")
t.run(b": t1  .\" held\" 600 idle .\" done\" ;")
g = gap(t, b"t1")
report("buffered ends at the prompt", g and g > 0.3, t.last)
t.run(b"require threads.fs")
t.run(b": w  .\" held\" 600 idle ;")
t.run(b": t1  buffered ['] w thread drop join 2drop .\" done\" ;")
g = gap(t, b"t1")
report("a worker's output is not saved up", g and g > 0.3, t.last)

# Ctrl-C at any instruction, the write included, loses nothing and repeats
# nothing. The signal is sent directly: typed, it makes the terminal throw away
# output of its own. One number can be missing per break, counted but not yet
# printed when the break came.
t.run(b": count  buffered begin 1 n +! cr n @ . again ;")
bad = ""; last = 0; lines = 0
for i in range(60):
    t.keys(b"count\r"); time.sleep(0.01 + (i * 7 % 23) / 1000.0)
    buf = b""
    stop_at = time.time() + 0.02 + (i * 5 % 11) / 1000.0
    while time.time() < stop_at:
        if select.select([t.fd], [], [], 0.002)[0]:
            buf += os.read(t.fd, 65536)
    os.kill(t.pid, signal.SIGINT)
    end = time.time() + 20
    while b"interrupted\r\n" not in buf and time.time() < end:
        if select.select([t.fd], [], [], 0.1)[0]:
            buf += os.read(t.fd, 65536)
    nums = [int(x) for x in re.findall(rb"\n(\d+)", buf)]
    for k, v in enumerate(nums):
        if not (v == last + 1 or (k == 0 and v == last + 2)):
            bad = "break %d: %d came after %d" % (i, v, last); break
        last = v
    lines += len(nums)
    if bad or b"interrupted" not in buf:
        bad = bad or "break %d: no prompt %r" % (i, buf[-200:]); break
    drain(t.fd, 0.02)
report("60 breaks neither lose nor repeat buffered output",
       not bad and lines > 1000, bad or "only %d lines" % lines)
t.close()

# A caught Ctrl-C in the middle of `buffered` or `unbuffered` must not leave the
# system believing that output is being saved when none is: a worker could then
# never close stdout. The exit code is the ior of that close, plus 40.
#
# The break can also land while buffering really is on, and then it stays on
# and "busy" (16) is the right answer. So each run shows which it was: `held`
# arrives with `done` if output is being saved, 400 ms ahead of it if not.
flip = ctrl_c_file("flip.fs", """require threads.fs
variable r
: c  stdout close-file r ! ;
: idle ( ms -- )  ms@ + begin ms@ over > until drop ;
: flip  ." Hi Hi Hi"  begin buffered unbuffered again ;
: go  ['] flip catch drop  ." held" 400 idle ." done"
      ['] c thread drop join 2drop  r @ 40 + bye-code ;
go
""")
runs = []
for i in range(12):
    t = Session(flip); t.until(b"Hi Hi Hi")
    time.sleep(0.05 + (i * 5 % 7) / 1000.0)
    t.keys(CTRL_C)
    t0, t1 = arrivals(t, [b"held", b"done"])
    # None: a marker never came, so the run proves nothing and must not pass.
    saving = None if t0 is None or t1 is None else t1 - t0 < 0.2
    runs.append((t.ended(), saving)); t.close()
report("a ctrl-c caught inside buffered leaves stdout free to close, or saving",
       all(r in ((40, False), (56, True)) for r in runs), runs)
shutil.rmtree(ctroot, ignore_errors=True)

# A buffered program that is killed sends what it saved first. That send must
# not be able to wait for ever, or `kill` stops working. A pipe that is full
# says so, and the program gives up after a second (the integration suite
# tests that). A terminal is the hard case: it can say it has room, take part
# of a write, and block for the rest. So fill a terminal from this side until
# it takes no more, read a little back to open some room, and then SIGTERM a
# program that is holding saved output for it.
import subprocess, tempfile, ctypes, platform
ktmp = tempfile.mkdtemp()
with open(os.path.join(ktmp, "k.fs"), "w") as f:
    f.write(': t buffered 600 0 do i . ." xxxxxxxx" cr loop ." saved" cr flush\n'
            '  600 0 do i . ." yyyyyyyy" cr loop begin again ; t\n')

def kill_at_full_terminal(preexec=None):
    """-> (how it ended, seconds it took, whether it got as far as saving)"""
    km, ks = pty.openpty()
    kp = subprocess.Popen(CMD + [os.path.join(ktmp, "k.fs")], stdin=subprocess.DEVNULL,
                          stdout=ks, stderr=subprocess.DEVNULL, preexec_fn=preexec)
    kbuf = b""; kend = time.time() + 60
    while b"saved" not in kbuf and time.time() < kend:
        if select.select([km], [], [], 0.2)[0]:
            kbuf += os.read(km, 65536)
    time.sleep(0.5)            # the second 600 lines are saved by now
    kfl = fcntl.fcntl(ks, fcntl.F_GETFL)
    fcntl.fcntl(ks, fcntl.F_SETFL, kfl | os.O_NONBLOCK)
    try:
        while True:
            os.write(ks, b"z" * 1024)
    except BlockingIOError:
        pass
    fcntl.fcntl(ks, fcntl.F_SETFL, kfl)
    os.read(km, 1500)
    kt = time.time(); kp.send_signal(signal.SIGTERM)
    try:
        krc = kp.wait(timeout=8)
    except subprocess.TimeoutExpired:
        krc = "still running"; kp.kill(); kp.wait()
    os.close(km); os.close(ks)
    return krc, round(time.time() - kt, 2), b"saved" in kbuf

kr = kill_at_full_terminal()
report("a full terminal does not stop SIGTERM",
       kr[2] and kr[0] == -signal.SIGTERM and kr[1] < 5, kr)

# The timer is what ends that write, so if the timer cannot be had the write
# must not be made. A sandbox can refuse the call: do the same here, with a
# filter that fails setitimer and lets everything else through. (Numbered for
# the machine the filter runs on, which under qemu is the host.)
def refuse_setitimer():
    nr = {"x86_64": 38, "aarch64": 103}[platform.machine()]
    filt = struct.pack("HBBI", 0x20, 0, 0, 0)               # A = system call number
    filt += struct.pack("HBBI", 0x15, 0, 1, nr)             # setitimer?
    filt += struct.pack("HBBI", 0x06, 0, 0, 0x00050000 | 1) #   fail it: EPERM
    filt += struct.pack("HBBI", 0x06, 0, 0, 0x7fff0000)     # allow the rest
    buf = ctypes.create_string_buffer(filt)
    prog = struct.pack("HxxxxxxP", 4, ctypes.addressof(buf))
    libc = ctypes.CDLL(None, use_errno=True)
    libc.prctl.argtypes = [ctypes.c_int] + [ctypes.c_ulong] * 4
    if libc.prctl(38, 1, 0, 0, 0) or \
       libc.prctl(22, 2, ctypes.cast(ctypes.c_char_p(prog), ctypes.c_void_p).value, 0, 0):
        os._exit(97)           # no filter, no test: fail rather than pass
kr = kill_at_full_terminal(refuse_setitimer)
report("nor does a full terminal with no timer to be had",
       kr[2] and kr[0] == -signal.SIGTERM and kr[1] < 5, kr)
shutil.rmtree(ktmp, ignore_errors=True)

# `bye` in a command-line script keeps quiet when its output goes to a file or
# a pipe (test_integration.sh). On a terminal there is a person to say it to.
btmp = tempfile.mkdtemp()
with open(os.path.join(btmp, "b.fs"), "w") as f:
    f.write('." rows" cr\nbye\n')
pid, fd = pty.fork()
if pid == 0:
    os.execvp(CMD[0], CMD + [os.path.join(btmp, "b.fs")]); os._exit(1)
out = b""; end = time.time() + 20
while time.time() < end:
    r, _, _ = select.select([fd], [], [], 0.2)
    if r:
        try:
            d = os.read(fd, 4096)
        except OSError:
            break
        if not d:
            break
        out += d
os.close(fd)
_, st = os.waitpid(pid, 0)
out = out.decode(errors="replace")
report("bye in a script still says goodbye on a terminal",
       "rows" in out and "Goodbye!" in out and st == 0, (out, st))
shutil.rmtree(btmp, ignore_errors=True)

# `background` is `color` for what is behind the text: the same sixteen, sent
# as 40-47 and, for the bright half, the three-digit 100-107. Out-of-range
# numbers go to the nearest end, as `color`'s do, and `color` is as it was.
fd = spawn()
for line, want in [(b"0 background", b"\x1b[40m"), (b"1 background", b"\x1b[44m"),
                   (b"6 background", b"\x1b[43m"), (b"7 background", b"\x1b[47m"),
                   (b"8 background", b"\x1b[100m"), (b"12 background", b"\x1b[101m"),
                   (b"15 background", b"\x1b[107m"), (b"-3 background", b"\x1b[40m"),
                   (b"99 background", b"\x1b[107m"), (b"3 color", b"\x1b[36m"),
                   (b"12 color", b"\x1b[91m"), (b"normal", b"\x1b[0m")]:
    out = send(fd, line + b"\r", 0.6)
    report("%s sends %s" % (line.decode(), want[1:].decode()),
           out.count(b"\x1b[") == 1 and want + b" ok" in out, out[-40:])
send(fd, b"bye\r"); os.close(fd)

# A help page and a tutorial step set their own bold and colors, and end each
# styled line with a reset. So they start with one too: a background the
# reader left on must not color the first line, or the screen a step clears.
fd = spawn()
send(fd, b"1 background\r", 0.4)
out = send_until_done(fd, b"help background\r")
at = out.find(b"Terminal:")
report("help starts from normal, whatever was left on",
       at > 0 and out.count(b"\x1b[0m", 0, at) == 1 and b"\x1b[4" not in out, out[max(at - 40, 0):at + 20])
send(fd, b"1 background\r", 0.4)
out = send(fd, b"tutorial Terminal\r", 1.5)
shown = out.split(b"tutorial Terminal\r\n", 1)[-1]
report("a tutorial step resets before it clears the screen",
       b"\x1b[0m" in shown and b"\x1b[2J" in shown
       and shown.index(b"\x1b[0m") < shown.index(b"\x1b[2J"), shown[:60])
send(fd, b"end-tutorial\r"); send(fd, b"bye\r"); os.close(fd)

# `tutorial Terminal` ends in words that wait on the keyboard, which the lesson
# replay (test_lessons.py) cannot press: there the lesson only asks the reader
# to type them. So type the lesson's own code here, taken from the file, and
# then run those words with real keys.
with open(os.path.join(REPO_ROOT, "docs", "Tutorials", "Terminal.md")) as f:
    tt_code = [l[4:].rstrip("\n") for l in f
               if l.startswith("    ") and l.strip()]
fd = spawn()
tt_bad = b""
for l in tt_code:
    out = send(fd, l.encode() + b"\r", 0.3)
    if b"? " in out.split(b"\r\n", 1)[-1]:
        tt_bad += out
drain(fd, 1.0)
report("terminal lesson: its code types in cleanly", len(tt_code) > 30 and not tt_bad, tt_bad[-200:])
out = send(fd, b"pause\r", 0.6)
report("terminal lesson: pause waits for a key", b"press a key" in out and b" ok" not in out, out)
out = send(fd, b"x", 0.6)
report("terminal lesson: and goes on once it has one", b" ok" in out and b"\x1b[?25h" in out, out)
send(fd, b"codes\r", 0.4)
out = send(fd, b"a", 0.3) + send(fd, UP, 0.3) + send(fd, LEFT, 0.3) + send(fd, b"q", 0.6)
report("terminal lesson: codes prints each key's code",
       b"97 129 132 113  ok" in out, out)
out = send(fd, b"slide\r", 1.0)
report("terminal lesson: slide moves by itself",
       out.count(b"*") > 5 and b" ok" not in out.split(b"slide\r\n", 1)[-1], out[-80:])
out = send(fd, b"z", 0.8)
report("terminal lesson: until a key, which it takes",
       b" ok" in out and b"z" not in out.replace(b"\x1b[", b""), out[-80:])
send(fd, b"steer\r", 0.6)
for k in (RIGHT, RIGHT, DOWN):
    send(fd, k, 0.2)
send(fd, UP * 9 + LEFT * 15, 0.6)          # far past the corner: it stops there
send(fd, RIGHT + DOWN + DOWN, 0.4)
send(fd, b"q", 0.6)
out = send(fd, b"col @ . row @ .\r", 0.6)
report("terminal lesson: steer follows the arrows and stays inside", b"1 2  ok" in out, out)
send(fd, b"sketch\r", 0.6)
out = send(fd, DOWN + RIGHT, 0.4) + send(fd, b"q", 0.6)
report("terminal lesson: sketch colors its trail and ends normal",
       out.count(b"@") >= 2 and b"\x1b[3" in out and out.rstrip().endswith(b"\x1b[0m ok\r\n>"), out[-80:])
send(fd, b"bye\r"); os.close(fd)

# --- REFILL at the prompt: another line, from the same editor, under "... ".
RF_WORDS = [
    b": stop? s\" end-skip\" compare 0= ;",
    b": skip begin parse-word dup 0= if 2drop refill 0= if 98 1+ . exit then"
    b" else stop? if exit then then again ; immediate",
    b": 2lines refill drop refill drop ;",
]
def rf_spawn():
    fd = spawn()
    for l in RF_WORDS:
        out = send(fd, l + b"\r", 0.4)
        if b"ok" not in out:
            report("refill: the test's own words load", False, out[-80:])
    return fd

fd = rf_spawn()
out = send(fd, b"skip one\r", 0.4)
report("refill shows the continuation prompt", out.endswith(b"\r\n... "), out)
out = send(fd, b"\r", 0.4)
report("refill takes an empty line and asks for the next", out.endswith(b"\r\n... "), out)
# The editor's margin has to match the four-column prompt. A line that fills the
# window exactly would wrap, or scroll late, if it still counted two.
out = send(fd, b"abcdefghijklm", 0.4)
report("a refilled line scrolls at the margin of its prompt",
       out.endswith(b"\x08defghijklm"), out)
out = send(fd, b"\x15" + BS * 13 + b"end-skip 40 2 + .\r", 0.6)
report("what follows on the refilled line is interpreted", b"42  ok\r\n> " in out, out)
out = send(fd, UP, 0.4)
report("a refilled line is in the history", b"2 + ." in out, out)
send(fd, BS * 20, 0.3)
send(fd, b"\r", 0.3)
out = send(fd, b"skip one\r", 0.4) + send(fd, b"\x04", 0.6)
report("Ctrl-D on an empty line ends refill, and the session goes on",
       b"99  ok\r\n> " in out and b"Goodbye" not in out, out)
out = send(fd, b"40 3 + .\r", 0.4)
report("the prompt reads on after that", b"43  ok" in out, out)
send(fd, b"bye\r"); send(fd, b"n"); os.close(fd)

# Ctrl-C while refill reads: the whole group is dropped, from the log too, and
# the session is as it was.
gfd, gpath = tempfile.mkstemp(suffix=".fs", prefix="bf-refill-")
os.close(gfd)
fd = rf_spawn()
send(fd, b": kept 17 ;\r", 0.4)
send(fd, b": gone 18 skip\r", 0.4)
send(fd, b"some text\r", 0.4)
out = send(fd, b"half" + CTRL_C, 0.6)
report("Ctrl-C while refill reads returns to the prompt",
       b"interrupted\r\n" in out and out.endswith(b"> "), out)
out = send(fd, b"kept 1+ .\r", 0.4)
report("the session is intact after it", b"18  ok" in out, out)
out = send(fd, b"gone\r", 0.4)
report("the group it stopped defined nothing", b"? gone" in out, out)
# The same word in one group, over three lines, then see it and save it.
send(fd, b": whole 30 skip\r", 0.4)
send(fd, b"nosuchword\r", 0.4)
out = send(fd, b"end-skip 4 + ;\r", 0.4)
report("a definition may cross a refill", out.endswith(b"ok\r\n> "), out)
out = send(fd, b"see whole\r", 0.6)
report("see shows every line of the typed group",
       b"\r\n: whole 30 skip\r\nnosuchword\r\nend-skip 4 + ;\r\n" in out, out)
send(fd, b"save " + gpath.encode() + b"\r", 0.6)
send(fd, b"bye\r"); os.close(fd)
saved = open(gpath, "rb").read()
want = b"".join(l + b"\n" for l in RF_WORDS
                + [b": kept 17 ;", b": whole 30 skip", b"nosuchword", b"end-skip 4 + ;"])
report("the saved file holds the groups in order, and not the one stopped",
       saved == want, saved)
fd = spawn()
send(fd, b"load " + gpath.encode() + b"\r", 0.8)
out = send(fd, b"whole kept + .\r", 0.4)
report("and loads to the same words in a fresh session", b"51  ok" in out, out)
send(fd, b"bye\r"); os.close(fd)
os.remove(gpath)

# A catch around it: Ctrl-C is an ordinary throw, and the line that called
# catch goes on from where it was, whatever refill had read since.
fd = rf_spawn()
send(fd, b"' 2lines catch . 40 4 + .\r", 0.4)
send(fd, b"nosuchword nosuchword nosuchword\r", 0.4)
out = send(fd, b"nosuch" + CTRL_C, 0.6)
report("a catch around refill sees Ctrl-C and its line goes on", b"-28 44  ok" in out, out)
send(fd, b"bye\r"); send(fd, b"n"); os.close(fd)

# --- [IF] at the prompt: a skip reads on under "... " until its [THEN].
fd = spawn()
out = send(fd, b"0 [if] nosuchword\r", 0.4)
report("a typed [if] that skips shows the continuation prompt", out.endswith(b"\r\n... "), out)
out = send(fd, b"x [if] x [then] nosuchword\r", 0.4)
report("and goes on past a nested one", out.endswith(b"\r\n... "), out)
out = send(fd, b"[then] 40 2 + .\r", 0.4)
report("its [then] ends the skip and the rest of the line runs", b"42  ok\r\n> " in out, out)
out = send(fd, b"40 3 + .\r", 0.4)
report("the session continues after it", b"43  ok\r\n> " in out, out)
send(fd, b"0 [if] nosuchword\r", 0.4)
out = send(fd, b"\x04", 0.6)
report("Ctrl-D on an empty line ends the skip, not the session",
       out.endswith(b"ok\r\n> ") and b"Goodbye" not in out, out)
send(fd, b"bye\r"); send(fd, b"n"); os.close(fd)

# --- A fault at a terminal: the line editor goes on, and so does Ctrl-C, whose
# handler and the fault's hold each other off.
fd = spawn()
send(fd, b": kept 17 ; : deep 1 begin dup >r again ;\r", 0.4)
for what, line, said in ((b"a bad address", b"0 @", b"invalid memory address"),
                         (b"a full return stack", b"deep", b"return stack overflow")):
    for again in ("", ", and again"):
        out = send(fd, line + b"\r", 0.6)
        report(f"{what.decode()} at the terminal is reported on its own line{again}",
               out.endswith(b"\r\n" + said + b"\r\n> "), out)
    send(fd, b": spin begin again ;\r", 0.4)
    send(fd, b"spin\r", 0.6)
    out = send(fd, CTRL_C, 0.6)
    report("Ctrl-C after it interrupts", out.endswith(b"interrupted\r\n> "), out)
out = send(fd, UP + UP + UP + BS * 40 + b"kept 1+ .\r", 0.6)
report("the session and the editor go on after the faults", b"18  ok" in out, out)
send(fd, b"bye\r"); send(fd, b"n"); os.close(fd)

print(f"\n{passed} passed, {failed} failed, {passed + failed} total")
sys.exit(1 if failed else 0)
