# Loop kernels, 2026-12-25

Inner loops written by hand both ways, before the loop pair went into
registers. Build: `gcc -O1 -o k main.c kx.s` (x86-64) or `ka.s` (ARM64);
`gcc -O1 -o k2 main2.c k2x.s` or `k2a.s`. Run with a repeat count
(100000 on the laptop, 20000 on the Pi 400). ns per pass, three rounds,
the rounds within 2%.

`main.c`: `do i @ + 8 +loop` over 6000 cells, and an empty `loop`.

| | Laptop | Pi 400 |
|---|---|---|
| `+loop` as compiled by v0.29.0 | 1.61 | 7.2 |
| pair in registers, the same test for the end | 1.53 | 7.3 |
| pair in registers, ended by overflow | 1.71 | 7.3 |
| ended by overflow, the step a known 8 | 1.58 | 3.9 |
| empty `loop` as compiled by v0.29.0 | 0.41 | 3.9 |
| empty `loop`, pair in registers | 0.20 | 1.1 |

`main2.c`: the sieve's `do 0 i c! dup +loop` over 8190 bytes by 3, and
`bubble`'s `do i 2@ > if ... then 8 +loop` over 6000 cells that need no
swap.

| | Laptop sieve | Laptop bubble | Pi sieve | Pi bubble |
|---|---|---|---|---|
| as compiled by v0.29.0 | 1.26 | 1.12 | 8.9 | 6.8 |
| pair in registers | 1.04 | 1.07 | 8.3 | 7.8 |
| `i` used in place, pair in memory | 0.84 | | 7.8 | |
| pair in registers, `i` used in place, and for `bubble` the step known | 0.42 | 0.73 | 3.6 | 3.3 |
| and `dup +loop` as one | 0.20 | | 1.1 | |

`main3.c` (with `k3x.s` or `k3a.s`), after both parts were built: a loop
over 6000 cells by index, as v0.30.0 compiles it and with `i cells` and
the array's address taken as one item.

| | Laptop | Pi 400 |
|---|---|---|
| `arr i cells + @ +`, as compiled | 1.58 | 5.0 |
| `arr i cells + @ +`, as one item | 1.58 | 4.2 |
| `7 arr i cells + !`, as compiled | 0.62 | 4.0 |
| `7 arr i cells + !`, as one item | 0.22 | 1.4 |
