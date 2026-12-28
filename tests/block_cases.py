#!/usr/bin/env python3
# BasicForth — does a block do what its words do one after the other?
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
"""Generate random definitions, and compare them compiled with optimizations and without.

Usage: block_cases.py source <kind> [count [seed]]  > input for basicforth
       block_cases.py check <kind> [count [seed]]   < what basicforth printed
       block_cases.py show <kind> <case> [count [seed]]
Kinds: results, deep, moves, faults, loops, loopfaults, locals, localfaults, localloops,
       localloopfaults

The compiler keeps the top of the stack in registers between two boundaries, and writes it
out at each (docs/Compiler.md). So the phrases are the words that it keeps items for, with
numbers, variables, the index of a loop, words it knows nothing of, and boundaries between
them, also while >R has items on the other side. `deep` has more items at once than there are
registers, and `moves` has little more than the stack words, so that at the end every item
goes to the place of another. `loops` and `loopfaults` have counted loops whose body is mostly
one block, with addresses that go up and a step that is an item. `locals` and `localfaults`
have `{: :}` near the start, up to 16 names, and read and write those among the other words, also
around calls of words that have locals themselves, in branches and loops, and in front of an `exit`.
Some have loops up to four deep, with items on the return stack around and between them, a reference at
each depth, and a way out from the middle by `leave` or `exit`.
About half of them are one block from `{:` on, which as a rule needs no frame, and the last line
says how many had none.
`localloops` and `localloopfaults` have both: loops like those of `loops`, with locals in the body,
and the deep ones.
Every third case also has `?dup` in front of a test, and loops with two bounds that are numbers.

  results, deep, moves, loops, locals, localloops
                  Each phrase runs on four stacks of eight items. The whole stack that it
                  leaves, and the memory that it may write to, have to be the same.
  faults, loopfaults, localfaults, localloopfaults
                  Each phrase runs with fewer items than it needs, or has a load from address
                  0 or a THROW somewhere. The message, the depth and the memory have to be the
                  same. The frame of a word with locals is not compared: it is on the return stack,
                  and the prompt has written over it.
                  In all of them the return stack has to be back where it was.

A longer run by hand, from the top of the repository:

    python3 tests/block_cases.py source results 40000 7 | BASICFORTH_PATH=src/forth \\
        src/arch/x86/basicforth 2>&1 | python3 tests/block_cases.py check results 40000 7

Prints the shortest wrong ones, at most ten, and then the count; exits 1 if there are any.
"""
import random
import sys

ITEMS = 8               # what the caller has on the stack
NUMBERS = (0, 1, -1, 2, 3, 5, 8, 63, 64, 100, 127, 128, -128, -129, 255, 256, 4096, 65535,
           2147483647, 2147483648, -2147483648, -2147483649, 4294967296, 5000000000,
           -5000000000, 9223372036854775807, -9223372036854775808, 81985529216486895)
STACK = "dup drop swap over rot -rot nip tuck 2dup 2drop".split()
BINARY = "+ - * and or xor".split()
COMPARE = "= <> < > <= >= u< u<= u>= u>".split()
ZERO = "0= 0<> 0< 0>".split()
UNARY = "1+ 1- cell+ char+ cells 2* negate invert abs 2/".split()
TRAPS = ("0 @ drop", "0 c@ drop", "5 0 !", "w 0 2!", "9 throw", "0 2@ 2drop", "1 0 +!")
# The limit and the start of a loop over addresses, from numbers, registers and cells.
BOUNDS = ("mem 80 + mem 40 + do", "mem 48 + mem 40 + do", "mem 40 + mem 80 + swap do",
          "mem 40 + dup 40 + swap do", "w @ dup - mem 80 + + mem 40 + ?do",
          "w @ mem 80 + mem 40 + rot drop do", "mem 80 + w @ dup - mem 40 + + do",
          "mem 40 + dup 40 + dup >r swap r> swap do", "mem 40 + >r mem 80 + r> ?do")
# Two bounds that are numbers. The index is an offset then, and `say` makes it an address.
NUMBERED = ("80 40 do", "48 40 ?do", "80 40 ?do", "72 40 do", "40 40 do")
# Loops with two known bounds that do something to one item: up, down, not at all, over the ends of
# the range, nested, and with a way out.
COUNTED = ("7 3 do i + loop", "-3 -5 ?do i xor loop", "2 7 do i + -1 +loop", "0 9 do i xor -4 +loop",
           "5 5 do 1+ loop", "0 0 ?do drop 0 @ loop", "-9223372036854775807 9223372036854775805 do i xor 1+ loop",
           "9223372036854775806 -9223372036854775807 do i xor -1 +loop", "-9223372036854775808 9223372036854775800 do i + 3 +loop",
           "4 0 do 3 1 do i j * + loop loop", "4 0 do 2 2 do i + loop i + loop", "9 0 do i + i 4 = if leave then loop",
           "9 0 do i 3 = if leave then i + 2 +loop", "5000000003 5000000000 do i xor loop", "k 3 + k do i + loop",
           "v 24 + v do i @ xor 8 +loop", "3 0 do [ ] i + loop", "3 0 do called 1+ loop",
           "3 0 do >r i r> + loop", ">r 3 0 do i v +! loop r>", "3 0 do dup loop + + +")
# `?dup` that is not in front of a comparison or an `if`, and `begin` loops that end by one.
DUPPED = ("?dup [ ] if 5 + else 8 then", "?dup 1+ 1- if 2* else 3 then", "?dup 1+ 1 = if 3 then", "dup ?dup if drop then",
          "dup ?dup 0= if 4 then xor", "v ?dup drop xor", "?dup [ ] 0= if 3 then", "?dup 0= 0= if else 4 then",
          "?dup 0<> if 1+ else 2 then", "?dup 0= [ ] if 9 then", "0 ?dup drop 1+", "7 ?dup drop +",
          "drop 3 begin 1- ?dup while repeat 6", "4 begin swap 1+ swap 1- ?dup while repeat",
          "4 begin swap 1+ swap 1- ?dup 0= until", "w @ 0 begin drop 1+ dup 3 and ?dup 0= until +",
          "0 turn ! begin 1 turn +! turn @ 3 and ?dup until xor",
          "4 begin 1- ?dup 0= while 8 repeat +", "0= ?dup if else 5 then", "i? ?dup if 1+ else 3 then +")

# An item is an offset in one of two rooms of 128 bytes if it is an address that may be used,
# or None. Every access stays inside.


class Phrase:
    def __init__(self, rng, kind, more=False):
        self.rng, self.kind = rng, kind
        self.more, self.numbered = more, []     # COUNTED, DUPPED and NUMBERED: and which loops have those
        self.items = [rng.choice((None, None, 48 + 8 * rng.randrange(4))) for _ in range(ITEMS)]
        self.inputs = list(self.items)
        self.words, self.low, self.loops = [], ITEMS, 0
        size = rng.choice((2, 4, 6, 10, 16, 30)) if kind != "deep" else rng.choice((20, 40, 60))
        self.faults = kind in ("faults", "loopfaults", "localfaults", "localloopfaults")
        self.trap = rng.randrange(size) if self.faults and rng.random() < .4 else None
        self.trapped = False
        self.nested = self.kept = 0
        self.block(size, 0)
        self.needs = ITEMS - self.low

    def say(self, *words):
        if self.numbered and self.numbered[-1]:
            words = [" ".join("i mem +" if w == "i" else w for w in word.split()) for word in words]
        self.words += words

    def bounds(self, some):
        """DO, with the limit and the start"""
        self.numbered.append(self.more and self.rng.random() < .6)
        self.words.append(self.rng.choice(some if not self.numbered[-1] else NUMBERED))

    def newer(self):
        """`?dup` with a test, and loops with known bounds"""
        r = self.rng
        what = r.random()
        self.take(1)
        if what < .3:
            self.words.append(r.choice(COUNTED))
            self.items.append(None)
        elif what < .5 or self.nested > 1:
            self.say(r.choice(DUPPED).replace("i?", "i" if self.loops else "w @"))
            self.items = [None] * len(self.items) + [None]
        else:
            zero = r.random() < .5
            self.say("?dup", *["0="] * zero, "if")
            start = [None] * len(self.items)
            self.items = start + [None] * (not zero)
            nested = self.nested
            self.block(r.randrange(1, 5), nested + 1)
            if zero and r.random() < .5 or r.random() < .2:     # no other arm
                self.level(len(start) + (zero and 1))
                self.say("then")
            else:
                many = len(self.items)
                self.say("else")
                self.items = start + [None] * zero
                self.block(r.randrange(1, 4), nested + 1)
                self.level(many)
                self.say("then")
            self.items = [None] * len(self.items)
            self.nested = nested

    def take(self, n):
        """n items, the deepest first"""
        while len(self.items) < n:              # no more than the caller has
            self.say("5")
            self.items.append(None)
        got = self.items[len(self.items) - n:]
        del self.items[len(self.items) - n:]
        self.low = min(self.low, len(self.items))
        return got

    def number(self):
        r = self.rng
        return r.choice(NUMBERS) if r.random() < .6 else r.randrange(-300, 300)

    def push(self):
        r = self.rng
        what = r.randrange(9)
        if self.kind == "deep" and r.random() < .7:     # what has to have a register
            self.say(r.choice(("w @", "v @", "mem 40 + @", "mem 72 + c@", "mem 48 + w@ 1+")))
            self.items.append(None)
        elif what < 3:
            self.say(str(self.number()))
            self.items.append(None)
        elif what < 5:
            at = 32 + 8 * r.randrange(8)
            self.say("mem", str(at), "+")
            self.items.append(at)
        elif what == 5:
            self.say(r.choice(("v @", "u", "v c@", "v l@", "k")))
            self.items.append(None)
        elif what == 6:
            self.say("v")
            self.items.append(0)
        elif self.loops:
            self.say("i")
            self.items.append(56)               # between 40 and 72
        else:
            self.say("w @")
            self.items.append(None)

    def store_or_load(self):
        r = self.rng
        if self.items and self.items[-1] is None or not self.items:
            if r.random() < .5 or len(self.items) < 2 or self.items[-2] is None:
                self.say("mem 40 +")
                self.items.append(40)
            else:
                self.say("swap")
                a, b = self.take(2)
                self.items += [b, a]
        if r.random() < .5:
            word = r.choice("@ @ @ c@ w@ l@ 2@ 2@".split())
            self.take(1)
            self.say(word)
            self.items += [None] * (2 if word == "2@" else 1)
        else:
            word = r.choice("! ! ! c! w! l! +! +! 2! 2!".split())
            n = 3 if word == "2!" else 2
            if len(self.items) >= n:
                self.take(n)
                self.say(word)

    def move(self):
        """A stack word, or a chain that brings up the item at some depth"""
        r = self.rng
        kind = r.random()
        if kind < .08:
            self.say(r.choice(("w @", "5", "[ ]")))
            if self.words[-1] != "[ ]":
                self.items.append(None)
        elif kind < .16:
            self.take(1)
            self.say("1+")
            self.items.append(None)
        elif kind < .3 and len(self.items) > 4:
            a, b, c, d = self.take(4)
            if r.random() < .5:
                self.say("2swap")
                self.items += [c, d, a, b]
            else:
                self.say("2over")
                self.items += [a, b, c, d, a, b]
        else:
            self.stack_word(["swap", "rot", "-rot"] * 3 + STACK)

    def stack_word(self, words):
        word = self.rng.choice(words)
        n = {"dup": 1, "drop": 1, "rot": 3, "-rot": 3}.get(word, 2)
        s = self.take(n)
        self.say(word)
        self.items += {
            "dup": lambda a: [a, a], "drop": lambda a: [], "swap": lambda a, b: [b, a],
            "over": lambda a, b: [a, b, a], "rot": lambda a, b, c: [b, c, a],
            "-rot": lambda a, b, c: [c, a, b], "nip": lambda a, b: [b],
            "tuck": lambda a, b: [b, a, b], "2dup": lambda a, b: [a, b, a, b],
            "2drop": lambda a, b: []}[word](*s)

    def simple(self):
        r = self.rng
        kind = r.random()
        if self.more and r.random() < .1:
            return self.newer()
        if self.kind == "moves":
            return self.move()
        if kind < (.3 if self.kind != "deep" else .4):
            self.push()
        elif kind < .55:
            self.stack_word(STACK if self.kind != "deep" else STACK + ["over", "2dup", "tuck"])
        elif kind < .66:
            self.take(2)
            self.say(r.choice(BINARY + ["+", "-", "min", "max", "lshift", "rshift"]))
            self.items.append(None)
        elif kind < .71:
            a, = self.take(1)
            if a is not None and 40 <= a <= 64 and r.random() < .7:
                n = r.choice((8, -8, 16))
                self.say(*r.choice((["%d" % n, "+"], ["%d" % -n, "-"])))
                self.items.append(a + n)
            else:
                self.say(str(self.number()), r.choice(BINARY + ["lshift", "rshift", "min", "max"]))
                self.items.append(None)
        elif kind < .76:
            a, = self.take(1)
            word = r.choice(UNARY)
            self.say(word)
            self.items.append(a + 8 if a is not None and word == "cell+" and a < 72 else None)
        elif kind < .82:
            if r.random() < .3:
                self.take(1)
                self.say(r.choice(ZERO))
            else:
                self.take(2)
                self.say(r.choice(COMPARE))
            self.items.append(None)
        elif kind < .94:
            self.store_or_load()
        else:
            self.other()

    def other(self):
        """What the compiler writes the items out for, PICK, and the return stack."""
        r = self.rng
        what = r.randrange(12)
        if what == 0:
            self.take(1)
            self.say("?dup if 1+ else 3 then")
            self.items.append(None)
        elif what == 1:
            self.say("depth")
            self.items.append(None)
        elif what == 2:
            self.say("[ ]")
        elif what == 3:
            self.say("called")
        elif what == 4:
            self.take(1)
            self.say(r.choice(("to u", "v !", "7 /", "s.1+")))
            if self.words[-1] in ("7 /", "s.1+"):
                self.items.append(None)
        elif what < 7:
            n = r.choice((0, 1, 2, 2, 3, 3, 4, 5, 6))
            if len(self.items) > n:
                got = self.items[-1 - n]
                self.say(str(n) if r.random() < .8 else "w @ dup - %d +" % n, "pick")
                self.low = min(self.low, len(self.items) - 1 - n)
                self.items.append(got)
        elif what == 7:
            self.take(2)
            self.say("s.over")
            self.items += [None] * 3
        elif what == 8:
            a, b = self.take(2)
            self.say("2>r")
            for _ in range(r.randrange(3)):
                self.simple()
            self.say(r.choice(("2r>", "2r@ 2r> 2drop", "r> r> swap")))
            self.items += [a, b]
        else:
            self.held()

    def held(self):
        """An item that goes to the return stack and comes back, maybe across a boundary."""
        r = self.rng
        a, = self.take(1)
        self.say(">r")
        for _ in range(r.randrange(6)):
            kind = r.random()
            if kind < .2:
                self.say("r@")
                self.items.append(a)
            elif kind < .3:
                self.say(r.choice(("[ ]", "called")))
            elif kind < .4 and self.nested < 2:
                self.block(r.randrange(1, 4), self.nested + 1)
            elif self.trap is not None and not self.trapped:
                self.trapped = True
                self.say(r.choice(TRAPS))
            else:
                self.simple()
        self.say("r>")
        self.items.append(a)

    def level(self, depth):
        """Have exactly so many items, on every way to a place."""
        while len(self.items) > depth:
            self.take(1)
            self.say("drop")
        while len(self.items) < depth:
            self.say(self.rng.choice(("w @", "5")))
            self.items.append(None)

    def block(self, size, nested):
        r = self.rng
        for n in range(size):
            self.nested = nested
            if self.trap is not None and not self.trapped and not nested and n >= self.trap:
                self.trapped = True
                self.say(r.choice(TRAPS))
            if nested > 1 or r.random() < (.93 if self.kind != "moves" else .99):
                self.simple()
                continue
            what = r.randrange(5)
            if what < 2:
                if r.random() < .5:
                    self.take(2)
                    self.say(r.choice(COMPARE))
                else:
                    self.take(1)
                    if r.random() < .3:
                        self.say(r.choice(ZERO))
                self.say("if")
                start, words = list(self.items), r.randrange(1, 6)
                self.block(words, nested + 1)
                one = self.items
                if what:
                    self.say("else")
                    self.items = start
                    self.block(r.randrange(1, 6), nested + 1)
                    self.level(len(one))
                else:
                    self.level(len(start))
                    one = start
                self.say("then")
                self.items = [a if a == b else None for a, b in zip(one, self.items)]
            elif what == 2:
                self.items = [None] * len(self.items)
                depth = len(self.items)
                self.bounds(BOUNDS)
                self.loops += 1
                self.block(r.randrange(1, 9), nested + 1)
                self.level(depth)
                self.loops -= 1
                if r.random() < .3:
                    self.say("mem @ 3 and if leave then")
                self.say(r.choice(("8 +loop", "16 +loop", "w @ drop 8 +loop")))
                self.numbered.pop()
                self.items = [None] * depth
            elif what == 3:
                self.items = [None] * len(self.items)
                depth = len(self.items)
                self.say("0 count ! begin")
                self.block(r.randrange(1, 5), nested + 1)
                self.level(depth)
                self.say("1 count +! count @")
                if r.random() < .5:
                    self.say("3 < while")
                    self.block(r.randrange(1, 5), nested + 1)
                    self.level(depth)
                    self.say("repeat")
                else:
                    self.say("2 > until")
                self.items = [None] * depth
            else:
                self.take(1)
                self.say("case 5 of 1 endof dup of 2 endof 3 swap endcase")
                self.items.append(None)


STEP = 1000             # an item that is the step of the loop. No address


class Loops(Phrase):
    """Counted loops with a body that is one block, in most of them."""

    def block(self, size, nested):
        if nested:
            return Phrase.block(self, size, nested)
        r = self.rng
        for _ in range(r.randrange(4)):
            self.plain()
        for _ in range(r.choice((1, 1, 2))):
            self.loop(size)
            for _ in range(r.randrange(3)):
                self.plain()

    def local_step(self):
        return None

    def address(self, at):
        return at is not None and at != STEP

    def plain(self):
        """A word that the compiler keeps items for."""
        r = self.rng
        if self.more and r.random() < .03:
            return self.newer()
        kind = r.random()
        if kind < .12:
            self.push_plain()
        elif kind < .22 and self.loops:
            what = r.choice(("i", "i 8 +", "i @", "i c@", "i +", "i !", "dup i !", "i 2@", "7 i !", "i +!"))
            if what in ("i +", "i !", "i +!", "dup i !"):
                a, = self.take(1)
                if what == "dup i !":
                    self.items.append(a)
            self.say(what)
            self.items += [None] * {"i 2@": 2, "i !": 0, "dup i !": 0, "7 i !": 0, "i +!": 0}.get(what, 1)
        elif kind < .47:
            self.stack_word(STACK + ["swap", "over", "rot", "dup"])
        elif kind < .52 and len(self.items) > 3:
            a, b, c, d = self.take(4)
            self.say("2swap")
            self.items += [c, d, a, b]
        elif kind < .62:
            self.take(2)
            self.say(r.choice(BINARY + ["+", "-", "min", "max", "lshift", "rshift"] + COMPARE))
            self.items.append(None)
        elif kind < .74:
            a, = self.take(1)
            if self.address(a) and 40 <= a <= 64:
                self.say(*r.choice((["cell+"], ["8", "+"], ["-8", "-"])))
                self.items.append(a + 8)
            elif r.random() < .5:
                self.say(str(self.number()), r.choice(BINARY + ["rshift", "min", "max"] + COMPARE))
                self.items.append(None)
            else:
                self.say(r.choice(UNARY + ZERO))
                self.items.append(None)
        elif kind < .9:
            self.access()
        elif kind < .94:
            n = r.randrange(7)
            if len(self.items) > n:
                got = self.items[-1 - n]
                self.say(str(n), "pick")
                self.low = min(self.low, len(self.items) - 1 - n)
                self.items.append(got)
        elif kind < .97:
            a, = self.take(1)
            self.say(">r")
            self.kept += 1                      # no `exit` in an `if` of newer
            for _ in range(r.randrange(5)):
                self.plain()
            self.kept -= 1
            if r.random() < .3:
                self.say("r@")
                self.items.append(a)
            self.say("r>")
            self.items.append(a)
        else:
            self.take(1)
            self.say("to u")

    def push_plain(self):
        r = self.rng
        what = r.randrange(6)
        if what < 2:
            at = 40 + 8 * r.randrange(4)
            self.say("mem", str(at), "+")
            self.items.append(at)
        else:
            self.say(r.choice(("w @", "v @", "u", "k", "v c@", str(self.number()))))
            self.items.append(None)

    def access(self):
        r = self.rng
        if not self.items or not self.address(self.items[-1]):
            if len(self.items) > 1 and self.address(self.items[-2]) and r.random() < .7:
                a, b = self.take(2)
                self.say("over" if r.random() < .5 else "swap")
                self.items += [a, b, a] if self.words[-1] == "over" else [b, a]
            else:
                self.say("mem 48 +")
                self.items.append(48)
        elif r.random() < .5:
            self.say("dup")
            self.items.append(self.items[-1])
        if r.random() < .55:
            word = r.choice("@ @ @ c@ w@ l@ 2@".split())
            self.take(1)
            self.say(word)
            self.items += [None] * (2 if word == "2@" else 1)
        else:
            word = r.choice("! ! c! w! l! +! +! 2!".split())
            n = 3 if word == "2!" else 2
            if len(self.items) < n:             # take would put a number on top
                return
            self.take(n)
            self.say(word)

    def loop(self, size):
        r = self.rng
        if r.random() < .4:
            n = r.choice((8, 8, 16, 9))
            self.say(str(n))
            self.items.append(STEP)
            if r.random() < .5:
                self.stack_word(["swap", "rot", "-rot", "tuck"])
        known = r.random()                      # what the block of DO has looked at already
        if known < .3 and len(self.items) > 2:
            self.stack_word(["2dup", "rot", "swap"])
        elif known < .5:
            self.say("[ ]")
        down = r.random() < .15
        if down:
            self.numbered.append(self.more and r.random() < .6)
            self.words.append("40 72 do" if self.numbered[-1] else "mem 40 + mem 72 + do")
        else:
            self.bounds([b for b in BOUNDS if "dup >r" not in b] + ["mem 40 + dup do"])  # that leaves an item
        # An address may be used in the body if it is the same after a round, or one cell up:
        # there are five rounds at most. The body is made again until that is so.
        head = [a if a is not None and (a == STEP or a <= 72) else None for a in self.items]
        before, low, trapped = len(self.words), self.low, self.trapped
        while True:
            self.items, self.low, self.trapped = list(head), low, trapped
            del self.words[before:]
            self.loops += 1
            for n in range(r.randrange(1, max(2, min(size, 14)))):
                if self.trap is not None and not self.trapped and n >= self.trap:
                    self.trapped = True
                    self.say(r.choice(TRAPS))
                self.nested = 1
                if r.random() < .985:
                    self.plain()
                else:
                    self.items = [None if a == STEP else a for a in self.items]
                    self.other()
            self.loops -= 1
            if r.random() < .3:
                self.level(len(head))
            else:                               # with fewer drops, more of them are changed
                while len(self.items) > max(1, len(head)):
                    self.take(2)
                    self.say(r.choice(("nip", "+", "xor", "nip")))
                    self.items.append(None)
                self.level(len(head))
            bad = [n for n, (a, b) in enumerate(zip(head, self.items))
                   if a is not None and b != a and (a == STEP or b != a + 8)]
            if not bad:
                break
            for n in bad:
                head[n] = None
        steps = [n for n, a in enumerate(reversed(self.items)) if a == STEP]
        what = r.random()
        step = None if down else self.local_step()
        if step:
            self.say(step, "+loop")
        elif down:
            self.say(r.choice(("-8 +loop", "w @ dup - 8 - +loop", "-16 +loop", "i dup 8 + - +loop")))
        elif steps and what < .85:
            n = r.choice(steps)
            self.low = min(self.low, len(self.items) - 1 - n)
            self.say({0: "dup", 1: "over"}.get(n, "%d pick" % n), "+loop")
        elif what > .8 and head == self.items:  # 40 rounds
            self.say("loop")
        else:
            self.say(r.choice(("8 +loop", "8 +loop", "16 +loop", "w @ drop 8 +loop",
                               "v @ 7 and 8 + +loop", "w @ dup - 8 + +loop", "i 8 + i - +loop")))
        self.numbered.pop()
        self.items = [None] * len(head)


class Locals(Loops):
    """A definition with locals. About half are one block from {: to the end, or nearly so."""

    def block(self, size, nested):
        if not nested and self.rng.random() < .5:
            self.whole(size)
        else:
            if not nested:
                self.declare()
            Phrase.block(self, size, nested)
            if not nested and self.rng.random() < .3:
                self.deep()

    def deep(self):
        """Loops in loops, with things on the return stack around them"""
        r = self.rng
        self.kept += 1                          # no `exit` but the ones from here
        self.nested = 2
        self.nest(r.choice((1, 2, 2, 3, 3, 4)), [])
        self.kept -= 1
        self.nested = 0
        for _ in range(r.randrange(4)):
            self.simple()

    def nest(self, levels, there):
        """THERE is what is on the return stack: the words that take it off again"""
        r = self.rng
        held = r.choice((0, 0, 1, 1, 2, 3))
        for _ in range(held):
            self.use()
            self.take(1)
            self.say(">r")
            there = there + ["r> drop"]
        self.use()
        if levels:
            self.items = [None] * len(self.items)
            depth = len(self.items)
            self.bounds(("mem 80 + mem 40 + do", "mem 40 + dup 40 + swap ?do",
                         "mem 56 + mem 40 + do", "mem 40 + dup do", "mem 40 + dup ?do"))
            self.loops += 1
            self.nest(levels - 1, there + ["unloop"])
            if r.random() < .3:
                self.level(depth)
                self.say(r.choice(("mem", "v", "w")), "@ 3 and if")
                if r.random() < .5:
                    self.say("leave")
                else:
                    self.say(self.local(), *reversed(there + ["unloop"]), "exit")
                self.say("then")
            self.use()
            self.level(depth)
            self.loops -= 1
            self.say(r.choice(("8 +loop", "16 +loop", "16 +loop", "w @ drop 16 +loop")))
            self.numbered.pop()
            self.items = [None] * depth
        elif self.trap is not None and not self.trapped:
            self.trapped = True
            self.say(r.choice(TRAPS))
        for n in range(held):
            self.use()
            if r.random() < .3:
                self.say("r@ xor" if self.items else "r@")
                self.items = self.items[:-1] + [None]
                self.low = min(self.low, len(self.items) - 1)
            self.say("r>")
            self.items.append(None)

    def use(self):
        """Locals, among other things"""
        r = self.rng
        for _ in range(r.randrange(3)):
            self.simple()
        name = self.local()
        self.say(name)
        self.items.append(56 if self.at[name] else None)
        if self.loops and r.random() < .3:
            self.say("i")
            self.items.append(56)
        if not self.at[name] and r.random() < .5:
            self.take(1)
            self.say("w @ + to", name)

    def whole(self, size):
        """Only words that the compiler keeps items for"""
        r = self.rng
        self.names = []
        for _ in range(r.choice((0, 0, 1, 3))):     # known arguments, and some that are worked out
            if r.random() < .5:
                self.say(str(self.number()))
                self.items.append(None)
            else:
                self.plain()
        self.declare(front=(0,))
        many = r.random() < .3                  # up to more in registers than there are
        for name in self.names * many:
            if not self.at[name]:
                self.say(r.choice(("w @", "mem 40 + @", "v c@")), "to", name)
        for n in range(size):
            if self.trap is not None and not self.trapped and n >= self.trap:
                self.trapped = True
                self.say(r.choice(TRAPS))
            self.plain()
        for name in self.names * many:
            self.take(1)
            self.say(name, r.choice(BINARY))
            self.items.append(None)
        for name in r.sample(self.names, min(len(self.names), r.choice((0, 0, 1, 3)))):
            self.say(name)
            self.items.append(56 if self.at[name] else None)

    def plain(self):
        r = self.rng
        if not self.names or r.random() < .5:
            return Loops.plain(self)
        name, kind = self.local(), r.random()
        if kind < .55:
            self.say(name)
            self.items.append(56 if self.at[name] else None)
        elif self.at[name]:
            self.say("mem", str(40 + 8 * r.randrange(5)), "+ to", name)
        elif kind < .75:
            self.take(1)
            self.say("to", name)
        elif kind < .8:
            a, = self.take(1)
            self.say("dup to", name)
            self.items.append(a)
        else:
            other = self.local()
            self.say(*r.choice((
                [name, "1+"], [name, "2*"], [name, other, "+"], [other, name, "-"], [other],
                [name, "w @ xor"], [str(self.number())], ["u"], [name, other, "<"], [name, "3 max"],
                ["mem 48 + @", name, "+"], ["5 to", name, "7"])))
            self.say("to", name)

    def declare(self, front=(0, 0, 1, 2, 4, 8)):
        r = self.rng
        self.nested = self.kept = 0
        self.names = []                         # what is in front of the declaration has none
        for _ in range(r.choice(front)):
            self.simple()
        total = r.choice((1, 2, 2, 3, 3, 4, 5, 8, 8, 12, 16))
        args = r.choice((total, total, r.randrange(total + 1)))
        names = ["l" + c for c in "abcdefghijklmnop"[:total]]
        # A local that was an address when it was declared is one always.
        self.at = {n: a is not None and 40 <= a <= 72 for n, a in zip(names, self.take(args))}
        self.at.update((n, False) for n in names[args:])
        self.say("{:", *names[:args], *(["|"] + names[args:] if args < total else []), ":}")
        self.names = names

    def local(self):
        """One of them, and mostly one of the first few"""
        return self.names[min(self.rng.randrange(len(self.names)), self.rng.randrange(6))]

    def simple(self):
        r = self.rng
        if not self.names or r.random() < .5:
            return Phrase.simple(self)
        kind, name = r.random(), self.local()
        if kind < .55:
            self.say(name)
            self.items.append(56 if self.at[name] else None)
        elif kind < .85:
            if self.at[name]:
                self.say("mem", str(40 + 8 * r.randrange(5)), "+")
            elif r.random() < .8:
                self.take(1)
            else:
                self.say(r.choice(("5", "u", "w @", "i 3 +" if self.loops else "-1")))
            self.say("to", name)
        elif kind < .91:
            if not self.at[name]:
                self.say(name, r.choice(("1+", "2*", "w @ +", "w @ swap -", name + " xor")), "to", name)
        elif kind < .94:
            if not self.at[name]:
                self.take(1)
                self.say("+to", name)
        elif kind < .97:
            a, = self.take(1)
            word = r.choice(("l.one", "l.sum", "['] l.throws catch"))
            self.say(word)
            self.items += [None] * (1 if word != "['] l.throws catch" else 2)
        elif self.nested and not self.kept:
            self.say("unloop " * self.loops + "exit")

    def held(self):
        self.kept += 1
        Phrase.held(self)
        self.kept -= 1

    def other(self):                            # 2>r is one of these
        self.kept += 1
        Phrase.other(self)
        self.kept -= 1


class LocalLoops(Locals):
    """Counted loops with locals in a body that is one block, in most of them."""

    def block(self, size, nested):
        if nested:
            return Phrase.block(self, size, nested)
        r = self.rng
        self.declare()
        for _ in range(r.randrange(3)):
            self.plain()
        for _ in range(r.choice((1, 1, 2, 3))):
            self.loop(size)
            for _ in range(r.randrange(3)):
                self.plain()
            if self.faults and r.random() < .3:     # with the locals as the loop left them
                self.say(r.choice(TRAPS))
                self.trapped = True
        if r.random() < .25:
            self.deep()
        for name in r.sample(self.names, min(len(self.names), r.choice((0, 2, 6)))):
            self.say(name)
            self.items.append(None)

    def declare(self):
        Locals.declare(self)
        r = self.rng
        for name in self.names:                 # one of these is 40 to 56
            if self.at[name]:
                self.say("mem", str(40 + 8 * r.randrange(3)), "+ to", name)
        self.steps = [n for n in self.names if not self.at[n]][:r.choice((0, 0, 1))]
        for name in self.steps:
            self.say(r.choice(("8", "16", "9")), "to", name)

    def simple(self):
        Phrase.simple(self)

    def other(self):
        Phrase.other(self)

    def held(self):
        Phrase.held(self)

    def local_step(self):
        return self.steps[0] if self.steps and self.rng.random() < .6 else None

    def plain(self):
        r = self.rng
        if not self.names or r.random() < .45:
            return Loops.plain(self)
        name, kind = self.local(), r.random()
        if kind < .4:
            self.say(name)
            self.items.append(56 if self.at[name] else None)
        elif self.at[name]:
            self.say("mem", str(40 + 8 * r.randrange(3)), "+ to", name)
        elif name in self.steps:
            self.say(r.choice(("8", "16", "w @ dup - 8 +")), "to", name)
        elif kind < .6:
            self.take(1)
            self.say("to", name)
        elif kind < .7:
            a, = self.take(1)
            self.say("dup to", name)
            self.items.append(a)
        else:
            self.say(*r.choice((
                [name, "1+"], [name, "2*"], [name, self.local(), "+"], [self.local(), name, "-"],
                [name, "w @ xor"], [name, "negate"], [self.local()], [str(self.number())], ["u"],
                [name, self.local(), "<"], [name, "3", "max"], ["mem 48 + @", name, "+"],
                ["i 3 +" if self.loops else "v @"], ["i @", name, "+"] if self.loops else ["7"])))
            self.say("to", name)


def phrases(kind, count, seed):
    # Every third case can have what `newer` makes too, and those have random numbers of their
    # own: the others are the same ones without them.
    old, new = random.Random("%s %d" % (kind, seed)), random.Random("%s %d newer" % (kind, seed))
    while count:
        more = count % 3 == 0
        rng = new if more else old
        p = (Loops if kind.startswith("loop") else LocalLoops if kind.startswith("localloop") else
             Locals if kind.startswith("local") else Phrase)(rng, kind, more)
        if p.faults and p.trap is None and not p.needs:
            continue
        if p.faults:
            p.caller = rng.randrange(p.needs) if p.trap is None else ITEMS
        count -= 1
        yield p


SETUP = """
create mem 128 allot  create v 128 allot  0 value u  variable count  variable turn
variable w  12345 w !  1000003 constant k
: s.1+ 1+ ;  : s.over over ;
: called 1 2 3 w @ dup rot * swap - rot + + w @ over - drop 5 swap - drop ;
: l.one {: p :} p 3 + to p p p xor p + ;
: l.sum {: p | q r :} 4 0 do p i + dup to q r + to r loop q r + l.one ;
: l.throws {: p | q :} p to q q 1 and throw q p + ;
create kept 2048 allot  variable odd  variable now  variable done
variable xt-off  variable xt-on  variable seed  variable sum
: fill-one 128 0 do i 2654435761 * seed @ + i 5 lshift xor over i + c! loop drop ;
: fill-mem mem fill-one v fill-one  7 to u ;
\\ (rs@) is where the return stack is: a number, and the stack pointer in the place of it.
: nothing ;  (code-here) 4 - l@ $D65F03C0 = constant arm?
: (rs@) 0 [ arm? [if] $910003F4 4 [else] $E68949 3 [then] (code,) ] ;  variable rs0
: note kept odd @ + !  8 odd +! ;
: same? kept odd @ + @ = 8 odd +! ;
: value-of seed @ + 7919 * 2147483648 - ;
create numbers %s
: number seed @ 5 * + %d mod cells numbers + @ ;
: keep (rs@) note depth dup note 0 ?do note loop
  128 0 do mem i + @ note  v i + @ note 8 +loop u note ;
: compare-to (rs@) same? >r depth dup same? r> and swap 0 ?do swap same? and loop
  128 0 do mem i + @ same? and  v i + @ same? and 8 +loop u same? and ;
: report 0 sum !  128 0 do sum @ 31 * mem i + @ + 31 * v i + @ + sum ! 8 +loop
  ." = " depth . sum @ . u . (rs@) rs0 @ - . ." . " cr ;
: clear begin depth while drop repeat ;
\\ Is there a frame in the code from a to b? On x86-64 that is sub $n,%%rsp, and on ARM64
\\ sub sp, sp, #n, where a word ends in the ret that arm? looks for.
: arm-finds? ( a b -- f )  swap ?do i l@ $FFC003FF and $D10003FF = if unloop true exit then 4 +loop
  false ;
: x86-finds? ( a b -- f )  3 - swap ?do i l@ $FFFFFF and dup $EC8348 = swap $EC8148 = or
  if unloop true exit then loop false ;
: finds? ( a b -- f )  arm? if arm-finds? else x86-finds? then ;
variable frameless  true (optimize) !
: has-one {: p :} p [ ] p ;  ' has-one (code-here) finds? constant told   \\ no: every word has one
: note-frame ( xt -- )  (code-here) finds? told 0= or 0= 1 and frameless +! ;
: rs-mark (rs@) rs0 ! ;
rs-mark
create anchor (dict-record) allot  anchor (dict-save)
"""


def lines(words, most=100):
    """An input line can hold only so much, and a block ends with the line."""
    line = ""
    for word in " ".join(words).split():
        if len(line) + len(word) > most and not line.endswith(("to ", "['] ")) \
                and "{:" not in line.rpartition(":}")[2]:
            print(line)
            line = ""
        line += word + " "
    print(line)


def source(kind, cases):
    print(SETUP % (" ".join("%d ," % n for n in NUMBERS), len(NUMBERS)))
    for n, p in enumerate(cases):
        print("clear anchor (dict-restore) %d now !" % n)
        # What the caller has, as the four stacks or as the one.
        pushes = " ".join("mem %d +" % a if a is not None else "%d number" % i
                          for i, a in enumerate(p.inputs))
        for off_on in ("off", "on"):
            print("%d (optimize) ! :noname" % (off_on == "on" and -1 or 0))
            if kind in ("locals", "localfaults"):
                lines(p.words + [";"], 180)
                print("xt-%s !" % off_on)
            else:
                lines(p.words)
                print("; xt-%s !" % off_on)
        if kind in ("locals", "localfaults"):
            print("xt-on @ note-frame")
        if p.faults:
            pushes = " ".join(pushes.split()) if p.caller == ITEMS else \
                " ".join("mem %d +" % a if a is not None else "%d number" % i for i, a in
                         list(enumerate(p.inputs))[ITEMS - p.caller:])
            for off_on in ("off", "on"):
                print("clear fill-mem .\" case %d %s \"" % (n, off_on))
                lines([pushes, "xt-%s @ execute" % off_on])
                print("report")
        else:
            lines([": inputs", pushes, ";"])
            print(": all 4 0 do i now @ + seed ! 0 odd ! fill-mem inputs xt-off @ execute keep clear")
            print("0 odd ! fill-mem inputs xt-on @ execute compare-to 0= if .\" case \" now @ . "
                  ".\" differs\" cr clear unloop exit then clear loop 1 done +! ;")
            print("clear all")
            print("done @ now @ 1+ <> [if] .\" case \" now @ . .\" was not done\" cr "
                  "now @ 1+ done ! [then]")
    print('." frameless " frameless @ . cr ." ended" cr')


def check(kind, cases):
    cases, wrong, ended, got, last = list(cases), {}, False, {}, None
    frameless = 0
    faults = cases[0].faults
    for line in sys.stdin.read().replace("\r", "").splitlines():
        f = line.split()
        ended = ended or f[:1] == ["ended"]
        if f[:1] == ["frameless"]:
            frameless = int(f[1])
            continue
        if not faults:
            if f[:1] == ["case"]:
                wrong.setdefault(int(f[1]), " ".join(f[2:]))
        elif f[:1] == ["case"]:
            last = int(f[1]), f[2]
            got[last] = " ".join(f[3:])
        elif last and f and not line.startswith((">", "...")):
            got[last] += " " + " ".join(f)
            if "=" in f:
                last = None
    if faults:
        for n in range(len(cases)):
            off, on = got.get((n, "off"), "nothing"), got.get((n, "on"), "nothing")
            # the last number is how far the return stack is from where it was
            if off != on or "=" not in off or off.split()[-2:] != ["0", "."]:
                wrong[n] = "off: %s  on: %s" % (off, on)
    for n in sorted(wrong, key=lambda n: len(cases[n].words))[:10]:
        p = cases[n]
        print("case %d, %s: %s" % (n, wrong[n], " ".join(p.words)))
    faulted = sum("stack underflow" in line for line in got.values()) // 2
    print("%d cases, %d wrong%s%s%s" % (len(cases), len(wrong), ", %d underflows" % faulted if got else "",
                                        ", %d frameless" % frameless if frameless else "",
                                      "" if ended else ", and it did not get to the end"))
    return 1 if wrong or not ended else 0


if __name__ == "__main__":
    what, kind, rest = sys.argv[1], sys.argv[2], [int(n) for n in sys.argv[3:]]
    if what == "show":
        case, rest = rest[0], rest[1:]
    count, seed = (rest + [2000, 1][len(rest):])[:2]
    if what == "source":
        source(kind, phrases(kind, count, seed))
    elif what == "check":
        sys.exit(check(kind, phrases(kind, count, seed)))
    else:
        p = list(phrases(kind, count, seed))[case]
        print("inputs", p.inputs, "needs", p.needs)
        print(" ".join(p.words))
