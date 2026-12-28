# BasicForth Manual

A modern Forth environment for Linux, inspired by 1980s BASIC. Boot up and
start coding — games, robots, whatever you want.

This page gets you to a prompt and shows where everything is documented.
The documentation itself is built in: `help` and `tutorial`, at the prompt.

New to BasicForth? [Introducing BasicForth](https://youtu.be/CuPTiRLcroM)
(41 minutes) is a tour of the system and a short Forth primer.

## Get It Running

    sudo apt install git binutils gcc make
    git clone https://github.com/bblodget/BasicForth.git
    cd BasicForth
    make
    . ./setup.sh
    basicforth

`make` builds for the machine it runs on, x86-64 or ARM64. `. ./setup.sh`
points this shell at the checkout, so `basicforth` finds its libraries, its
examples and its help pages. To install a copy that needs no `setup.sh`:

    make install PREFIX=~/.local      # or: sudo make install

[Guides/Install.md](Guides/Install.md) has the rest: the optional libraries
for graphics, sound, gamepads and speech, the ARM64 cross-build, and the
tests. At the prompt that page is `help install`.

## A First Session

    $ basicforth
    > 2 3 + .
    5  ok
    > : square ( n -- n*n )  dup * ; ok
    > 7 square .
    49  ok
    > 1 2 3 .s
    <3> 1 2 3  ok
    > bye
    Goodbye!

Numbers go on the stack, a word takes what it needs from there, and `.`
prints the top item. `:` defines a new word and `;` ends it. `.s` shows the
stack without changing it.

A program is a file of the same text:

    basicforth snake.fs               # load a file, then the prompt
    > include snake.fs                # or load it from the prompt

`snake.fs` is one of the programs in `examples/`, which `setup.sh` and an
installed copy both put on the search path.

## Finding Things

    > help                    the topics
    > help stack              one topic's summary
    > help dup                one word's entry
    > apropos color           the pages that mention a word
    > words                   every word defined

    > tutorials               the interactive lessons
    > tutorial Arrays         start one; then next, back, step

A lesson runs at the prompt: it shows a step, you type, and `next` moves on.
What you define in a lesson stays defined.

## Where Everything Is

**The reference** is [Language-Reference/](Language-Reference/), one page per
topic, and each page is a `help` topic:

- **The language:**
  [Stack](Language-Reference/Stack.md),
  [Arithmetic](Language-Reference/Arithmetic.md),
  [Comparison](Language-Reference/Comparison.md),
  [Numbers](Language-Reference/Numbers.md),
  [Conditionals](Language-Reference/Conditionals.md),
  [Loops](Language-Reference/Loops.md),
  [Return-Stack](Language-Reference/Return-Stack.md),
  [Locals](Language-Reference/Locals.md),
  [Variables-Constants](Language-Reference/Variables-Constants.md),
  [Memory](Language-Reference/Memory.md) (with the heap),
  [Strings](Language-Reference/Strings.md),
  [Printing](Language-Reference/Printing.md),
  [Defining-Words](Language-Reference/Defining-Words.md),
  [Compiler](Language-Reference/Compiler.md),
  [Interpreter](Language-Reference/Interpreter.md) (with `catch` and `throw`).
- **Working at the prompt:**
  [Tools](Language-Reference/Tools.md) (`see`, `dis`, `time`, `sh`, `help`,
  `tutorial`),
  [Modules](Language-Reference/Modules.md) (`save`, `load`, `edit`, `redo`:
  keeping what you type as a program),
  [Shell](Language-Reference/Shell.md) (`ls`, `cd`, `cat`).
- **Programs and the system:**
  [Scripting](Language-Reference/Scripting.md) (`#!` scripts, arguments, exit
  status),
  [Files](Language-Reference/Files.md),
  [Terminal](Language-Reference/Terminal.md) (keys, cursor, color, buffered
  output),
  [Random](Language-Reference/Random.md),
  [Concurrency](Language-Reference/Concurrency.md) (threads),
  [FFI](Language-Reference/FFI.md) (calling C libraries),
  [Pkg](Language-Reference/Pkg.md) (packages).
- **Graphics and input:**
  [Graphics](Language-Reference/Graphics.md),
  [SDL3](Language-Reference/SDL3.md),
  [Fonts](Language-Reference/Fonts.md),
  [Pad](Language-Reference/Pad.md) (game controllers).
- **Sound and speech:**
  [Sound](Language-Reference/Sound.md),
  [Channels](Language-Reference/Channels.md),
  [Samples](Language-Reference/Samples.md),
  [Playing](Language-Reference/Playing.md),
  [Speech](Language-Reference/Speech.md),
  [Voice](Language-Reference/Voice.md).

**The lessons** are in [Tutorials/](Tutorials/), and `tutorials` lists them
with a line on each. They build things: an array, a game of snake, sprites
that move, sound, a program that uses the other cores.

**The guides** are in [Guides/](Guides/), and each is a `help` topic too:

- [Install](Guides/Install.md): building, installing, the optional libraries.
- [Environment](Guides/Environment.md): the environment variables, the search
  path, `setup.sh`.
- [x86](Guides/x86.md) and [ARM64](Guides/ARM64.md): reading what `dis` shows
  on each machine.

**The programs** in `examples/` are complete and short, and most say at the
top what they show.

**How it works inside** is in the other pages of this directory, which `help`
does not offer. [Planning.md](Planning.md) has the direction of the project,
[Compiler.md](Compiler.md) what the compiler lays down,
[Optimizing_BasicForth.md](Optimizing_BasicForth.md) how it became fast, and
[../CHANGELOG.md](../CHANGELOG.md) what changed in each release.
