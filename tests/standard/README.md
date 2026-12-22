# The standard core tests

The files that `make run-standard` loads. How the suite works is in
`docs/Testing_Framework.md`, "The standard core tests".

## Copied files

Copied byte for byte from `/usr/share/gforth/0.7.3/test/` as installed by the
Debian/Ubuntu package `gforth-common` 0.7.3. They are not edited here.

| File          | What it is                                      | Terms, as the file states them |
|---------------|-------------------------------------------------|--------------------------------|
| `tester.fs`   | Loads `ttester.fs` and names its words `{` `}`  | Public domain, no warranty |
| `ttester.fs`  | The tester, revised by Anton Ertl; its approximate floating-point comparison is from David N. Williams | Public domain. It also quotes the header of John Hayes' original, with the notice below |
| `coretest.fs` | John Hayes' core tests, modified by Anton Ertl  | "(C) 1995 JOHNS HOPKINS UNIVERSITY / APPLIED PHYSICS LABORATORY. MAY BE DISTRIBUTED FREELY AS LONG AS THIS COPYRIGHT NOTICE REMAINS." |
| `postpone.fs` | Anton Ertl's tests of `postpone`, based on `coretest.fs` | The same notice; his contributions are in the public domain |

The other files in that directory are under Gforth's license, the GPL version 3
or later, and are not copied. BasicForth is GPL version 2 only.

## BasicForth's own files

`prelude.fs` and `expected-failures.txt` are part of BasicForth and under its
license.
