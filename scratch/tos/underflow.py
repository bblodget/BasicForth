#!/usr/bin/env python3
"""Run each top-of-stack-in-a-register primitive on a stack that is too short.

A guard page sits above the base of the stack, as in the engine. For each word and
each depth from 0 to what it needs, prints whether it faults. B is the plain form,
P the one with the probe. Runs on this machine; on x86-64 with the ARM64 tools and
qemu-aarch64-static installed, `underflow.py arm64` runs the ARM64 forms.
"""
import os, platform, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
WORDS = [("DUP", 1), ("SWAP", 2), ("OVER", 2), ("ROT", 3), ("TWO_DUP", 2), ("PLUS", 2),
         ("STAR", 2), ("LESS", 2), ("ONE_PLUS", 1), ("ONE_MINUS", 1), ("N_PLUS 2", 1),
         ("N_MINUS 2", 1), ("C_FETCH", 1), ("TWO_FETCH", 1), ("DROP", 1), ("TWO_DROP", 2),
         ("C_STORE", 2), ("TWO_STORE", 3), ("TO_R", 1), ("IF 9f", 1), ("IFN_LT 2, 9f", 1),
         ("IFN_GT 2, 9f", 1), ("IF_GT 9f", 2), ("QDO 9f", 2), ("PLUS_LOOP 9f, 9f", 1)]
START = {
    "x86": """
    mov $10, %eax               # mprotect(guard, 4096, PROT_NONE)
    lea guard(%rip), %rdi
    mov $4096, %esi
    xor %edx, %edx
    syscall
    lea guard-8*DEPTH(%rip), %r15
    lea buf(%rip), %r14         # the top item is an address, for the fetches
    push $5
    push $1
    WORD
9:  mov $60, %eax
    xor %edi, %edi
    syscall
""",
    "arm64": """
    mov x8, #226
    adr x0, guard
    mov x1, #4096
    mov x2, #0
    svc #0
    adr x19, guard
    sub x19, x19, #8*DEPTH
    adr x20, buf
    mov x9, #1
    mov x10, #5
    stp x9, x10, [sp, #-16]!
    WORD
9:  mov x0, #0
    mov x8, #93
    svc #0
"""}
HEAD = '.macro PADDING\n.endm\n.include "tos_%s.inc"\n.text\n.globl _start\n_start:'
TAIL = "\n.bss\n.balign 4096\nbuf: .space 8192\nguard: .space 4096\n"

host = {"x86_64": "x86", "aarch64": "arm64"}[platform.machine()]
arch = sys.argv[1] if len(sys.argv) > 1 else host
prefix, wrap = ("", []) if arch == host else ("aarch64-linux-gnu-", ["qemu-aarch64-static"])
with tempfile.TemporaryDirectory() as tmp:
    print(f"{arch}: the depths, below what the word needs, at which it does NOT fault")
    print(f"{'word':18}needs  B       P")
    for word, need in WORDS:
        row = []
        for probe in (0, 1):
            missed = []
            for depth in range(need + 1):
                src = HEAD % arch + START[arch].replace("DEPTH", str(depth)).replace("WORD", word) + TAIL
                subprocess.run([prefix + "as", "-I", HERE, "--defsym", f"PROBE={probe}", "-o", tmp + "/u.o", "-"],
                               input=src, text=True, check=True)
                subprocess.run([prefix + "ld", "-o", tmp + "/u", tmp + "/u.o"], check=True)
                code = subprocess.run(wrap + [tmp + "/u"], capture_output=True).returncode
                if code not in (0, -11) or (depth == need and code):
                    sys.exit(f"{word} at depth {depth}: exit {code}")
                if depth < need and code == 0:
                    missed.append(str(depth))
            row.append(",".join(missed) or "none")
        print(f"{word:18}{need:5}  {row[0]:7} {row[1]}")
