# Return Stack

Besides the data stack, BasicForth has a second stack — the **return stack** —
which normally holds the return addresses of called words. You can borrow it for
short-term storage, which is handy when the value you need is buried under others
on the data stack.

Stack effects show both stacks: `( data -- data )` and `( R: before -- after )`.

At a glance:

    >r   ( x -- ) ( R: -- x )       move top item to the return stack
    r>   ( -- x ) ( R: x -- )       move it back to the data stack
    r@   ( -- x ) ( R: x -- x )     copy it back, leaving it there
    2>r  ( x1 x2 -- ) ( R: -- x1 x2 )       move the top pair
    2r>  ( -- x1 x2 ) ( R: x1 x2 -- )       move it back
    2r@  ( -- x1 x2 ) ( R: x1 x2 -- x1 x2 ) copy it back

**These words are compile-only** — use them inside a `:` definition, not at the
interactive prompt. Four rules keep the return stack safe:

- **Balance them.** Every `>r` needs a matching `r>`, and every `2>r` a
  matching `2r>`, in the same definition, before it returns — otherwise the word returns to the wrong place, usually an
  `invalid memory address`. One that never stops pushing is a `return stack overflow`.
- **Don't straddle a `;` or a word call** with an unbalanced item.
- **Leave the return addresses to words that mean it.** A word may take its own
  return address off with `r> drop`, and then returns to its caller's caller. It
  has to have been called for that, and it always is: a word that uses `>r`,
  `r>`, `r@` or one of the `2` forms, or calls a word that does, is never jumped to (below).
- **A `do … loop` keeps two cells there,** on top of what was there before it. So pair any
  `>r`/`r>` *within* a single pass, and fetch what you put there before the loop
  after it. `i` works in between, `j` does not.

**Calling a word last costs no return stack.** A definition that ends in a call
ends in a jump to that word instead, so the word returns straight to the
definition's caller. A word that ends by calling itself then runs in constant
return stack, however deep it goes:

    : down  dup if 1- recurse exit then drop ;
    10000000 down                 \ no overflow

`recurse` has to be the last thing before `;` or `exit`, and nothing in the word,
or in the words it calls, may use `>r` `r>` `r@`, their `2` forms, `execute`,
`compile,` or a deferred word. `recurse *` is not such a call: the `*` comes after it. Nor is a
`recurse` right before the last `then`; write `recurse exit then` instead.

This is one of the compiler's optimizations. With `BASICFORTH_OPTIMIZE=0` in the
environment every call uses return stack, and a deep recursion may overflow it.

## >r ( x -- ) ( R: -- x )
Move the top data-stack item to the return stack ("to-R").

    : foo  10 >r  20  r> + ;     \ 10 set aside, 20 pushed, brought back, added
    foo .                         \ 30

## r> ( -- x ) ( R: x -- )
Move the top return-stack item back to the data stack ("R-from").

    : foo  10 >r  20  r> + ;
    foo .                         \ 30

## r@ ( -- x ) ( R: x -- x )
Copy the top return-stack item to the data stack, leaving it on the return stack
("R-fetch"). Use it to peek at a stashed value without consuming it. In a loop
it does not give the index: that is `i`.

    : bar  5 >r  r@ r> + ;       \ copy 5, then bring the original back, add
    bar .                         \ 10

## 2>r ( x1 x2 -- ) ( R: -- x1 x2 )
Move the top pair to the return stack, keeping its order: `x2` ends up on top.
It is `swap >r >r`, so a single `r>` afterwards brings back `x2`.

    : foo  1 2 2>r  10  2r> + + ;   \ the pair set aside, then added in
    foo .                           \ 13

## 2r> ( -- x1 x2 ) ( R: x1 x2 -- )
Move the pair back in the order it went (`r> r> swap`). Handy for an address and
length that are in the way:

    : tag  ( c-addr u n -- )  -rot 2>r  .  2r> type ;
    s" apples" 3 tag                \ 3 apples

## 2r@ ( -- x1 x2 ) ( R: x1 x2 -- x1 x2 )
Copy the pair, leaving it on the return stack.

    : twice  ( c-addr u -- )  2>r  2r@ type  2r> type ;
    s" ha" twice                    \ haha

## See Also

- `help stack` — the data stack and its rearranging words.
- `help locals` — `{: a b c :}` holds values by name for the length of a
  definition. Locals live on their own stack, so they neither use nor disturb
  this one, and they need no matching `r>` to stay balanced.
- `help loops` — `do … loop`, which uses the return stack, and the index
  words `i`/`j`.
