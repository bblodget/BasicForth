BasicForth is a modern Forth environment for Linux, inspired by 1980s BASIC —
boot up and start coding. Multi-architecture (ARM64 + x86-64), pure assembly
with minimal library dependencies, targeting video games and robotics.

## Working Style

The way we like to work is: first we make a plan together, once we agree on the
plan and the go-ahead is given, then we execute the plan step by step.

## Conductor

One session leads, and Brandon talks only to it. That session, the
conductor, plans with him, splits agreed work into tasks, does or delegates
each, checks the result and merges it. Brandon's part is user testing and
feedback; he spot-checks, and does not review every diff.

**Workers are the exception.** A task that fits in one session the conductor
does itself. A worker (a subagent) is for a sizeable task that can run
alongside another: at most three at once, and at most one `[ENGINE]` task.

- **Isolation.** A worker that edits gets its own worktree and branch,
  removed once merged. Workers leave `docs/TODO.md` and `CHANGELOG.md`
  alone; the conductor writes those at merge.
- **Model.** Opus for a task that needs thought, Sonnet for one that is
  clear and decided, Haiku for searching and reading logs.
- **Brief.** Says what done means as something checkable (the item's "Done
  when" and the gates), what is already decided, and which files matter.
- **Trust the diff, not the report.** The conductor reads the diff and runs
  the gates itself before merging.

**Gates.** `make gates` before every merge, except one that changes only
notes the suites never read (`docs/TODO.md`, `CHANGELOG.md`, the design
docs). `make gates-all`, which adds the ARM64 qemu suites, and a run on the
Pi when a `.s` file or `core.fs` changed. A push to `staging` or `main`
starts CI on GitHub (`gh run list`); it reports and does not gate, so check
the run after pushing and say how it ended.

**Without asking:** edit, commit, make and remove worktrees and branches,
merge a reviewed branch into `staging`, push `staging` and work branches.

**Ask first:** anything on `main`; a tag or release; deleting unmerged
work; rewriting pushed history; and any decision that is Brandon's (what a
feature does, a new dependency, a change of design intent) before work
starts on it.

**Report** when a job ends, for someone who did not watch: what changed and
whether it works; the gate results as run; what was left undone or decided
along the way.

## Documentation

Reference docs live in docs/. Each covers one topic and is kept up to date
as the code evolves:

- Planning.md — vision, phases, design decisions
- Platform_Layer.md — platform API, termios, syscall reference, file I/O
- Core_Primitives.md — ASM primitives, data stack, where the top item lives
- Forth_Core_Words.md — Forth 2012 standard core vocabulary
- Conditionals.md — control flow compilation, branch encoding, error handling
- Defining_Words.md — CREATE, CONSTANT, VARIABLE, DOES>, dictionary layout
- String_Words.md — TYPE, S", .", COUNT, inline string compilation
- Pictured_Numeric_Output.md — <#, #, #S, #>, double-cell arithmetic, BASE
- Outer_Interpreter.md — REPL loop, forth_interpret_line, EVALUATE/INCLUDED
- ARM64_Quick_Reference.md — ARM64 instruction and register reference
- x86_Quick_Reference.md — x86-64 AT&T syntax reference

Three subdirectories are on BASICFORTH_DOCS, and so reachable from `help`:

- docs/Language-Reference/ — one page per topic, `## word ( stack )` entries
- docs/Tutorials/ — the interactive lessons `tutorial` replays
- docs/Guides/ — user-facing task pages (installing, and whatever joins it).
  Same page shape, but a Guide's `## ` headings must each be a SINGLE word:
  with no stack effect to stop the token scan, every word of a heading becomes
  a `help` topic. See docs/Help_System.md; the suite enforces it.

Everything else in docs/ is design and implementation notes, deliberately not
on that path — `help` should never offer them. docs/dev-notes/ likewise holds
notes on the development environment itself — the machines, boards and links
we build and test on, not the language.

## Development Environment

- Development on x86 Linux laptop using Claude Code
- x86-64: build and run natively on laptop
- ARM64: cross-compile with aarch64-linux-gnu-as + aarch64-linux-gnu-ld
- ARM64 smoke test with qemu-aarch64 (user-mode emulation)
- Deploy and test on Pumpkin Genio 510 board via SSH
- Top-level Makefile dispatches to arch-specific builds

## Architecture

- Multi-arch: src/arch/arm64/ and src/arch/x86/
- Shared Forth source: src/forth/core.fs (loaded at startup)
- Raw syscalls for all OS work (no libc calls in the platform layer); the
  binary is dynamically linked only so the FFI can dlopen C libraries (SDL3)
- Subroutine Threaded Code (STC)
- 64-bit cells (native word size on both architectures)
- Linux syscalls (SVC #0 on ARM64, syscall on x86-64)
- Platform layer abstraction (platform_linux.s) — isolates all OS interaction
  for future portability to Windows, bare metal, RTOS
- Open to minimal libraries for threading, graphics, sound where it makes sense

## Register Allocation

The code pointer is where the next compiled code goes. HERE, for data, is a
cell in memory (`data_here`), not a register.

### ARM64
- X19=DSP, X20=top of the data stack, X21=code pointer, X22=LATEST, SP=return stack
- TOS in X20, the second item at [X19]; depth is (sp0 - X19) / 8
- X27 and X28 hold the index of the innermost running `do` loop, as a sum:
  X28 = limit - 2^63, X27 = index - X28. A routine that borrows one restores it

### x86-64
- R15=DSP, R14=top of the data stack, R13=code pointer, R12=LATEST, RSP=return stack
- TOS in R14, the second item at [R15]; depth is (sp0 - R15) / 8
- RBX and RBP hold the index of the innermost running `do` loop, as a sum:
  RBP = limit - 2^63, RBX = index - RBP. A routine that borrows one restores it

## Related Projects

- BareMetalForth: ~/Dev/BareMetalForth/ (original x86-32 bare metal project)
- Pumpkian: ~/Dev/Pumpkian/ (Debian image builder for the target board)
