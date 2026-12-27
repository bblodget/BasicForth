#!/usr/bin/env python3
# BasicForth — is a missing stack item still noticed, and by the right word?
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
"""Generate definitions that find too few items on the stack, and check the answers.

Usage: probe_cases.py source <group>  > input for basicforth
       probe_cases.py check <group>   < what basicforth printed
       probe_cases.py groups

A word that touches no memory reads the deepest item it needs, to fault if that is
not there: its probe. The compiler leaves out a probe for an item that it knows
to be there (docs/Compiler.md, "Probes Left Out"). So each phrase below is
compiled behind some pushes of the definition's own, and run on a stack that holds
nothing else:

  too few      for every number that is too few, and every way to have some of them
               from the caller and the others from the definition, it has to be a
               stack underflow;
  just enough  with exactly as many as it needs there may be none;
  and then     after that there are D items on the stack: a word that needs D+1 has to
               underflow, and one that needs D may not.

A number of needed items that is too small fails the first, and a net effect that is
too large the third. What the definition pushes is nothing the compiler could work
out: loads from a variable, copies by DUP, or copies of a number on the return stack.
All of it goes the same with the switch off, and on both architectures.

A stack underflow goes to the prompt and past any CATCH, so each case is lines of
its own. Prints one line per wrong answer, at most ten, and then the number of cases;
exits 1 if there are any.
"""
import sys

PRIMITIVES = """
dup 1 1; drop 1 -1; swap 2 0; over 2 1; + 2 -1; - 2 -1; negate 1 0; @ 1 0; ! 2 -2; +! 2 -2;
2! 3 -3; 2@ 1 1; c@ 1 0; c! 2 -2; * 2 -1; 1+ 1 0; 1- 1 0; abs 1 0; min 2 -1; max 2 -1;
= 2 -1; <> 2 -1; < 2 -1; > 2 -1; <= 2 -1; >= 2 -1; 0= 1 0; 0<> 1 0; 0< 1 0; 0> 1 0;
and 2 -1; or 2 -1; xor 2 -1; invert 1 0; rot 3 0; -rot 3 0; nip 2 -1; tuck 2 1; 2dup 2 2; 2drop 2 -2;
s>d 1 1; um* 2 0; m* 2 0; lshift 2 -1; rshift 2 -1; 2/ 1 0; u< 2 -1; u<= 2 -1; u>= 2 -1;
u> 2 -1; 2* 1 0; cells 1 0; cell+ 1 0;
w@ 1 0; w! 2 -2; l@ 1 0; l! 2 -2
"""
# phrase | what ends it, behind the word that follows | needs | net
# The ones on the return stack put there what they take from it.
RETURN_STACK = """
>r | r> drop | 1 | -1
item @ >r r> | | 0 | 1
item @ >r r@ | r> drop | 0 | 1
2>r | 2r> 2drop | 2 | -2
item @ item @ 2>r 2r> | | 0 | 2
item @ item @ 2>r 2r@ | 2r> 2drop | 0 | 2
"""
# An emitter that knows of the count of items, each way it can go.
EMITTERS = """
5 | | 0 | 1
-5 | | 0 | 1
5000000000 | | 0 | 1
[char] A | | 0 | 1
s" ab" | | 0 | 2
room | | 0 | 1
u | | 0 | 1
to u | | 1 | -1
5 to u | | 0 | 0
4 + | | 1 | 0
4000 + | | 1 | 0
5000000000 + | | 1 | 0
4 - | | 1 | 0
12 and | | 1 | 0
12 or | | 1 | 0
12 xor | | 1 | 0
3 * | | 1 | 0
3000 * | | 1 | 0
5000000000 * | | 1 | 0
2 lshift | | 1 | 0
2 rshift | | 1 | 0
v @ | | 0 | 1
v c@ | | 0 | 1
v w@ | | 0 | 1
v l@ | | 0 | 1
far @ | | 0 | 1
v ! | | 1 | -1
v c! | | 1 | -1
v w! | | 1 | -1
v l! | | 1 | -1
far ! | | 1 | -1
5 v ! | | 0 | 0
5 v c! | | 0 | 0
5000000000 v ! | | 0 | 0
v +! | | 1 | -1
5 v +! | | 0 | 0
5000000000 v +! | | 0 | 0
0 pick | | 1 | 1
1 pick | | 2 | 1
2 pick | | 3 | 1
20 pick 20 0 do nip loop | | 21 | -19
5 = | | 1 | 0
5 u< | | 1 | 0
5 u> | | 1 | 0
5000 > | | 1 | 0
5000000000 <= | | 1 | 0
4 + 3 * | | 1 | 0
dup 4 + | | 1 | 1
room 2@ | | 0 | 2
room 2! | | 2 | -2
far 2@ | | 0 | 2
far 2! | | 2 | -2
"""
# Several words at once. The compiler keeps the items in registers from one to the next, and only
# the last may find that there are too few.
BLOCKS = """
swap drop | | 2 | -1
swap - | | 2 | -1
over + | | 2 | 0
over over - | | 2 | 1
over over < if swap then | | 2 | 0
rot + swap | | 3 | -1
rot rot rot | | 3 | 0
swap rot -rot 2swap tuck | | 4 | 1
dup dup dup drop drop drop | | 1 | 0
drop drop drop | | 3 | -3
drop 5 | | 1 | 0
5 swap | | 1 | 1
5 swap drop | | 1 | 0
2drop 5 5 | | 2 | 0
nip nip | | 3 | -2
tuck 2drop | | 2 | -1
5 v ! drop | | 1 | -1
5 v ! + | | 2 | -1
dup v ! swap v ! | | 2 | -1
v @ swap v ! | | 1 | 0
v @ + v @ + | | 1 | 0
dup @ swap ! | | 1 | -1
swap @ swap ! | | 2 | -2
over 2@ 2drop | | 2 | 0
2dup = if 2drop 5 5 then | | 2 | 0
swap 0= if 5 + then | | 2 | -1
1+ swap 1- rot | | 3 | 0
* + 1+ | | 3 | -2
2dup + >r drop r> swap | | 2 | 0
= 0= swap | | 3 | -1
u< negate | | 2 | -1
over over over over 2drop | | 2 | 2
2dup 2dup 2dup 2drop | | 2 | 4
2over 2drop | | 4 | 0
1+ dup 1+ dup 1+ | | 1 | 2
"""
# The index of a loop, taken from its registers by the word behind it.
INDEX = """
@ | 0 | 1
c@ | 0 | 1
w@ | 0 | 1
l@ | 0 | 1
2@ | 0 | 2
! | 1 | -1
c! | 1 | -1
w! | 1 | -1
l! | 1 | -1
+! | 1 | -1
2! | 2 | -2
+ | 1 | 0
- | 1 | 0
* | 1 | 0
and | 1 | 0
or | 1 | 0
xor | 1 | 0
= | 1 | 0
u< | 1 | 0
lshift | 1 | 0
i ! | 0 | 0
i + | 0 | 1
v ! | 0 | 0
to u | 0 | 0
dup | 0 | 2
4 + | 0 | 1
1+ | 0 | 1
2* | 0 | 1
cells | 0 | 1
cells cells | 0 | 1
5000000000 + | 0 | 1
room + | 0 | 1
room - | 0 | 1
cells room + | 0 | 1
1+ 1- @ | 0 | 1
1+ 1- c@ | 0 | 1
5 + 5 - 2@ | 0 | 2
5 + 5 - ! | 1 | -1
1+ 1- c! | 1 | -1
1+ 1- +! | 1 | -1
1+ 1- 2! | 2 | -2
room + room - l! | 1 | -1
cells + | 1 | 0
2* 1+ - | 1 | 0
5000000000 + * | 1 | 0
cells room + = | 1 | 0
1+ u< | 1 | 0
1+ + | 1 | 0
1+ i ! | 0 | 0
4 + v ! | 0 | 0
cells to u | 0 | 0
cells dup | 0 | 2
cells + + | 2 | -1
cells dup + | 0 | 1
"""
# Every item is an address, so none is zero and they are all equal.
BRANCHES = """
if | then | 1 | -1
0<> if | then | 1 | -1
0> if | then | 1 | -1
5 <> if | then | 1 | -1
5000000000 <> if | then | 1 | -1
= if | then | 2 | -2
u<= if | then | 2 | -2
1- u> if | then | 2 | -2
5 u> if | else 1 then | 1 | -1
begin 5 u> while | 5 repeat | 1 | -1
if | else 1 then | 1 | -1
begin while | 0 repeat | 1 | -1
begin 5 <> while | 5 repeat | 1 | -1
begin = while | 1 2 repeat | 2 | -2
begin until | | 1 | -1
begin 0<> until | | 1 | -1
begin 5 <> until | | 1 | -1
begin = until | | 2 | -2
begin 1- u> while | 1 2 repeat | 2 | -2
begin 1- u> until | | 2 | -2
case of | endof endcase | 2 | -2
case dup of | endof endcase | 1 | -1
dup case of | endof endcase | 1 | -1
case 5 of endof | endcase | 1 | 0
case 5 of 1 endof 6 of 1 endof | endcase | 1 | 0
case 5 of 1 endof endcase | | 1 | -1
case dup of 1 endof endcase | | 1 | 0
case endcase | | 1 | -1
1 0 do | loop | 0 | 0
1 0 do i | loop | 0 | 1
1 0 do 1 0 do j | loop loop | 0 | 1
do loop | | 2 | -2
5 {: x :} x | | 0 | 1
5 {: x :} to x | | 1 | -1
5 {: x :} 5 to x | | 0 | 0
{: x y :} | | 2 | -2
( a comment ) 1+ | | 1 | 0
"""

# Short colon words, which are compiled in place of a call: what is in it | needs | net
SHORT = """
| 0 | 0
dup * | 1 | 0
+ 2 + | 2 | -1
5 | 0 | 1
4 + | 1 | 0
5 < | 1 | 0
5 <> | 1 | 0
v @ | 0 | 1
v ! | 1 | -1
5 v ! | 0 | 0
u + | 1 | 0
1+ 1+ 1+ | 1 | 0
over over + rot drop | 2 | 0
drop dup | 2 | 0
2drop 5 | 2 | -1
rot + swap | 3 | -1
s.dup s.* 1+ | 1 | 0
s.+ s.+ | 3 | -2
swap s.drop s.1+ | 2 | -1
"""


def shorts():
    """(name, what is in it, needs, net): every primitive alone, and those above"""
    alone = [w.split() for w in PRIMITIVES.split(";")]
    found = [("s." + w, w, int(needs), int(net)) for w, needs, net in alone]
    for n, line in enumerate(SHORT.strip().splitlines()):
        text, needs, net = (f.strip() for f in line.split("|"))
        found.append(("short-%d" % n, text, int(needs), int(net)))
    return found


def children():
    """The same behind a does>. The address that a child begins with is one item more."""
    return [("does-" + name, text, max(needs - 1, 0), net + 1)
            for name, text, needs, net in shorts()]


def phrases():
    """group -> [(phrase, end, needs, net)]"""
    found = {"stack-1": [], "stack-2": []}
    words = [w.split() for w in PRIMITIVES.split(";")]
    for i, (w, needs, net) in enumerate(words):
        found["stack-%d" % (1 + (i >= len(words) // 2))].append((w, "", int(needs), int(net)))
    # With an index of 0 it is one item under the index that is needed.
    found["stack-2"].append(("0 v ! v @ pick", "", 1, 1))
    for name, text in (("return-stack", RETURN_STACK), ("emitters", EMITTERS),
                       ("branches", BRANCHES), ("blocks", BLOCKS)):
        found[name] = []
        for line in text.strip().splitlines():
            p, end, needs, net = (f.strip() for f in line.split("|"))
            found[name].append((p, end, int(needs), int(net)))
    found["index"] = []
    for line in INDEX.strip().splitlines():
        text, needs, net = (f.strip() for f in line.split("|"))
        found["index"].append(("room 1+ room do i " + text, "loop", int(needs), int(net)))
    found["index"] += [("room 1+ room do " + text, "loop", needs, net) for text, needs, net in (
        ("5 i !", 0, 0), ("0 i c!", 0, 0), ("5 i +!", 0, 0), ("dup i c!", 1, 0), ("5 i 2!", 1, -1),
        ("5 i 1+ 1- !", 0, 0), ("0 i 1+ 1- c!", 0, 0), ("5 1 i + 1- +!", 0, 0), ("dup 1 i + 1- c!", 1, 0),
        ("5 i 1+ 1- 2!", 1, -1), ("room i +", 0, 1), ("room i -", 0, 1), ("room i cells +", 0, 1),
        ("i i cells +", 0, 1), ("5 i cells + +", 1, 0), ("i cells + 1+", 1, 0))]
    # What the loop is ended by: a step that is known, and one that is not.
    found["index"] += [("1 0 do " + text, "", needs, net) for text, needs, net in (
        ("1 +loop", 0, 0), ("5000000000 +loop", 0, 0), ("5 1 +loop", 0, 1), ("+ 1 +loop", 2, -1),
        ("+loop", 1, -1), ("dup +loop", 1, 0))]
    found["short-words"] = [(name, "", needs, net) for name, _, needs, net in shorts()]
    found["short-words"] += [(name + " if", "then", needs, net - 1)
                             for name, text, needs, net in shorts() if text in ("=", "0<>", "5 <>")]
    found["does-children"] = [(name, "", needs, net) for name, _, needs, net in children()]
    # The address of a child is no other item's, so <> is true, and = would not be.
    found["does-children"] += [(name + " if", "then", needs, net - 1)
                               for name, text, needs, net in children() if text in ("<>", "0<>", "5 <>")]
    return found


def cases(group):
    """(items from the caller, definition, does it underflow?)"""
    for phrase, end, needs, net in phrases()[group]:
        for total in range(needs + 1):
            splits = range(total + 1) if needs < 5 else (0, 1, total)
            for inside in splits:
                if inside > total:
                    continue
                caller = total - inside
                loads = ["item @"] * inside
                dups = ["dup"] * inside
                if inside and not caller:
                    dups[0] = "item @"
                ways = [("", loads, "")]
                if inside:
                    ways += [("", dups, "")]
                if inside and "{:" not in phrase:       # that wants nothing on the return stack
                    ways += [("item @ >r", ["r@"] * inside, "r> drop")]
                for before, pushes, after in ways:
                    def text(follow):
                        return " ".join([before] + pushes + [phrase, follow, end, after])
                    yield caller, text(""), total < needs
                    if total < needs:
                        continue
                    left = needs + net
                    yield caller, text("%d pick" % left), True
                    if left:
                        yield caller, text("%d pick" % (left - 1)), False
                    if left < 3:
                        yield caller, text(["1+", "+", "rot"][left]), True


def source(group):
    print("create room 64 allot  room 32 + constant mid  variable item  mid item !")
    print("variable v  0 value u  variable xt  100 allocate drop constant far")
    if group in ("short-words", "does-children"):
        for name, text, _, _ in shorts():
            print(": %s %s ;" % (name, text))
    if group == "does-children":
        for name, text, _, _ in children():
            print(": mk create 4 cells allot does> %s ;  mk %s" % (text, name))
    print("create anchor (dict-record) allot  : clear begin depth while drop repeat ;")
    print("anchor (dict-save)")
    for n, (caller, text, _) in enumerate(cases(group)):
        print("clear anchor (dict-restore) :noname %s ; xt !" % text)
        print('." case %d " %s xt @ execute ." fine"' % (n, "item @ " * caller))


def check(group):
    got = {}
    for line in sys.stdin.read().replace("\r", "").splitlines():
        f = line.split()
        if line.startswith(">") or not f:       # the echo of the input
            continue
        if f[0] == "case":
            got[int(f[1])] = now = " ".join(f[2:])
            last = int(f[1])
            continue
        if got and not got[last]:
            got[last] = line.strip()
    wrong = total = 0
    for n, (caller, text, under) in enumerate(cases(group)):
        total += 1
        want = "stack underflow" if under else "fine"
        if not got.get(n, "nothing").startswith(want):
            wrong += 1
            if wrong <= 10:
                print("%d from the caller, then `%s`: want %s, got %s"
                      % (caller, " ".join(text.split()), want, got.get(n, "nothing")))
    print("%d cases, %d wrong" % (total, wrong))
    return 1 if wrong else 0


if __name__ == "__main__":
    if sys.argv[1] == "groups":
        print("\n".join(phrases()))
    elif sys.argv[1] == "source":
        source(sys.argv[2])
    else:
        sys.exit(check(sys.argv[2]))
