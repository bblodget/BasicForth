\ BasicForth pkg.fs -- install, remove and list packages, and the sources of them
\ Copyright (C) 2026 Brandon Blodget
\ SPDX-License-Identifier: GPL-2.0-only
\
\ The verbs that put a package where BasicForth looks for one, take it out
\ again, and say what is there:
\
\   require pkg.fs
\   pkg-install ~/Dev/dark-star       \ from a checkout on this machine
\   packages                          \ what is installed
\   packages dark-star                \ one of them, in detail
\   pkg-remove dark-star
\
\   add-source brandon https://github.com/bblodget/basicforth-packages
\   sources                           \ the sources you have added
\   remove-source brandon             \ stop trusting one
\   pkg-install greeting              \ by name, from a source
\   refresh                           \ fetch every source's list again
\   upgrade greeting                  \ move to the commit its source now pins
\   rollback greeting                 \ and back to the one before
\
\ A package is a directory with a package.info and a src/ (help pkg-install).
\ Installing it does not copy anything. It LINKS: src/ becomes lib/<name>
\ under the package root, each docs/Packages/*.md and docs/Tutorials/*.md
\ becomes <name>::<page>.md in the matching docs directory, and bin/<name>,
\ if there is one, becomes a command in ~/.local/bin. The package root is
\ $BASICFORTH_PACKAGES, else ~/.basicforth -- the same rule core.fs uses to
\ put those directories on the search paths at startup.
\
\ LINKS, AND LINKS TO THE DIRECTORY. A package's files find each other by
\ looking beside the file that was reached, so linking src/ as one directory
\ keeps them together; linking its files one by one would strand every
\ sibling (Package_Registry.md, item 8, has the decoy that proved it). And a
\ link means the checkout you develop in IS the installed copy -- no stale
\ second tree to forget about.
\
\ THE MANIFEST IS THE AUTHORITY. Every link install creates is recorded in
\ <root>/installed, with its target, and pkg-remove deletes only what that
\ file authorises AND what still looks like it: a symlink, in the directory
\ install would have used, pointing where the record says. Either test alone
\ is too weak. The manifest is plain text anything can edit, so trusting it
\ alone would delete whatever it names; the shape rule alone is a heuristic
\ that would claim links made by hand. A path has to pass both, or the whole
\ remove stops and names it. Nothing is ever deleted recursively, and a link
\ is never followed.
\
\ Both verbs show their plan and ask before touching anything. `true to
\ pkg-yes` skips the question, for scripts and for the suite.
\
\ pkg-install on a package that is already installed, from the same checkout,
\ REFRESHES it: links for pages the checkout has gained, and the same checked
\ removal for ones it has lost.
\
\ A SOURCE is a git repository holding one file, `packages`: a block of
\ Key: value lines per package, naming the package's own repository and the
\ full commit id the source's keeper read. add-source is the decision to
\ trust one, and it asks. pkg-install <name> then clones that repository AT
\ THAT COMMIT into <root>/packages/<name>/<commit>/ and links it exactly as
\ a local checkout is linked. refresh fetches the lists again and touches
\ nothing installed; upgrade is the only thing that moves an installed
\ package to a newer commit, it reads the lists as they are on this machine,
\ and it keeps the clone it moved away from so that rollback needs no network. Everything a source says is remote data: a
\ name, an address and a commit id are each validated when read, and an
\ entry that fails is not offered.
\
\ Every step that touches the filesystem shells out (ln, mkdir, readlink,
\ rm, test), through shellutil.fs so each path is quoted data. There are no
\ link or directory primitives, and this is not the place to grow them.

require shellutil.fs

false value pkg-yes                         \ true: never ask (y/n)

\ --- buffers ---------------------------------------------------------------
\ Heap, not dictionary: pkg.fs is a tool, and its ~30 KB of scratch should not
\ be paid for in the space definitions live in.
1024 constant (pk-pmax)                     \ one canonical path
: (pk-alloc) ( n -- a )  allocate abort" pkg: cannot allocate" ;
(pk-pmax)    (pk-alloc) constant (pk-dir)   variable (pk-dir#)   \ the package, canonical
512          (pk-alloc) constant (pk-root)  variable (pk-root#)  \ the package root
512          (pk-alloc) constant (pk-bin)   variable (pk-bin#)   \ where commands go
(pk-pmax)    (pk-alloc) constant (pk-man)   variable (pk-man#)   \ <root>/installed
(pk-pmax)    (pk-alloc) constant (pk-tmp)   variable (pk-tmp#)   \ <root>/installed.tmp
64           (pk-alloc) constant (pk-nm)    variable (pk-nm#)    \ Package:
64           (pk-alloc) constant (pk-ver)   variable (pk-ver#)   \ Version:
256          (pk-alloc) constant (pk-ent)   variable (pk-ent#)   \ Entry:
256          (pk-alloc) constant (pk-desc)  variable (pk-desc#)  \ Description:
256          (pk-alloc) constant (pk-home)  variable (pk-home#)  \ Homepage:
64           (pk-alloc) constant (pk-src)   variable (pk-src#)   \ the source being listed
\ One entry being built: its path and its target. 2 KB each, which no
\ combination of the bounded pieces below can reach (root 512 + name 64 +
\ page 256 + fixed text), so (sp-add)'s lack of a bounds check is safe here.
(pk-pmax) 2* (pk-alloc) constant (pk-p)     variable (pk-p#)
(pk-pmax) 2* (pk-alloc) constant (pk-t)     variable (pk-t#)
\ The plan: manifest lines, exactly as they will be written. Printing the
\ plan, applying it and recording it all read this one buffer, so what the
\ user approved is what gets made and what gets remembered.
16384 constant (pk-plmax)
(pk-plmax)   (pk-alloc) constant (pk-plan)  variable (pk-plan#)
\ A package's lines as the manifest has them now, for a refresh to compare
\ the plan against.
(pk-plmax)   (pk-alloc) constant (pk-old)   variable (pk-old#)
2048         (pk-alloc) constant (pk-line)                       \ a line read from a file
4096 constant (pk-lsmax)                    \ filenames listed from one docs dir
(pk-lsmax)   (pk-alloc) constant (pk-ls)    variable (pk-ls#)
variable (pk-fresh)                         \ did install have to create lib/?
\ A scratch path of our own making: <root>/packages/..., <root>/index/...
(pk-pmax) 2* (pk-alloc) constant (pk-q)     variable (pk-q#)
\ What was typed, when it could be a package name; and the source a local
\ directory of that name hides.
64           (pk-alloc) constant (pk-arg)    variable (pk-arg#)
64           (pk-alloc) constant (pk-shadow) variable (pk-shadow#)
\ Where the package in hand comes from: `local`, or a source's name.
64           (pk-alloc) constant (pk-from)   variable (pk-from#)
variable (pk-cloned)                        \ true: (pk-dir$) is a clone we made
\ The source list (<root>/sources) and one source's manifest are each read
\ WHOLE, so walking them can nest with anything that reads a file by lines.
4096  constant (pk-srcmax)
(pk-srcmax)  (pk-alloc) constant (pk-srcs)   variable (pk-srcs#)
65536 constant (pk-catmax)
(pk-catmax)  (pk-alloc) constant (pk-cat)    variable (pk-cat#)
\ One entry of a source's manifest.
64           (pk-alloc) constant (pk-c-nm)   variable (pk-c-nm#)
256          (pk-alloc) constant (pk-c-desc) variable (pk-c-desc#)
64           (pk-alloc) constant (pk-c-ver)  variable (pk-c-ver#)
512          (pk-alloc) constant (pk-c-repo) variable (pk-c-repo#)
64           (pk-alloc) constant (pk-c-sha)  variable (pk-c-sha#)
\ add-source's two arguments.
64           (pk-alloc) constant (pk-s-nm)   variable (pk-s-nm#)
512          (pk-alloc) constant (pk-s-url)  variable (pk-s-url#)
128          (pk-alloc) constant (pk-sb)     variable (pk-sb#)    \ "packages/<name>"
512          (pk-alloc) constant (pk-offers) variable (pk-offers#) \ sources offering a name

: (pk-!) ( a u buf max var -- )             \ copy into a buffer, refusing overflow
    {: buf max var :}
    dup max > abort" pkg: a path or name is too long"
    dup var !  buf swap cmove ;
: (pk-!cut) ( a u buf max var -- )          \ copy what fits; for text that is only shown
    {: buf max var :}
    max min  dup var !  buf swap cmove ;
: (pk-dir$)  ( -- a u )  (pk-dir)  (pk-dir#)  @ ;
: (pk-root$) ( -- a u )  (pk-root) (pk-root#) @ ;
: (pk-bin$)  ( -- a u )  (pk-bin)  (pk-bin#)  @ ;
: (pk-man$)  ( -- a u )  (pk-man)  (pk-man#)  @ ;
: (pk-tmp$)  ( -- a u )  (pk-tmp)  (pk-tmp#)  @ ;
: (pk-nm$)   ( -- a u )  (pk-nm)   (pk-nm#)   @ ;
: (pk-ver$)  ( -- a u )  (pk-ver)  (pk-ver#)  @ ;
: (pk-ent$)  ( -- a u )  (pk-ent)  (pk-ent#)  @ ;
: (pk-desc$) ( -- a u )  (pk-desc) (pk-desc#) @ ;
: (pk-home$) ( -- a u )  (pk-home) (pk-home#) @ ;
: (pk-p$)    ( -- a u )  (pk-p)    (pk-p#)    @ ;
: (pk-t$)    ( -- a u )  (pk-t)    (pk-t#)    @ ;
: (pk-q$)    ( -- a u )  (pk-q)    (pk-q#)    @ ;
: (pk-arg$)  ( -- a u )  (pk-arg)  (pk-arg#)  @ ;
: (pk-from$) ( -- a u )  (pk-from) (pk-from#) @ ;
: (pk-src$)  ( -- a u )  (pk-src)  (pk-src#)  @ ;
: (pk-sb$)   ( -- a u )  (pk-sb)   (pk-sb#)   @ ;
: (pk-c-nm$)   ( -- a u )  (pk-c-nm)   (pk-c-nm#)   @ ;
: (pk-c-desc$) ( -- a u )  (pk-c-desc) (pk-c-desc#) @ ;
: (pk-c-ver$)  ( -- a u )  (pk-c-ver)  (pk-c-ver#)  @ ;
: (pk-c-repo$) ( -- a u )  (pk-c-repo) (pk-c-repo#) @ ;
: (pk-c-sha$)  ( -- a u )  (pk-c-sha)  (pk-c-sha#)  @ ;
: (pk-s-nm$)   ( -- a u )  (pk-s-nm)   (pk-s-nm#)   @ ;
: (pk-s-url$)  ( -- a u )  (pk-s-url)  (pk-s-url#)  @ ;

\ Building a path piecewise. (sp-end)/(sp-add) are core.fs's write pointer and
\ appender, the same pair path-join uses.
: (sp-c) ( ch -- )  (sp-end) @ c!  1 (sp-end) +! ;
: (pk-p0) ( -- )  (pk-p) (sp-end) ! ;
: (pk-p!) ( -- )  (sp-end) @ (pk-p) - (pk-p#) ! ;
: (pk-t0) ( -- )  (pk-t) (sp-end) ! ;
: (pk-t!) ( -- )  (sp-end) @ (pk-t) - (pk-t#) ! ;
: (pk-q0) ( -- )  (pk-q) (sp-end) ! ;
: (pk-q!) ( -- )  (sp-end) @ (pk-q) - (pk-q#) ! ;

\ --- strings ---------------------------------------------------------------
: (pk-index) ( a u ch -- i | -1 )           \ first position of ch
    {: ch :}  0 ?do  dup i + c@ ch = if  drop i unloop exit  then  loop
    drop -1 ;
: (pk-split) ( a u ch -- a1 u1 a2 u2 )      \ at the first ch; a2 u2 empty if none
    >r 2dup r> (pk-index)  dup 0< if  drop 2dup + 0 exit  then     ( a u i )
    >r over r@ 2swap r> 1+ /string ;
: (pk-field) ( a u n -- fa fu )             \ the nth tab-separated field
    0 ?do  9 (pk-split) 2swap 2drop  loop  9 (pk-split) 2drop ;
: (pk-ltrim) ( a u -- a u )
    begin  dup 0> if  over c@ bl 1+ <  else  false  then  while  1 /string  repeat ;
: (pk-rtrim) ( a u -- a u )
    begin  dup 0> if  2dup + 1- c@ bl 1+ <  else  false  then  while  1-  repeat ;
: (pk-parent) ( a u -- a u' )               \ the directory part; "" for none
    begin  dup  while
        2dup 1- + c@ [char] / = if  1- exit  then  1-
    repeat ;
: (pk-starts?) ( a u pa pu -- f )
    {: pa pu :}  dup pu < if  2drop false exit  then
    drop pu pa pu compare 0= ;
: (pk-ends?) ( a u sa su -- f )
    {: sa su :}  dup su < if  2drop false exit  then
    dup su - /string  sa su compare 0= ;

\ Text out of a package.info is somebody else's. Today it is a file on this
\ machine; once sources exist it will be a manifest fetched from one. So it
\ is printed with control characters replaced -- a description does not get
\ to move the cursor or recolour the terminal.
: (pk-type) ( a u -- )
    0 ?do  dup i + c@  dup bl < over 127 = or if  drop [char] ?  then  emit  loop  drop ;

\ A NAME IS VALIDATED, NOT TRUSTED. It comes from package.info, and later from
\ a source's manifest -- remote data either way -- and it is spliced into every
\ path below with the pattern <dir>/<name>. A name of `../../.ssh` fits that
\ pattern perfectly and lands outside the root. So: lowercase, digits, internal
\ dashes, 1..32 characters. The same rule covers a page name, which sits in the
\ same kind of hole (<name>::<page>.md).
: (pk-name-ch?) ( ch -- f )
    dup  [char] a [char] z 1+ within
    over [char] 0 [char] 9 1+ within or
    swap [char] - = or ;
: (pk-name?) ( a u -- f )
    dup 1 < over 32 > or if  2drop false exit  then
    over c@ [char] - =  if  2drop false exit  then
    2dup + 1- c@ [char] - = if  2drop false exit  then
    0 ?do  dup i + c@ (pk-name-ch?) 0= if  drop false unloop exit  then  loop
    drop true ;

\ A COMMIT ID IS THE WHOLE THING OR NOTHING: 40 lowercase hex digits. A tag
\ is a pointer its owner can move and a short id is a prefix, so neither
\ pins anything.
: (pk-sha?) ( a u -- f )
    dup 40 <> if  2drop false exit  then
    0 ?do  dup i + c@
        dup [char] 0 [char] 9 1+ within  swap [char] a [char] f 1+ within  or
        0= if  drop false unloop exit  then
    loop  drop true ;
: (pk-has?) ( a u pa pu -- f )              \ does a u contain pa pu?
    {: pa pu :}
    begin  dup pu < 0=  while
        2dup pa pu (pk-starts?) if  2drop true exit  then  1 /string
    repeat  2drop false ;
\ AN ADDRESS IS AN ALLOW-LIST. git accepts address forms that run a command
\ (ext::...), and an address from a source's manifest is remote data. So:
\ printable, no spaces, and one of https://, ssh://, git@host:path, file:///
\ or an absolute path -- with no `-` where a host would begin, which is how
\ an address has been made to pass ssh an option.
: (pk-url?) ( a u -- f )
    dup 1 < over 500 > or if  2drop false exit  then
    2dup 0 ?do  dup i + c@  dup 33 < swap 126 > or if  drop 2drop false unloop exit  then  loop  drop
    2dup s" ://-" (pk-has?) if  2drop false exit  then
    2dup s" @-"   (pk-has?) if  2drop false exit  then
    2dup s" https://" (pk-starts?) if  2drop true exit  then
    2dup s" ssh://"   (pk-starts?) if  2drop true exit  then
    2dup s" git@"     (pk-starts?) if  2drop true exit  then
    2dup s" file:///" (pk-starts?) if  2drop true exit  then
    drop c@ [char] / = ;

\ --- shelling out ----------------------------------------------------------
\ Every path is (cmd+q)'d: quoted data, never syntax. `--` ends option parsing
\ so a path beginning with `-` cannot become one.
: (pk-ok?) ( -- f )  (cmd-run) 0= ;
: (pk-test) ( a u ch -- f )                 \ test -<ch> 'path'
    (cmd0) s" test -" (cmd+) (cmd+c) bl (cmd+c) (cmd+q) (pk-ok?) ;
: (pk-dir?)   ( a u -- f )  [char] d (pk-test) ;
: (pk-file?)  ( a u -- f )  [char] f (pk-test) ;
: (pk-link?)  ( a u -- f )  [char] L (pk-test) ;
: (pk-there?) ( a u -- f )                  \ anything at all, a dangling link included
    2dup (pk-link?) if  2drop true exit  then  [char] e (pk-test) ;
\ A captured line lives in (cmd-ln), which the NEXT shell word overwrites --
\ copy it out before composing anything else. A line that fills the buffer
\ was probably cut, and a cut path is not a path: refuse it.
: (pk-capture) ( -- a u true | false )
    (cmd-line1) 0= if  false exit  then
    dup 500 > if  drop false exit  then  (cmd-ln) swap true ;
: (pk-canon) ( a u -- ca cu true | false )  \ readlink -f: absolute, no links
    (cmd0) s" readlink -f -- " (cmd+) (cmd+q) (pk-capture) ;
: (pk-readlink) ( a u -- ta tu true | false )   \ what a symlink says, verbatim
    (cmd0) s" readlink -- " (cmd+) (cmd+q) (pk-capture) ;
: (pk-mkdir) ( a u -- f )  (cmd0) s" mkdir -p -- " (cmd+) (cmd+q) (pk-ok?) ;
: (pk-ln) ( ta tu pa pu -- f )              \ ln -sfn 'target' 'path'
    (cmd0) s" ln -sfn -- " (cmd+) 2swap (cmd+q) bl (cmd+c) (cmd+q) (pk-ok?) ;
: (pk-rm) ( a u -- f )  (cmd0) s" rm -f -- " (cmd+) (cmd+q) (pk-ok?) ;
\ Several checks serve more than one verb; a refusal
\ is signed with the verb that was typed.
2variable (pk-who)
\ TWO FRONT DOORS. The same words serve the REPL and the `chip` command, and
\ a message names a verb as it is typed where the reader is: pkg-install
\ here, `chip install` there. chip also wants an exit status, so a verb that
\ could not do what was asked, and says so without aborting, notes it.
variable (pk-chip)                          \ true: running as the chip command
variable (pk-rc)                            \ non-zero: something asked for was not done
: (pk-rc!) ( -- )  1 (pk-rc) ! ;
: (pk-verb.) ( a u -- )
    (pk-chip) @ if  ." chip "  2dup s" pkg-" (pk-starts?) if  4 /string  then  then  type ;
: (pk-in.) ( -- )  s" pkg-install" (pk-verb.) ;
: (pk-rm.) ( -- )  s" pkg-remove"  (pk-verb.) ;
: (pk-rf.) ( -- )  s" refresh"     (pk-verb.) ;
: (pk-who.) ( -- )  (pk-who) 2@ (pk-verb.) ." : " ;
: (pk-fail) ( f -- f )  dup if  (pk-who.)  then ;   \ sign the abort" that follows
variable (pk-moving)                        \ true: an upgrade or rollback (see (pk-claimable))
2variable (pk-vkept)                        \ the kept clone of the record being checked

\ git. Never asked to prompt (a REPL is no place for a password dialogue),
\ never allowed the ext:: transport, and every address and path quoted.
: (pk-git0) ( -- )  (cmd0) s" GIT_TERMINAL_PROMPT=0 git -c protocol.ext.allow=never " (cmd+) ;
: (pk-git-src) ( url-a url-u dir-a dir-u -- f )     \ a source: its tip, no history
    (pk-git0) s" clone -q --no-local --depth 1 -- " (cmd+)
    2swap (cmd+q) bl (cmd+c) (cmd+q) (pk-ok?) ;
: (pk-git-at) ( url-a url-u dir-a dir-u sha-a sha-u -- f )   \ a package, at one commit
    {: da du sa su :}
    (pk-git0) s" clone -q --no-local --no-checkout -- " (cmd+)
    (cmd+q) bl (cmd+c) da du (cmd+q)
    s"  && git -C " (cmd+) da du (cmd+q)
    s"  -c advice.detachedHead=false checkout -q --detach " (cmd+) sa su (cmd+q)
    (pk-ok?) ;
: (pk-git-head) ( dir-a dir-u -- a u true | false ) \ the commit a clone is at
    (cmd0) s" git -C " (cmd+) (cmd+q) s"  rev-parse HEAD" (cmd+) (pk-capture) ;

\ Listing a docs directory. The names are COLLECTED before anything else runs,
\ because reading the pipe and running a test share one command buffer.
\ A name that will not fit is REMEMBERED, not aborted on: the pipe is open
\ while names arrive, and an abort from inside the loop would leave it open.
\ The rest of the listing is drained, the pipe closed, and then it is reported.
variable (pk-ls-err)                        \ 0 fine, 1 a name too long, 2 too many
: (pk-ls0) ( -- )  0 (pk-ls#) !  0 (pk-ls-err) ! ;
: (pk-ls+) ( a u -- )                       \ append one counted name
    (pk-ls-err) @ if  2drop exit  then
    dup 255 > if  2drop 1 (pk-ls-err) ! exit  then
    (pk-ls#) @ over + 1+ (pk-lsmax) > if  2drop 2 (pk-ls-err) ! exit  then
    (pk-ls) (pk-ls#) @ +  2dup c!  1+ swap dup >r cmove  r> 1+ (pk-ls#) +! ;
: (pk-ls-md) ( dir-a dir-u -- )             \ every *.md in that directory
    (pk-ls0)
    (cmd0) s" cd " (cmd+) (cmd+q) s"  2>/dev/null && ls -1 -- *.md 2>/dev/null" (cmd+)
    (cmd-open) 0= if  exit  then
    begin  (cmd-read)  while  (cmd-ln) swap (pk-ls+)  repeat
    (cmd-close)
    (pk-ls-err) @ 1 = abort" pkg: a filename in docs/ is too long"
    (pk-ls-err) @ 2 = abort" pkg: too many files in one docs directory" ;
: (pk-ls-each) ( xt -- )                    \ xt ( name-a name-u -- )
    {: xt :}
    (pk-ls) (pk-ls#) @ +  (pk-ls)           ( end p )
    begin  2dup >  while  count 2dup + >r  xt execute  r>  repeat  2drop ;

\ --- roots -----------------------------------------------------------------
: (pk-root!) ( -- )
    s" BASICFORTH_PACKAGES" getenv dup if
        (pk-root) 500 (pk-root#) (pk-!) exit  then  2drop
    (home-dir) dup 0= abort" pkg: neither BASICFORTH_PACKAGES nor HOME is set"
    dup 480 > abort" pkg: HOME is too long"
    (pk-root) (sp-end) !  (sp-add)  s" /.basicforth" (sp-add)
    (sp-end) @ (pk-root) - (pk-root#) ! ;
: (pk-bin!) ( -- )
    s" BASICFORTH_BIN" getenv dup if
        (pk-bin) 500 (pk-bin#) (pk-!) exit  then  2drop
    (home-dir) dup 0= abort" pkg: neither BASICFORTH_BIN nor HOME is set"
    dup 480 > abort" pkg: HOME is too long"
    (pk-bin) (sp-end) !  (sp-add)  s" /.local/bin" (sp-add)
    (sp-end) @ (pk-bin) - (pk-bin#) ! ;
: pkg-root ( -- c-addr u )  (pk-root!) (pk-root$) ;
: pkg-bin  ( -- c-addr u )  (pk-bin!)  (pk-bin$) ;
: (pk-begin) ( -- )
    (pk-root!) (pk-bin!)  false (pk-moving) !  0 0 (pk-vkept) 2!
    (pk-root$) s" installed"     path-join (pk-man) (pk-pmax) (pk-man#) (pk-!)
    (pk-root$) s" installed.tmp" path-join (pk-tmp) (pk-pmax) (pk-tmp#) (pk-!) ;

\ --- trees we own ----------------------------------------------------------
\ Two places under the root hold whole directory trees, and those are the
\ only things here ever deleted recursively: a source's clone in index/, and
\ a package's clone in packages/<name>/. A recursive delete follows its
\ PATH, so a link standing where `packages` or `<name>` should be would aim
\ it somewhere else. So before one: the entry itself must not be a link, and
\ its parent, resolved, must be exactly <root>/<sub>, resolved -- which makes
\ every component above it a real directory inside the real root.
: (pk-in-root?) ( path-a path-u sub-a sub-u -- f )
    {: pa pu sa su :}
    pa pu (pk-link?) if  false exit  then
    (pk-root$) (pk-canon) 0= if  false exit  then
    (pk-t0)  (sp-add)  [char] / (sp-c)  sa su (sp-add)  (pk-t!)
    pa pu (pk-parent) (pk-canon) 0= if  false exit  then
    (pk-t$) compare 0= ;
: (pk-rm-tree) ( path-a path-u sub-a sub-u -- )     \ nothing there is not an error
    2over (pk-there?) 0= if  2drop 2drop exit  then
    2over 2swap (pk-in-root?) 0= if
        (pk-who.) type ."  is not inside the package root where it should be" cr
        true abort" refusing to delete it"  then
    (cmd0) s" rm -rf -- " (cmd+) (cmd+q)
    (pk-ok?) 0= abort" pkg: could not delete a directory" ;
: (pk-pkgdir) ( name-a name-u -- a u )      \ <root>/packages/<name>, in (pk-q)
    (pk-q0)  (pk-root$) (sp-add)  s" /packages/" (sp-add)  (sp-add)  (pk-q!)  (pk-q$) ;
: (pk-indexdir) ( src-a src-u -- a u )      \ <root>/index/<source>, in (pk-q)
    (pk-q0)  (pk-root$) (sp-add)  s" /index/" (sp-add)  (sp-add)  (pk-q!)  (pk-q$) ;
: (pk-sub-pkg) ( name-a name-u -- a u )     \ "packages/<name>", in (pk-sb)
    (pk-sb) (sp-end) !  s" packages/" (sp-add)  (sp-add)
    (sp-end) @ (pk-sb) - (pk-sb#) !  (pk-sb$) ;

\ --- the manifest ----------------------------------------------------------
\ One line per thing install made, tab-separated:
\   <name>  package  <package dir>  <source, or `local`>  <version>
\   <name>  clone    <the clone>    <the repository it came from>
\   <name>  lib      <link>         <target>
\   <name>  page     <link>         <target>
\   <name>  lesson   <link>         <target>
\   <name>  command  <link>         <target>
\   <name>  kept     <a clone>      <the repository it came from>
\ A clone line is there only for a package installed from a source; its last
\ path component is the commit. A kept line is the clone an upgrade moved
\ away from, held so that rollback can return to it.
\ Tabs, because a home directory can contain a space. Recording the target,
\ not just the link, is what lets remove check that a link still points where
\ it did -- and what a later version needs when a package moves its files.
: (pk-line-name) ( la lu -- a u )  0 (pk-field) ;
: (pk-line-kind) ( la lu -- a u )  1 (pk-field) ;
: (pk-line-path) ( la lu -- a u )  2 (pk-field) ;
: (pk-line-tgt)  ( la lu -- a u )  3 (pk-field) ;
: (pk-pkg-line?) ( la lu -- f )  (pk-line-kind) s" package" compare 0= ;

\ Call xt for every line of the manifest. Lines are read into (pk-line); the xt
\ must not call anything that reads a file into it.
: (pk-man-each) ( xt -- )
    {: xt :}
    (pk-man$) r/o open-file if  drop exit  then     ( fid )
    begin
        (pk-line) 2047 2 pick read-line abort" pkg: cannot read the manifest"
    while                                   ( fid u )
        (pk-line) swap xt execute
    repeat  drop close-file drop ;
variable (pk-found)
: (pk-name-match) ( la lu -- )
    (pk-line-name) (pk-nm$) compare 0= if  true (pk-found) !  then ;
: (pk-installed?) ( -- f )                  \ does the manifest know (pk-nm$)?
    false (pk-found) !  ['] (pk-name-match) (pk-man-each)  (pk-found) @ ;

\ Rewrite: every line except (pk-nm$)'s, then the plan. To a temporary file
\ first and renamed over the old one, so the manifest is always one whole
\ version or the other -- an interruption cannot leave half of each.
variable (pk-wfid)
: (pk-man-copy) ( la lu -- )
    2dup (pk-line-name) (pk-nm$) compare 0= if  2drop exit  then
    (pk-wfid) @ write-line abort" pkg: cannot write the manifest" ;
: (pk-man-rewrite) ( -- )
    (pk-tmp$) w/o create-file abort" pkg: cannot create the manifest (is the package root writable?)"
    (pk-wfid) !
    ['] (pk-man-copy) (pk-man-each)
    (pk-plan) (pk-plan#) @ (pk-wfid) @ write-file abort" pkg: cannot write the manifest"
    (pk-wfid) @ close-file drop
    (pk-tmp$) (pk-man$) rename-file abort" pkg: cannot replace the manifest" ;

\ --- the plan --------------------------------------------------------------
: (pk-plan0) ( -- )  0 (pk-plan#) ! ;
: (pk-plan-room) ( n -- )
    (pk-plan#) @ + (pk-plmax) > abort" pkg: too many entries to hold at once" ;
: (pk-plan-begin) ( -- )  (pk-plan) (pk-plan#) @ + (sp-end) ! ;
: (pk-plan-end) ( -- )    (sp-end) @ (pk-plan) - (pk-plan#) ! ;
: (pk-plan+) ( kind-a kind-u -- )           \ record (pk-nm$) kind (pk-p$) (pk-t$)
    (pk-nm#) @ (pk-p#) @ + (pk-t#) @ + 16 + (pk-plan-room)
    (pk-plan-begin)
    (pk-nm$) (sp-add)  9 (sp-c)  (sp-add)  9 (sp-c)
    (pk-p$) (sp-add)   9 (sp-c)  (pk-t$) (sp-add)  10 (sp-c)
    (pk-plan-end) ;
: (pk-plan-pkg) ( -- )                      \ the package line
    (pk-nm#) @ (pk-dir#) @ + (pk-ver#) @ + (pk-from#) @ + 32 + (pk-plan-room)
    (pk-plan-begin)
    (pk-nm$) (sp-add)  9 (sp-c)  s" package" (sp-add)  9 (sp-c)
    (pk-dir$) (sp-add)  9 (sp-c)  (pk-from$) (sp-add)  9 (sp-c)
    (pk-ver$) (sp-add)  10 (sp-c)
    (pk-plan-end) ;
: (pk-lines-each) ( a u xt -- )              \ xt ( la lu -- ), one line at a time
    {: xt :}
    begin  dup  while
        10 (pk-split) 2swap xt execute
    repeat  2drop ;
: (pk-plan-each) ( xt -- )  >r  (pk-plan) (pk-plan#) @  r> (pk-lines-each) ;
: (pk-old-each)  ( xt -- )  >r  (pk-old)  (pk-old#)  @  r> (pk-lines-each) ;

\ A package installed from a source MOVES between commits (upgrade, rollback):
\ its links are repointed, not claimed afresh. While one is moving, a path its
\ own record holds is its own -- the record has been checked against the disk
\ by then, as pkg-remove checks it.
: (pk-link-line?) ( la lu -- f )            \ a link's line, not the package's or a tree's
    (pk-line-kind)
    2dup s" package" compare 0= if  2drop false exit  then
    2dup s" clone"   compare 0= if  2drop false exit  then
         s" kept"    compare 0= 0= ;
2variable (pk-pwant)   variable (pk-phit)
: (pk-same-path) ( la lu -- )
    2dup (pk-link-line?) 0= if  2drop exit  then
    (pk-line-path) (pk-pwant) 2@ compare 0= if  true (pk-phit) !  then ;
: (pk-path-in-old?)  ( a u -- f )
    (pk-pwant) 2!  false (pk-phit) !  ['] (pk-same-path) (pk-old-each)   (pk-phit) @ ;
: (pk-path-in-plan?) ( a u -- f )
    (pk-pwant) 2!  false (pk-phit) !  ['] (pk-same-path) (pk-plan-each)  (pk-phit) @ ;

\ Does the path this entry wants already have something at it? A symlink that
\ ALREADY leads to our target is adopted -- that is how a layout made by hand
\ before pkg.fs existed becomes a recorded one, by installing over it. Anything
\ else standing there is not ours to replace, and install stops rather than
\ guess. The command directory is the case that matters: ~/.local/bin holds
\ things that have nothing to do with BasicForth.
\ "Leads to" is judged RESOLVED, since a hand-made link may spell the same
\ place through a symlinked parent; apply then re-links it in canonical form,
\ so what the manifest records is the text the link actually carries.
: (pk-claimable) ( -- )                     \ (pk-p$) is free, or already ours
    (pk-moving) @ if  (pk-p$) (pk-path-in-old?) if  exit  then  then
    (pk-p$) (pk-link?) if
        (pk-p$) (pk-canon) if  (pk-t$) compare 0= if  exit  then  then
        (pk-who.) (pk-p$) type ."  already exists and points elsewhere" cr
        ." refusing to replace it -- move it aside, or " (pk-rm.) ."  what owns it" cr  abort
    then
    (pk-p$) (pk-there?) if
        (pk-who.) (pk-p$) type ."  already exists and is not a link" cr
        true abort" refusing to replace it"
    then ;

\ One docs directory: <sub> under the package, <kind> in the manifest.
2variable (pk-sub)   2variable (pk-kind)
: (pk-plan-page) ( f-a f-u -- )             \ one *.md name from the listing
    2dup s" .md" (pk-ends?) 0= if  2drop exit  then
    2dup 3 - (pk-name?) 0= if
        (pk-who.) (pk-sub) 2@ type ." /" type
        cr true abort" a page name must be lowercase letters, digits and dashes (before .md)"
    then
    (pk-t0)  (pk-dir$) (sp-add) [char] / (sp-c) (pk-sub) 2@ (sp-add) [char] / (sp-c)
    2dup (sp-add)  (pk-t!)
    (pk-t$) (pk-file?) 0= if
        (pk-who.) ." skipping " (pk-t$) type ."  -- not a file" cr  2drop exit  then
    (pk-p0)  (pk-root$) (sp-add) [char] / (sp-c) (pk-sub) 2@ (sp-add) [char] / (sp-c)
    (pk-nm$) (sp-add)  s" ::" (sp-add)  (sp-add)  (pk-p!)
    (pk-claimable)
    (pk-kind) 2@ (pk-plan+) ;
: (pk-plan-docs) ( sub-a sub-u kind-a kind-u -- )
    (pk-kind) 2!  (pk-sub) 2!
    (pk-dir$) (pk-sub) 2@ path-join (pk-ls-md)
    ['] (pk-plan-page) (pk-ls-each) ;

: (pk-plan-build) ( -- )
    (pk-plan0)
    (pk-plan-pkg)
    (pk-cloned) @ if                        \ the clone, and where it came from
        (pk-p0)  (pk-dir$) (sp-add)  (pk-p!)
        (pk-t0)  (pk-c-repo$) (sp-add)  (pk-t!)
        s" clone" (pk-plan+)
    then
    \ lib/<name> -> <dir>/src
    (pk-t0)  (pk-dir$) (sp-add)  s" /src" (sp-add)  (pk-t!)
    (pk-t$) (pk-dir?) 0= (pk-fail) abort" the package has no src/ directory"
    (pk-p0)  (pk-root$) (sp-add)  s" /lib/" (sp-add)  (pk-nm$) (sp-add)  (pk-p!)
    (pk-claimable)  s" lib" (pk-plan+)
    \ the pages and the lessons
    s" docs/Packages"  s" page"   (pk-plan-docs)
    s" docs/Tutorials" s" lesson" (pk-plan-docs)
    \ bin/<name> -> <bindir>/<name>, only if the package ships one
    (pk-t0)  (pk-dir$) (sp-add)  s" /bin/" (sp-add)  (pk-nm$) (sp-add)  (pk-t!)
    (pk-t$) (pk-file?) if
        (pk-p0)  (pk-bin$) (sp-add) [char] / (sp-c) (pk-nm$) (sp-add)  (pk-p!)
        (pk-claimable)  s" command" (pk-plan+)
    then ;

\ Showing the plan. A page prints as what you will TYPE to reach it, since
\ that is what you want to know; a link and a command print as paths, since a
\ path is what they are.
: (pk-page-name) ( la lu -- a u )           \ <name>::<page>, from the link path
    (pk-line-path) (basename) 3 - ;
: (pk-print-line) ( la lu -- )
    2dup (pk-line-kind) 2dup s" package" compare 0= if  2drop 2drop exit  then
    ."   " 2dup type  nip 8 swap - 1 max spaces  ." -> "    ( la lu )
    2dup (pk-line-kind) s" page"   compare 0= if  ." help "     (pk-page-name) type cr exit  then
    2dup (pk-line-kind) s" lesson" compare 0= if  ." tutorial " (pk-page-name) type cr exit  then
    (pk-line-path) 2dup type
    (pk-link?) if  ."   (already there, adopting it)"  then  cr ;
: (pk-plan-print) ( -- )  ['] (pk-print-line) (pk-plan-each) ;

: (pk-ask) ( a u -- f )
    type ."  (y/n) "
    pkg-yes if  ." y" cr true exit  then
    \ chip with no terminal to ask: that is a no, said out loud and reported
    \ in the exit status. A pipe or a cron job does not get to say yes.
    (pk-chip) @ if  (tty?) 0= if
        cr ." chip: input is not a terminal, so that went unanswered; --yes answers yes" cr
        (pk-rc!)  false exit  then  then
    key dup emit cr  (lc) [char] y = ;

\ Applying it. The manifest goes FIRST: from then on every link, made or not
\ yet, is authorised -- so an install that dies halfway is undone by
\ pkg-remove, which treats a recorded link that is not there as already gone.
: (pk-apply-line) ( la lu -- )
    2dup (pk-line-kind) s" package" compare 0= if  2drop exit  then
    2dup (pk-line-kind) s" clone"   compare 0= if  2drop exit  then   \ made already
    2dup (pk-line-kind) s" kept"    compare 0= if  2drop exit  then   \ a tree, not a link
    2dup (pk-line-tgt) 2swap (pk-line-path) 2over 2over (pk-ln) 0= if
        (pk-who.) ." could not link " type ."  -> " type cr
        ." what was to be made is recorded; " (pk-rm.) ."  it, fix the cause, and try again" cr  abort
    then  2drop 2drop ;
: (pk-mkdirs) ( -- )
    (pk-p0) (pk-root$) (sp-add) s" /lib" (sp-add) (pk-p!)
    (pk-p$) (pk-dir?) 0= (pk-fresh) !
    (pk-p$) (pk-mkdir) 0= (pk-fail) abort" cannot create the package root"
    (pk-p0) (pk-root$) (sp-add) s" /docs/Packages" (sp-add) (pk-p!)
    (pk-p$) (pk-mkdir) drop
    (pk-p0) (pk-root$) (sp-add) s" /docs/Tutorials" (sp-add) (pk-p!)
    (pk-p$) (pk-mkdir) drop
    (pk-bin$) (pk-mkdir) drop ;
: (pk-plan-apply) ( -- )
    (pk-mkdirs)
    (pk-man-rewrite)
    ['] (pk-apply-line) (pk-plan-each) ;

\ --- package.info ----------------------------------------------------------
\ Read as data: Key: value lines, # comments. Only what is used is kept.
\ Deciding whether to install a package must never run its code.
\
\ Two readers share this. pkg-install is STRICT: a name, version or entry too
\ long for its buffer is a reason to stop. `packages` is not: it is reading a
\ checkout that was valid when it was installed and may have been edited
\ since, and one bad file must not take the whole listing down with it, so
\ there the same fields are cut to fit. Description and Homepage are only
\ ever shown, and are cut for both. A value of `-` means "none".
variable (pk-strict)  true (pk-strict) !
: (pk-keep) ( a u buf max var -- )  (pk-strict) @ if  (pk-!)  else  (pk-!cut)  then ;
: (pk-show) ( a u buf max var -- )
    {: buf max var :}
    2dup s" -" compare 0= if  2drop 0 var ! exit  then
    buf max var (pk-!cut) ;
: (pk-info-line) ( a u -- )
    (pk-ltrim) (pk-rtrim)  dup 0= if  2drop exit  then
    over c@ [char] # = if  2drop exit  then
    [char] : (pk-split)  (pk-ltrim) (pk-rtrim)  2swap (pk-rtrim)  ( va vu ka ku )
    2dup s" Package" (ci=) if  2drop (pk-nm)  64  (pk-nm#)  (pk-keep) exit  then
    2dup s" Version" (ci=) if  2drop (pk-ver) 64  (pk-ver#) (pk-keep) exit  then
    2dup s" Entry"   (ci=) if  2drop (pk-ent) 256 (pk-ent#) (pk-keep) exit  then
    2dup s" Description" (ci=) if  2drop (pk-desc) 256 (pk-desc#) (pk-show) exit  then
    2dup s" Homepage"    (ci=) if  2drop (pk-home) 256 (pk-home#) (pk-show) exit  then
    2drop 2drop ;
: (pk-info) ( -- n )                        \ 0 read, 1 cannot open, 2 cannot read
    0 (pk-nm#) !  0 (pk-ver#) !  0 (pk-ent#) !  0 (pk-desc#) !  0 (pk-home#) !
    (pk-dir$) s" package.info" path-join r/o open-file if  drop 1 exit  then
    begin                                   ( fid )
        (pk-line) 2047 2 pick read-line if  2drop close-file drop  2 exit  then
    while  (pk-line) swap (pk-info-line)  repeat
    drop close-file drop  0 ;
: (pk-read-info) ( -- )                    \ install's reader: strict, whatever came before
    true (pk-strict) !  (pk-info)
    dup 1 = (pk-fail) abort" no package.info there -- is that a package?"
    2 = (pk-fail) abort" cannot read package.info" ;

\ --- sources ---------------------------------------------------------------
\ <root>/sources is the list: one `<name> TAB <address>` line per source.
\ <root>/index/<name>/ is that source's repository, cloned, and the file
\ `packages` inside it is what the source offers:
\
\   Package:     greeting
\   Description: say hello -- a worked example of a BasicForth package
\   Version:     0.1
\   Repo:        https://github.com/bblodget/basicforth-greeting
\   Commit:      3a490f5c... (all 40 digits)
\
\ A block per package; a `Package:` line starts the next one. The list is a
\ file anyone can edit and the manifest is somebody else's, so both are
\ checked as they are read, and a line or entry that fails is passed over.
: (pk-slurp) ( path-a path-u buf max -- u rc )  \ rc 0 whole, 1 cannot open, 2 too large
    {: buf max | fid :}
    r/o open-file if  drop 0 1 exit  then  to fid
    buf max fid read-file  fid close-file drop      ( u ior )
    if  drop 0 2 exit  then
    dup max = if  drop 0 2 exit  then  0 ;
: (pk-srcs-load) ( -- )
    (pk-root$) s" sources" path-join (pk-srcs) (pk-srcmax) (pk-slurp)
    2 = abort" pkg: the source list is too large to read"
    (pk-srcs#) ! ;
: (pk-src-line?) ( la lu -- f )
    2dup (pk-line-name) (pk-name?) >r  1 (pk-field) (pk-url?)  r> and ;
: (pk-srcs-each) ( xt -- )                  \ xt ( la lu -- ), each valid line
    {: xt :}
    (pk-srcs) (pk-srcs#) @
    begin  dup  while
        10 (pk-split) 2swap
        2dup (pk-src-line?) if  xt execute  else  2drop  then
    repeat  2drop ;
2variable (pk-swant)   2variable (pk-su)   variable (pk-su?)
: (pk-src-url-line) ( la lu -- )
    2dup (pk-line-name) (pk-swant) 2@ compare 0= if
        1 (pk-field) (pk-su) 2!  true (pk-su?) !
    else  2drop  then ;
: (pk-src-url) ( name-a name-u -- url-a url-u true | false )
    (pk-swant) 2!  false (pk-su?) !  ['] (pk-src-url-line) (pk-srcs-each)
    (pk-su?) @ if  (pk-su) 2@ true  else  false  then ;

: (pk-cat-load) ( src-a src-u -- f )        \ that source's manifest -> (pk-cat)
    (pk-indexdir) s" packages" path-join (pk-cat) (pk-catmax) (pk-slurp)
    swap (pk-cat#) !  0= ;
variable (pk-c-open)                        \ an entry is being gathered
variable (pk-c-xt)                          \ what to do with each good one
variable (pk-c-bad)                         \ entries passed over
variable (pk-c-stop)                        \ set by the xt: keep this entry, read no more
: (pk-c0) ( -- )
    0 (pk-c-nm#) !  0 (pk-c-desc#) !  0 (pk-c-ver#) !  0 (pk-c-repo#) !  0 (pk-c-sha#) ! ;
: (pk-c-ok?) ( -- f )
    (pk-c-nm$) (pk-name?)  (pk-c-repo$) (pk-url?) and  (pk-c-sha$) (pk-sha?) and ;
: (pk-c-emit) ( -- )
    (pk-c-open) @ 0= if  exit  then  false (pk-c-open) !
    (pk-c-ok?) if  (pk-c-xt) @ execute  else  1 (pk-c-bad) +!  then ;
: (pk-c-line) ( la lu -- )
    (pk-c-stop) @ if  2drop exit  then
    (pk-ltrim) (pk-rtrim)  dup 0= if  2drop exit  then
    over c@ [char] # = if  2drop exit  then
    [char] : (pk-split)  (pk-ltrim) (pk-rtrim)  2swap (pk-rtrim)  ( va vu ka ku )
    2dup s" Package" (ci=) if
        2drop  (pk-c-emit)  (pk-c-stop) @ if  2drop exit  then
        (pk-c0)  true (pk-c-open) !  (pk-c-nm) 64 (pk-c-nm#) (pk-!cut) exit  then
    (pk-c-open) @ 0= if  2drop 2drop exit  then
    2dup s" Description" (ci=) if  2drop (pk-c-desc) 256 (pk-c-desc#) (pk-show)  exit  then
    2dup s" Version"     (ci=) if  2drop (pk-c-ver)  64  (pk-c-ver#)  (pk-!cut)  exit  then
    2dup s" Repo"        (ci=) if  2drop (pk-c-repo) 512 (pk-c-repo#) (pk-!cut)  exit  then
    2dup s" Commit"      (ci=) if  2drop (pk-c-sha)  64  (pk-c-sha#)  (pk-!cut)  exit  then
    2drop 2drop ;
: (pk-cat-each) ( xt -- )                   \ xt ( -- ), the entry in the c- buffers
    (pk-c-xt) !  false (pk-c-open) !  false (pk-c-stop) !  0 (pk-c-bad) !
    (pk-cat) (pk-cat#) @ ['] (pk-c-line) (pk-lines-each)
    (pk-c-stop) @ 0= if  (pk-c-emit)  then ;
variable (pk-n)
variable (pk-w)                             \ the widest name in a listing
: (pk-n+) ( -- )  1 (pk-n) +! ;
: (pk-cat-count) ( -- n )  0 (pk-n) !  ['] (pk-n+) (pk-cat-each)  (pk-n) @ ;
\ Finding (pk-arg$) in the loaded manifest. On a match the walk stops, so the
\ entry is still in the c- buffers afterwards.
variable (pk-c-hit)
: (pk-cat-match) ( -- )
    (pk-c-nm$) (pk-arg$) compare 0= if  true (pk-c-stop) !  true (pk-c-hit) !  then ;
: (pk-cat-find) ( -- f )
    false (pk-c-hit) !  ['] (pk-cat-match) (pk-cat-each)  (pk-c-hit) @ ;
\ Which sources offer (pk-arg$)? Their names go to (pk-offers), the last one
\ to (pk-from$). With exactly one, (pk-offer-load) brings its entry back.
variable (pk-offer-n)
: (pk-offer-src) ( la lu -- )
    (pk-line-name)  2dup (pk-cat-load) 0= if  2drop exit  then
    (pk-cat-find) 0= if  2drop exit  then
    1 (pk-offer-n) +!
    2dup (pk-from) 64 (pk-from#) (pk-!cut)
    (pk-offers#) @ over + 2 + 512 > if  2drop exit  then
    (pk-offers#) @ if  bl (pk-offers) (pk-offers#) @ + c!  1 (pk-offers#) +!  then
    (pk-offers) (pk-offers#) @ +  swap dup (pk-offers#) +!  cmove ;
: (pk-offer-scan) ( -- n )
    0 (pk-offers#) !  0 (pk-offer-n) !
    ['] (pk-offer-src) (pk-srcs-each)  (pk-offer-n) @ ;
: (pk-offer-load) ( -- )  (pk-from$) (pk-cat-load) drop  (pk-cat-find) drop ;

\ --- the verbs -------------------------------------------------------------
\ `~` is the shell's, and every path here is quoted so the shell never sees
\ it. Expand the one spelling people type -- a leading ~/ -- ourselves.
: (pk-untilde) ( a u -- a u )               \ result in (pk-t$) if expanded
    dup 0= if  exit  then
    over c@ [char] ~ <> if  exit  then
    dup 1 > if  over 1+ c@ [char] / <> if  exit  then  then
    (home-dir) dup 0= if  2drop exit  then
    dup 480 > if  2drop exit  then
    (pk-t0) (sp-add)  1 /string (sp-add)  (pk-t!)  (pk-t$) ;
\ The name you would type: <name>/<entry under src/>, which is how lib/<name>
\ presents it. Short enough for deps' queue, where a canonical path may not be.
: (pk-req-name) ( -- a u )
    (pk-p0)  (pk-nm$) (sp-add) [char] / (sp-c)  (pk-ent$) 4 /string (sp-add)  (pk-p!)
    (pk-p$) ;
: (pk-col) ( n -- )  36 swap - 1 max spaces ;
: (pk-hints) ( -- )
    ."   require " (pk-req-name) 2dup type  nip 8 + (pk-col)
    (pk-chip) @ if  ." to use it in basicforth"  else  ." to use it here"  then  cr
    (pk-t0)  (pk-dir$) (sp-add)  s" /bin/" (sp-add)  (pk-nm$) (sp-add)  (pk-t!)
    (pk-t$) (pk-file?) if
        ."   " (pk-nm$) type  (pk-nm#) @ (pk-col) ." to run it from a shell" cr  then
    \ A root made just now is not on this process's search paths. In the REPL
    \ that needs saying; chip is about to exit, and the next start has it.
    (pk-fresh) @ if
        (pk-chip) @ 0= if
            ." (the package root was just created; it joins the search paths at"
            ."  startup, so restart basicforth before either)" cr  then
    else  (pk-req-name) deps-path  then ;

\ pkg-remove checks every recorded entry BEFORE deleting any, so a manifest
\ that has drifted from the disk stops the whole operation with the entry
\ named, and nothing is half-removed.
variable (pk-gone)                          \ entries no longer on disk
: (pk-kind-dir) ( kind-a kind-u -- )        \ where install puts that kind -> (pk-t$)
    (pk-t0)
    2dup s" command" compare 0= if  2drop (pk-bin$) (sp-add) (pk-t!) exit  then
    (pk-root$) (sp-add) [char] / (sp-c)
    2dup s" lib"    compare 0= if  2drop s" lib"            (sp-add) (pk-t!) exit  then
    2dup s" page"   compare 0= if  2drop s" docs/Packages"  (sp-add) (pk-t!) exit  then
         s" lesson" compare 0= if        s" docs/Tutorials" (sp-add) (pk-t!) exit  then
    true abort" pkg: the manifest names a kind of entry this version does not know" ;
: (pk-last-ok?) ( la lu -- f )              \ the link's last component has the right shape
    2dup (pk-line-kind) s" page" compare 0=
    >r 2dup (pk-line-kind) s" lesson" compare 0= r> or if
        (pk-line-path) (basename)
        2dup (pk-nm$) (pk-starts?) 0= if  2drop false exit  then
        (pk-nm#) @ /string
        2dup s" ::" (pk-starts?) 0= if  2drop false exit  then
        2 /string
        2dup s" .md" (pk-ends?) 0= if  2drop false exit  then
        3 - (pk-name?) exit
    then
    (pk-line-path) (basename) (pk-nm$) compare 0= ;
\ A clone is ours when its last component is a commit id and it stands in
\ <root>/packages/<name>/ (see "trees we own").
: (pk-clone-ours?) ( la lu -- f )
    (pk-line-path)  2dup (basename) (pk-sha?) 0= if  2drop false exit  then
    (pk-nm$) (pk-sub-pkg) (pk-in-root?) ;
: (pk-verify-clone) ( la lu -- )
    2dup (pk-line-path) (pk-there?) 0= if  1 (pk-gone) +!  2drop exit  then
    2dup (pk-clone-ours?) if  2drop exit  then
    (pk-who.) (pk-line-path) type ."  is not a clone install would have made" cr
    true abort" refusing -- the manifest does not match the disk" ;
\ Where a recorded link may point: where the record says -- or into the
\ package's own kept clone. An upgrade replaces the record whole and THEN
\ repoints the links, so one interrupted between the two leaves links that
\ still lead into the clone it was moving from. That clone is in the record,
\ as kept, and is checked like any other; a link into it is still ours, and
\ accepting it is what lets rollback or pkg-remove clear the interruption up.
: (pk-tgt-ok?) ( la lu ta tu -- f )         \ ta tu: what the link says
    {: la lu ta tu | ku :}
    ta tu la lu (pk-line-tgt) compare 0= if  true exit  then
    (pk-vkept) 2@ nip to ku
    ku 0= if  false exit  then
    tu ku > 0= if  false exit  then
    ta ku (pk-vkept) 2@ compare if  false exit  then
    ta ku + c@ [char] / = ;
: (pk-verify-line) ( la lu -- )
    2dup (pk-line-kind) s" package" compare 0= if  2drop exit  then
    2dup (pk-line-kind) s" clone"   compare 0= if  (pk-verify-clone) exit  then
    2dup (pk-line-kind) s" kept"    compare 0= if  (pk-verify-clone) exit  then
    2dup (pk-line-path) (pk-there?) 0= if  1 (pk-gone) +!  2drop exit  then
    \ shape: the parent, resolved, must be the directory install uses for
    \ this kind, also resolved; and the last component must be the name
    2dup (pk-line-kind) (pk-kind-dir)
    (pk-t$) (pk-canon) 0= abort" pkg: cannot resolve a package directory"
    (pk-p) (pk-pmax) 2* (pk-p#) (pk-!)
    2dup (pk-line-path) (pk-parent) (pk-canon) 0= abort" pkg: cannot resolve a link's directory"
    (pk-p$) compare if
        (pk-who.) 2dup (pk-line-path) type ."  is not in the directory install uses" cr
        true abort" refusing -- the manifest does not match the disk"  then
    2dup (pk-last-ok?) 0= if
        (pk-who.) 2dup (pk-line-path) type ."  is not a name install would have made" cr
        true abort" refusing -- the manifest does not match the disk"  then
    \ identity: a symlink, pointing where the record says
    2dup (pk-line-path) (pk-link?) 0= if
        (pk-who.) 2dup (pk-line-path) type ."  is not a symlink" cr
        true abort" refusing -- something else is standing where a link was recorded"  then
    2dup 2dup (pk-line-path) (pk-readlink) 0= abort" pkg: cannot read a recorded link"
    (pk-tgt-ok?) 0= if
        (pk-who.) 2dup (pk-line-path) type ."  no longer points where it did" cr
        true abort" refusing -- the manifest does not match the disk"  then
    2drop ;
: (pk-remove-print) ( la lu -- )
    2dup (pk-line-kind) s" package" compare 0= if  2drop exit  then
    2dup (pk-link-line?) if  ."   unlink   "  else  ."   delete   "  then
    (pk-line-path) 2dup type (pk-there?) 0= if  ."   (already gone)" then  cr ;
: (pk-remove-clone) ( la lu -- )            \ the one recursive delete; checked again here
    2dup (pk-pkg-line?) if  2drop exit  then
    2dup (pk-link-line?) if  2drop exit  then   \ a clone, or a kept one
    (pk-line-path)  2dup (pk-nm$) (pk-sub-pkg) (pk-rm-tree)
    (pk-parent)  (cmd0) s" rmdir -- " (cmd+) (cmd+q) s"  2>/dev/null" (cmd+)  (cmd-run) drop ;
: (pk-remove-line) ( la lu -- )
    2dup (pk-line-kind) s" package" compare 0= if  2drop exit  then
    2dup (pk-link-line?) 0= if  2drop exit  then                     \ (pk-remove-clone)'s
    (pk-line-path) 2dup (pk-there?) 0= if  2drop exit  then
    2dup (pk-rm) 0= if  (pk-who.) ." could not remove " type cr abort  then  2drop ;
: (pk-vkept-line) ( la lu -- )
    2dup (pk-line-kind) s" kept" compare 0= if  (pk-line-path) (pk-vkept) 2!  else  2drop  then ;
\ Gather this package's lines into the plan buffer, so they can be checked,
\ shown and applied from one place -- and so the manifest is not being read
\ while the shell words below overwrite the line buffer.
: (pk-gather-line) ( la lu -- )
    2dup (pk-line-name) (pk-nm$) compare if  2drop exit  then
    dup 1+ (pk-plan-room)
    (pk-plan-begin)  (sp-add)  10 (sp-c)  (pk-plan-end) ;

\ --- refreshing an installed package ---------------------------------------
\ pkg-install on a package already installed, from the same checkout, brings
\ its links up to date. src/ is one link to a directory, so whatever changes
\ under it is live already; pages, lessons and the command are linked a file
\ at a time, and one the checkout has gained or lost since is what this
\ catches. The record and the new plan are compared line for line: a line
\ only in the plan is a link to make, a line only in the record is one to
\ take away -- after the same checks pkg-remove makes, and before the
\ manifest is rewritten, so an interruption leaves nothing unrecorded.
: (pk-old<man) ( -- )                       \ this package's recorded lines -> (pk-old)
    (pk-plan0)  ['] (pk-gather-line) (pk-man-each)
    (pk-plan) (pk-old) (pk-plan#) @ cmove  (pk-plan#) @ (pk-old#) ! ;
2variable (pk-want)   variable (pk-hit)
: (pk-same-line) ( la lu -- )  (pk-want) 2@ compare 0= if  true (pk-hit) !  then ;
: (pk-in-old?)  ( la lu -- f )
    (pk-want) 2!  false (pk-hit) !  ['] (pk-same-line) (pk-old-each)   (pk-hit) @ ;
: (pk-in-plan?) ( la lu -- f )
    (pk-want) 2!  false (pk-hit) !  ['] (pk-same-line) (pk-plan-each)  (pk-hit) @ ;
2variable (pk-odir)                         \ the checkout the record names
2variable (pk-osrc)                         \ and where it says that came from
: (pk-odir-line) ( la lu -- )
    2dup (pk-pkg-line?) if
        2dup (pk-line-tgt) (pk-osrc) 2!  (pk-line-path) (pk-odir) 2!
    else  2drop  then ;
: (pk-old-origin) ( -- )                    \ (pk-nm$)'s record -> (pk-old), (pk-odir), (pk-osrc)
    (pk-old<man)
    0 0 (pk-odir) 2!  s" local" (pk-osrc) 2!  ['] (pk-odir-line) (pk-old-each) ;
: (pk-shadow-note) ( -- )
    (pk-shadow#) @ 0= if  exit  then
    ."   (the local directory here, not the " (pk-arg$) type
    ."  that source " (pk-shadow) (pk-shadow#) @ type ."  offers)" cr ;
\ A planned link is NEW when the record lacks it -- or has it, and the link
\ is gone from the disk, so a refresh also puts back one deleted by hand.
: (pk-new?) ( la lu -- f )
    2dup (pk-pkg-line?) if  2drop false exit  then
    2dup (pk-in-old?) 0= if  2drop true exit  then
    (pk-line-path) (pk-there?) 0= ;
\ A recorded line is STALE when the plan no longer has it. For a link that
\ means the checkout dropped the file; for the package line, that the
\ version changed.
: (pk-stale?) ( la lu -- f )  (pk-in-plan?) 0= ;
variable (pk-chg)
: (pk-count-new) ( la lu -- )  (pk-new?)   if  1 (pk-chg) +!  then ;
: (pk-count-old) ( la lu -- )  (pk-stale?) if  1 (pk-chg) +!  then ;
: (pk-verify-old) ( la lu -- )
    2dup (pk-stale?) if  (pk-verify-line)  else  2drop  then ;
: (pk-show-new) ( la lu -- )
    2dup (pk-new?) if  (pk-print-line)  else  2drop  then ;
: (pk-show-old) ( la lu -- )
    2dup (pk-stale?) 0= if  2drop exit  then
    2dup (pk-pkg-line?) if
        ."   version  " 4 (pk-field) (pk-type) ."  -> " (pk-ver$) (pk-type) cr exit  then
    (pk-remove-print) ;
: (pk-drop-old) ( la lu -- )
    2dup (pk-stale?) if  (pk-remove-line)  else  2drop  then ;
: (pk-refresh) ( -- )
    (pk-old-origin)
    (pk-osrc) 2@ s" local" compare if       \ a clone is not a checkout to refresh from
        (pk-who.) (pk-nm$) type ."  is already installed, from source "
        (pk-osrc) 2@ (pk-type) cr
        (pk-rm.) ."  it first" cr  abort  then
    (pk-odir) 2@ (pk-dir$) compare if
        (pk-who.) (pk-nm$) type ."  is already installed, from "
        (pk-odir) 2@ (pk-type) cr
        (pk-rm.) ."  it first" cr  abort  then
    (pk-plan-build)
    0 (pk-chg) !  ['] (pk-count-new) (pk-plan-each)  ['] (pk-count-old) (pk-old-each)
    (pk-chg) @ 0= if
        (pk-nm$) type ."  is already installed; nothing to change." cr exit  then
    0 (pk-gone) !  ['] (pk-verify-old) (pk-old-each)
    ." Refreshing " (pk-nm$) type ."  from " (pk-dir$) type ." :" cr
    (pk-shadow-note)
    ['] (pk-show-new) (pk-plan-each)  ['] (pk-show-old) (pk-old-each)
    s" Refresh?" (pk-ask) 0= if  ." Nothing done." cr exit  then
    ['] (pk-drop-old) (pk-old-each)         \ unlink first: a recorded link that
    (pk-plan-apply)                         \ is gone is harmless, the reverse is not
    (pk-nm$) type ."  refreshed." cr ;

: (pk-check-info) ( -- )
    (pk-nm$) (pk-name?) 0= (pk-fail) abort" package.info needs a Package: name of lowercase letters, digits and dashes"
    (pk-ent#) @ 0= (pk-fail) abort" package.info has no Entry: line"
    (pk-ent$) s" src/" (pk-starts?) 0= (pk-fail) abort" Entry: must be a file under src/"
    (pk-dir$) (pk-ent$) path-join (pk-file?) 0= (pk-fail) abort" the Entry: file is not there" ;
: (pk-install-path) ( a u -- )              \ from a checkout on this machine
    s" local" (pk-from) 64 (pk-from#) (pk-!)  false (pk-cloned) !
    (pk-untilde)
    2dup (pk-canon) 0= if  (pk-who.) ." no such directory: " type cr abort  then
    (pk-dir) (pk-pmax) (pk-dir#) (pk-!)  2drop
    (pk-dir$) (pk-dir?) 0= (pk-fail) abort" that is not a directory"
    (pk-read-info)  (pk-check-info)
    (pk-installed?) if  (pk-refresh) exit  then
    (pk-plan-build)
    ." Installing " (pk-nm$) type ."  from " (pk-dir$) type ." :" cr
    (pk-shadow-note)
    (pk-plan-print)
    s" Install?" (pk-ask) 0= if  ." Nothing done." cr exit  then
    (pk-plan-apply)
    (pk-nm$) type ."  installed." cr
    (pk-hints) ;

\ --- installing by name ----------------------------------------------------
\ The package is fetched BEFORE the plan is shown, because the plan is read
\ off the tree: which pages, which lessons, whether there is a command. The
\ fetch writes only inside <root>/packages/<name>/, runs nothing and links
\ nothing; saying no, or any refusal after it, takes the clone away again.
\ What makes a fetched tree trustworthy is the commit id: the clone is checked
\ to be AT the commit the source pinned before anything reads it.
: (pk-clonedir) ( -- a u )                  \ <root>/packages/<name>/<commit>, in (pk-q)
    (pk-q0)  (pk-root$) (sp-add)  s" /packages/" (sp-add)  (pk-arg$) (sp-add)
    [char] / (sp-c)  (pk-c-sha$) (sp-add)  (pk-q!)  (pk-q$) ;
: (pk-unclone) ( -- )  (pk-arg$) (pk-pkgdir) s" packages" (pk-rm-tree) ;
: (pk-src-prepare) ( -- )                   \ the clone is in place: read it, plan from it
    (pk-read-info)
    (pk-nm$) (pk-arg$) compare if
        (pk-who.) ." at that commit the repository calls itself "
        (pk-nm$) (pk-type) ." , not " (pk-arg$) type cr
        true abort" refusing -- the source and the package disagree"  then
    (pk-check-info)
    (pk-plan-build) ;
: (pk-install-name) ( -- )                  \ (pk-arg$), offered by (pk-from$) alone
    (pk-arg$) (pk-nm) 64 (pk-nm#) (pk-!)
    (pk-installed?) if
        (pk-old-origin)
        (pk-who.) (pk-nm$) type ."  is already installed, from "
        (pk-osrc) 2@ s" local" compare if
            ." source " (pk-osrc) 2@ (pk-type) cr
            s" upgrade" (pk-verb.) ."  moves it to a newer commit; " (pk-rm.) ."  takes it out" cr  abort  then
        (pk-odir) 2@ (pk-type) cr
        (pk-in.) ."  that directory to refresh it, or " (pk-rm.) ."  it first" cr  abort  then
    (pk-offer-load)  true (pk-cloned) !
    ." From " (pk-from$) type ." , pinned at " (pk-c-sha$) 8 min type ." ." cr
    (pk-root$) s" packages" path-join (pk-mkdir) 0= (pk-fail) abort" cannot create the package root"
    (pk-unclone)
    (pk-arg$) (pk-pkgdir) (pk-mkdir) 0= (pk-fail) abort" cannot create the package's directory"
    ." Fetching " (pk-c-repo$) (pk-type) ."  ..." cr
    (pk-c-repo$) (pk-clonedir) (pk-c-sha$) (pk-git-at) 0= if
        (pk-unclone)
        (pk-who.) ." could not fetch " (pk-c-repo$) (pk-type) ."  at " (pk-c-sha$) type cr
        abort  then
    (pk-clonedir) (pk-git-head) 0= if  0 0  then  (pk-c-sha$) compare if
        (pk-unclone)  (pk-who.) true abort" the clone is not at the pinned commit"  then
    (pk-clonedir) (pk-canon) 0= if
        (pk-unclone)  (pk-who.) true abort" the package root's path is too long"  then
    (pk-dir) (pk-pmax) (pk-dir#) (pk-!)
    ['] (pk-src-prepare) catch ?dup if  (pk-unclone)  throw  then
    ." Installing " (pk-nm$) type ." :" cr
    (pk-plan-print)
    s" Install?" (pk-ask) 0= if  (pk-unclone)  ." Nothing done." cr exit  then
    (pk-plan-apply)
    (pk-nm$) type ."  installed." cr
    (pk-hints) ;

\ ONE WORD, A PATH OR A NAME. Anything with a `/` in it, or that is not shaped
\ like a package name, is a path. A bare name is a path too when a package
\ directory of that name is right here -- the checkout you are sitting next to
\ is the one you mean -- and the plan then says which source it is hiding.
\ Otherwise it is looked up in the sources.
: (pk-local-pkg?) ( a u -- f )  s" package.info" path-join (pk-file?) ;
: (pk-install) ( a u -- )
    (pk-begin)  s" pkg-install" (pk-who) 2!  0 (pk-shadow#) !
    2dup (pk-name?) 0= if  (pk-install-path) exit  then
    2dup (pk-arg) 64 (pk-arg#) (pk-!)
    (pk-srcs-load)
    2dup (pk-local-pkg?) if
        (pk-offer-scan) if  (pk-from$) (pk-shadow) 64 (pk-shadow#) (pk-!cut)  then
        (pk-install-path) exit  then
    (pk-offer-scan)                         ( a u n )
    dup 1 > if
        drop 2drop
        (pk-who.) (pk-arg$) type ."  is offered by more than one source: "
        (pk-offers) (pk-offers#) @ type cr
        true abort" choosing between sources is not built yet"  then
    if  2drop (pk-install-name) exit  then
    2dup (pk-there?) if  (pk-install-path) exit  then
    2drop
    (pk-who.) ." there is no directory " (pk-arg$) type
    ."  here, and no source offers a package by that name" cr  abort ;
: pkg-install ( "path-or-name" -- )
    parse-word dup 0= if  2drop ." usage: pkg-install <path-to-package>, or <name> from a source" cr exit  then
    (pk-install) ;

: (pk-remove) ( a u -- )
    (pk-begin)  s" pkg-remove" (pk-who) 2!
    2dup (pk-name?) 0= if  (pk-who.) ." not a package name: " (pk-type) cr abort  then
    (pk-nm) 64 (pk-nm#) (pk-!)
    (pk-installed?) 0= if
        (pk-who.) (pk-nm$) type ."  is not installed (nothing recorded in "
        (pk-man$) type ." )" cr  (pk-rc!) exit  then
    (pk-plan0)  ['] (pk-gather-line) (pk-man-each)
    0 (pk-gone) !  ['] (pk-vkept-line) (pk-plan-each)
    ['] (pk-verify-line) (pk-plan-each)
    ." Removing " (pk-nm$) type ." :" cr
    ['] (pk-remove-print) (pk-plan-each)
    s" Remove?" (pk-ask) 0= if  ." Nothing done." cr exit  then
    ['] (pk-remove-line) (pk-plan-each)
    ['] (pk-remove-clone) (pk-plan-each)    \ links first, then the tree they led into
    (pk-plan0)  (pk-man-rewrite)
    (pk-nm$) type ."  removed." cr ;
: pkg-remove ( "name" -- )
    parse-word dup 0= if  2drop ." usage: pkg-remove <name>" cr exit  then
    (pk-remove) ;

\ --- add-source, sources ---------------------------------------------------
\ Adding a source is the trust decision, so it is the one that asks. The
\ repository is cloned to <name>.new and only swapped into place once it has
\ proved to be a source, so a failed refetch leaves the manifest that was
\ there. `.` cannot appear in a source name, so <name>.new is nobody's name.
: (pk-newdir) ( -- a u )                    \ <root>/index/<name>.new, in (pk-q)
    (pk-q0)  (pk-root$) (sp-add)  s" /index/" (sp-add)  (pk-s-nm$) (sp-add)
    s" .new" (sp-add)  (pk-q!)  (pk-q$) ;
: (pk-fetch-src) ( -- )                     \ (pk-s-nm$) from (pk-s-url$)
    (pk-root$) s" index" path-join (pk-mkdir) 0= (pk-fail) abort" cannot create the package root"
    (pk-newdir) s" index" (pk-rm-tree)
    (pk-s-url$) (pk-newdir) (pk-git-src) 0= if
        (pk-newdir) s" index" (pk-rm-tree)
        (pk-who.) ." could not fetch " (pk-s-url$) (pk-type) cr  abort  then
    (pk-newdir) s" packages" path-join (pk-file?) 0= if
        (pk-newdir) s" index" (pk-rm-tree)
        (pk-who.) true abort" that repository has no `packages` file -- is it a source?"  then
    (pk-s-nm$) (pk-indexdir) s" index" (pk-rm-tree)
    (cmd0) s" mv -- " (cmd+)  (pk-newdir) (cmd+q)  bl (cmd+c)  (pk-s-nm$) (pk-indexdir) (cmd+q)
    (pk-ok?) 0= (pk-fail) abort" could not put the fetched manifest in place" ;
create (pk-tab) 9 c,
: (pk-srcs-add) ( -- )                      \ the list, plus this source; whole or not at all
    (pk-p0)  (pk-root$) (sp-add)  s" /sources.tmp" (sp-add)  (pk-p!)
    (pk-t0)  (pk-root$) (sp-add)  s" /sources" (sp-add)  (pk-t!)
    (pk-p$) w/o create-file (pk-fail) abort" cannot write the source list"  (pk-wfid) !
    (pk-srcs) (pk-srcs#) @ (pk-wfid) @ write-file (pk-fail) abort" cannot write the source list"
    (pk-srcs#) @ if  (pk-srcs) (pk-srcs#) @ + 1- c@ 10 <> if
        s" " (pk-wfid) @ write-line drop  then  then
    (pk-s-nm$) (pk-wfid) @ write-file drop  (pk-tab) 1 (pk-wfid) @ write-file drop
    (pk-s-url$) (pk-wfid) @ write-line (pk-fail) abort" cannot write the source list"
    (pk-wfid) @ close-file drop
    (pk-p$) (pk-t$) rename-file (pk-fail) abort" cannot replace the source list" ;
: (pk-src-report) ( -- )                    \ "<name>: 12 packages."
    (pk-s-nm$) (pk-cat-load) drop  (pk-cat-count)
    (pk-s-nm$) type ." : " dup .  1 = if  ." package."  else  ." packages."  then  cr
    (pk-c-bad) @ ?dup if
        ."   (" . ." more passed over: a name, address or commit id this does not accept)" cr  then ;
: (pk-add-source) ( name-a name-u addr-a addr-u -- )
    (pk-begin)  s" add-source" (pk-who) 2!
    2dup (pk-url?) 0= if
        (pk-who.) ." not an address this accepts: " (pk-type) cr  2drop
        ."   (https://, ssh://, git@host:path, or an absolute path)" cr  abort  then
    (pk-s-url) 512 (pk-s-url#) (pk-!)
    2dup (pk-name?) 0= if  (pk-who.) ." not a source name: " (pk-type) cr abort  then
    2dup s" local" compare 0= (pk-fail) abort" `local` already means this machine; pick another name"
    (pk-s-nm) 64 (pk-s-nm#) (pk-!)
    (pk-srcs-load)
    (pk-s-nm$) (pk-src-url) if              ( url-a url-u )
        (pk-s-url$) compare if
            (pk-who.) (pk-s-nm$) type ."  is already a source, at another address" cr
            s" remove-source" (pk-verb.) ."  it first, then add it at the new address" cr  abort  then
        ." Refetching " (pk-s-nm$) type ." ..." cr
        (pk-fetch-src)
    else
        ." Adding a source is a decision to trust it. Packages from here run with" cr
        ." your permissions, and a source can change what it offers at any time." cr
        ." Add " (pk-s-nm$) type  s" ?" (pk-ask) 0= if  ." Nothing done." cr exit  then
        (pk-fetch-src)  (pk-srcs-add)
    then
    (pk-src-report) ;
: add-source ( "name" "address" -- )
    parse-word parse-word                   ( na nu ua uu )
    dup 0= if  2drop 2drop ." usage: add-source <name> <address>" cr exit  then
    (pk-add-source) ;

: (pk-n-line) ( la lu -- )  2drop (pk-n+) ;
: (pk-src-w) ( la lu -- )  (pk-line-name) nip  (pk-w) @ max  (pk-w) ! ;
: (pk-src-print) ( la lu -- )
    ."   " 2dup (pk-line-name) dup >r type  (pk-w) @ r> - 2 + spaces
    1 (pk-field) (pk-type) cr ;
: sources ( -- )
    (pk-begin)  (pk-srcs-load)
    0 (pk-n) !  ['] (pk-n-line) (pk-srcs-each)
    (pk-n) @ 0= if  ." No sources.  " s" add-source" (pk-verb.) ."  <name> <address> adds one." cr exit  then
    0 (pk-w) !  ['] (pk-src-w) (pk-srcs-each)
    ['] (pk-src-print) (pk-srcs-each) ;

\ --- packages --------------------------------------------------------------
\ What is installed, and what the sources offer. Which packages are installed
\ comes from the manifest. For a local install the description, version and
\ homepage come from the package's own package.info at the moment of asking:
\ the checkout is the installed copy, so that file is the truth. For what a
\ source offers they come from the source's manifest, since nothing of the
\ package is on this machine until it is installed.

variable (pk-info-rc)                       \ what (pk-info) answered for this package
: (pk-gather-pkg) ( la lu -- )              \ the package lines, and only those
    2dup (pk-line-kind) s" package" compare if  2drop exit  then
    dup 1+ (pk-plan-room)
    (pk-plan-begin)  (sp-add)  10 (sp-c)  (pk-plan-end) ;
\ A package line -> (pk-dir$), its package.info read, and (pk-nm$). The name
\ is set LAST and from the manifest: package.info has a Package: line too,
\ and the name something was installed under is the one that removes it.
: (pk-line>pkg) ( la lu -- )
    2dup (pk-line-path) (pk-dir) (pk-pmax) (pk-dir#) (pk-!cut)
    false (pk-strict) !  (pk-info) (pk-info-rc) !  true (pk-strict) !
    (pk-line-name) (pk-nm) 64 (pk-nm#) (pk-!cut) ;
: (pk-no-info) ( -- )  ." (no package.info in " (pk-dir$) (pk-type) ." )" ;

\ The listing is walked twice over the same rows: once to find the widest
\ name, once to print. The installed package lines sit in the plan buffer
\ throughout. Groups: `local` (checkouts on this machine), then each source
\ with everything it offers, then anything installed from a source that no
\ longer offers it -- so nothing installed can drop out of the list.
variable (pk-pass)                          \ 0 measuring, 1 printing
: (pk-row-name) ( a u -- )
    (pk-pass) @ 0= if  nip (pk-w) @ max (pk-w) ! exit  then
    ."   " 2dup (pk-type)  nip (pk-w) @ swap - 0 max 2 + spaces ;
: (pk-heading) ( a u -- )  (pk-pass) @ if  (pk-type) ." :" cr  else  2drop  then ;
: (pk-row-inst) ( la lu -- )                \ an installed package, from its manifest line
    2dup (pk-line-name) (pk-row-name)
    (pk-pass) @ 0= if  2drop exit  then
    (pk-line>pkg)  ." installed  "
    (pk-info-rc) @ if  (pk-no-info)  else  (pk-desc$) (pk-type)  then  cr ;
: (pk-local-line?) ( la lu -- f )  (pk-line-tgt) s" local" compare 0= ;
: (pk-count-local) ( la lu -- )  (pk-local-line?) if  (pk-n+)  then ;
: (pk-row-local) ( la lu -- )  2dup (pk-local-line?) if  (pk-row-inst)  else  2drop  then ;
\ An offered package is `installed` when the manifest has it from this source
\ at the commit the source pins, and `outdated` when the commit differs.
variable (pk-st)
: (pk-st-line) ( la lu -- )
    2dup (pk-line-name) (pk-c-nm$) compare if  2drop exit  then
    2dup (pk-line-tgt) (pk-src$) compare if  2drop exit  then
    (pk-line-path) (basename) (pk-c-sha$) compare if  2  else  1  then  (pk-st) ! ;
: (pk-row-cat) ( -- )                       \ the manifest entry in the c- buffers
    (pk-c-nm$) (pk-row-name)
    (pk-pass) @ 0= if  exit  then
    0 (pk-st) !  ['] (pk-st-line) (pk-plan-each)
    (pk-st) @ 1 = if  ." installed  "  then
    (pk-st) @ 2 = if  ." outdated   "  then
    (pk-st) @ 0=  if  11 spaces  then
    (pk-c-desc$) (pk-type) cr ;
: (pk-walk-src) ( la lu -- )                \ a line of the source list
    (pk-line-name)  2dup (pk-src) 64 (pk-src#) (pk-!cut)
    2dup (pk-heading)
    (pk-cat-load) 0= if
        (pk-pass) @ if  ."   (its list is not here -- " (pk-rf.) ."  fetches it)" cr  then
        exit  then
    ['] (pk-row-cat) (pk-cat-each) ;
variable (pk-orph)                          \ the last group's heading is out
: (pk-offered?) ( la lu -- f )              \ does this installed line's source still offer it?
    2dup (pk-line-name) (pk-arg) 64 (pk-arg#) (pk-!cut)
    (pk-line-tgt)  2dup (pk-src-url) 0= if  2drop false exit  then  2drop
    (pk-cat-load) 0= if  false exit  then
    (pk-cat-find) ;
: (pk-row-orphan) ( la lu -- )
    2dup (pk-local-line?) if  2drop exit  then
    2dup (pk-offered?) if  2drop exit  then
    (pk-orph) @ 0= if  true (pk-orph) !  s" no longer offered by a source" (pk-heading)  then
    (pk-row-inst) ;
: (pk-walk) ( -- )
    0 (pk-n) !  ['] (pk-count-local) (pk-plan-each)
    (pk-n) @ if  s" local" (pk-heading)  ['] (pk-row-local) (pk-plan-each)  then
    ['] (pk-walk-src) (pk-srcs-each)
    false (pk-orph) !  ['] (pk-row-orphan) (pk-plan-each) ;
: (pk-list) ( -- )
    (pk-plan0)  ['] (pk-gather-pkg) (pk-man-each)
    (pk-srcs-load)  0 (pk-n) !  ['] (pk-n-line) (pk-srcs-each)
    (pk-plan#) @ 0=  (pk-n) @ 0=  and if
        ." No packages installed.  " (pk-in.) ."  <path> adds one." cr exit  then
    0 (pk-w) !  0 (pk-pass) !  (pk-walk)
    1 (pk-pass) !  (pk-walk) ;

\ One package. Its links print as what you would TYPE to use each, the way
\ pkg-install's plan does.
: (pk-detail-head) ( la lu -- )             \ from the package line
    2dup (pk-line-kind) s" package" compare if  2drop exit  then
    2dup (pk-line>pkg)
    (pk-nm$) (pk-type)  20 (pk-nm#) @ - 1 max spaces  (pk-line-tgt) (pk-type) cr
    (pk-info-rc) @ if  ."   " (pk-no-info) cr
    else
        (pk-desc#) @ if  ."   " (pk-desc$) (pk-type) cr  then
        (pk-ver#)  @ if  ."   version  " (pk-ver$)  (pk-type) cr  then
        (pk-home#) @ if  ."   home     " (pk-home$) (pk-type) cr  then
    then
    ."   from     " (pk-dir$) (pk-type) cr
    (pk-info-rc) @ if  exit  then
    (pk-ent$) s" src/" (pk-starts?) if
        ."   use      require " (pk-req-name) (pk-type) cr  then ;
: (pk-detail-line) ( la lu -- )             \ from each link's line
    2dup (pk-line-kind) s" page"    compare 0= if
        ."   page     help "     (pk-page-name) (pk-type) cr exit  then
    2dup (pk-line-kind) s" lesson"  compare 0= if
        ."   lesson   tutorial " (pk-page-name) (pk-type) cr exit  then
    2dup (pk-line-kind) s" command" compare 0= if
        ."   run      " (pk-line-path) (basename) (pk-type) cr exit  then
    2dup (pk-line-kind) s" clone"   compare 0= if
        ."   repo     " 2dup (pk-line-tgt) (pk-type) cr
        ."   commit   " (pk-line-path) (basename) (pk-type) cr exit  then
    2dup (pk-line-kind) s" kept"    compare 0= if
        ."   kept     " (pk-line-path) (basename) (pk-type) ."   (rollback returns to it)" cr exit  then
    2drop ;
: (pk-offer-show) ( la lu -- )              \ a source: show (pk-arg$) if it is offered there
    (pk-line-name)  2dup (pk-cat-load) 0= if  2drop exit  then
    (pk-cat-find) 0= if  2drop exit  then
    (pk-n+)
    (pk-c-nm$) type  20 (pk-c-nm#) @ - 1 max spaces  (pk-type) cr
    (pk-c-desc#) @ if  ."   " (pk-c-desc$) (pk-type) cr  then
    (pk-c-ver#)  @ if  ."   version  " (pk-c-ver$) (pk-type) cr  then
    ."   repo     " (pk-c-repo$) (pk-type) cr
    ."   commit   " (pk-c-sha$) type cr
    ."   not installed" cr ;
: (pk-detail) ( a u -- )
    2dup (pk-name?) 0= if  (pk-who.) ." not a package name: " (pk-type) cr  (pk-rc!) exit  then
    2dup (pk-arg) 64 (pk-arg#) (pk-!)
    (pk-nm) 64 (pk-nm#) (pk-!)
    (pk-installed?) 0= if
        (pk-srcs-load)  0 (pk-n) !  ['] (pk-offer-show) (pk-srcs-each)
        (pk-n) @ 0= if
            (pk-who.) (pk-nm$) type ."  is not installed, and no source offers it" cr  (pk-rc!)  then
        exit  then
    (pk-plan0)  ['] (pk-gather-line) (pk-man-each)
    ['] (pk-detail-head) (pk-plan-each)
    ['] (pk-detail-line) (pk-plan-each)
    ."   installed" cr ;

: (pk-packages) ( a u -- )                  \ nothing: the listing
    (pk-begin)  s" packages" (pk-who) 2!
    dup 0= if  2drop (pk-list) exit  then  (pk-detail) ;
: packages ( ["name"] -- )  parse-word (pk-packages) ;

\ --- remove-source ---------------------------------------------------------
\ The reverse of add-source: the source's line leaves the list and its
\ fetched manifest is deleted. Packages installed from it are NOT touched --
\ each is a clone at a commit, recorded in the manifest, and goes on working;
\ `packages` lists them under "no longer offered by a source". They are named
\ before the question so that is not a surprise.
\ A name is matched against every line of the list, valid or not, so a line
\ that add-source would never have written can still be taken out.
: (pk-raw-line?) ( la lu -- )
    (pk-line-name) (pk-s-nm$) compare 0= if  true (pk-su?) !  then ;
: (pk-src-listed?) ( -- f )
    false (pk-su?) !  (pk-srcs) (pk-srcs#) @ ['] (pk-raw-line?) (pk-lines-each)  (pk-su?) @ ;
: (pk-srcs-keep) ( la lu -- )
    2dup (pk-line-name) (pk-s-nm$) compare 0= if  2drop exit  then
    (pk-wfid) @ write-line (pk-fail) abort" cannot write the source list" ;
: (pk-srcs-drop) ( -- )                     \ the list without (pk-s-nm$); whole or not at all
    (pk-p0)  (pk-root$) (sp-add)  s" /sources.tmp" (sp-add)  (pk-p!)
    (pk-t0)  (pk-root$) (sp-add)  s" /sources" (sp-add)  (pk-t!)
    (pk-p$) w/o create-file (pk-fail) abort" cannot write the source list"  (pk-wfid) !
    (pk-srcs) (pk-srcs#) @ ['] (pk-srcs-keep) (pk-lines-each)
    (pk-wfid) @ close-file drop
    (pk-p$) (pk-t$) rename-file (pk-fail) abort" cannot replace the source list" ;
: (pk-from-src?) ( la lu -- f )  (pk-line-tgt) (pk-s-nm$) compare 0= ;
: (pk-count-from) ( la lu -- )  (pk-from-src?) if  (pk-n+)  then ;
: (pk-print-from) ( la lu -- )
    2dup (pk-from-src?) if  ."     " (pk-line-name) type cr  else  2drop  then ;
: (pk-remove-source) ( a u -- )
    (pk-begin)  s" remove-source" (pk-who) 2!
    2dup (pk-name?) 0= if  (pk-who.) ." not a source name: " (pk-type) cr abort  then
    (pk-s-nm) 64 (pk-s-nm#) (pk-!)
    (pk-srcs-load)
    (pk-src-listed?) 0= if
        (pk-who.) (pk-s-nm$) type ."  is not a source (" s" sources" (pk-verb.) ."  lists them)" cr  (pk-rc!) exit  then
    ." Removing source " (pk-s-nm$) type ." :" cr
    (pk-s-nm$) (pk-src-url) if  ."   address  " (pk-type) cr  then
    ."   delete   " (pk-s-nm$) (pk-indexdir) type cr
    (pk-plan0)  ['] (pk-gather-pkg) (pk-man-each)
    0 (pk-n) !  ['] (pk-count-from) (pk-plan-each)
    (pk-n) @ if
        ."   installed from it, and staying installed:" cr
        ['] (pk-print-from) (pk-plan-each)  then
    s" Remove?" (pk-ask) 0= if  ." Nothing done." cr exit  then
    (pk-s-nm$) (pk-indexdir) s" index" (pk-rm-tree)
    (pk-newdir) s" index" (pk-rm-tree)
    (pk-srcs-drop)
    (pk-s-nm$) type ."  is no longer a source." cr ;
: remove-source ( "name" -- )
    parse-word dup 0= if  2drop ." usage: remove-source <name>" cr exit  then
    (pk-remove-source) ;

\ --- refresh ---------------------------------------------------------------
\ Every source's list, fetched again. Nothing installed changes: a package
\ whose pin has moved shows as `outdated`, and stays where it is until
\ upgrade is asked for. One source failing does not stop the others, and a
\ failed fetch leaves the list that was there (see add-source).
variable (pk-rf-n)   variable (pk-rf-bad)
: (pk-refresh-one) ( -- )                   \ (pk-s-nm$), at (pk-s-url$)
    ." Refetching " (pk-s-nm$) type ." ..." cr
    (pk-fetch-src)  (pk-src-report) ;
: (pk-refresh-line) ( la lu -- )
    2dup (pk-line-name) (pk-s-nm) 64 (pk-s-nm#) (pk-!)
    1 (pk-field) (pk-s-url) 512 (pk-s-url#) (pk-!)
    1 (pk-rf-n) +!
    ['] (pk-refresh-one) catch
    dup -28 = if  throw  then               \ Ctrl-C stops them all, not just this one
    if  1 (pk-rf-bad) +!  then ;
: refresh ( -- )
    (pk-begin)  s" refresh" (pk-who) 2!
    (pk-srcs-load)  0 (pk-rf-n) !  0 (pk-rf-bad) !
    ['] (pk-refresh-line) (pk-srcs-each)
    (pk-rf-n) @ 0= if  ." No sources.  " s" add-source" (pk-verb.) ."  <name> <address> adds one." cr exit  then
    (pk-rf-bad) @ ?dup if
        (pk-who.) . ." not refetched; the list you had from each is unchanged." cr  (pk-rc!)  then ;

\ --- upgrade, rollback -----------------------------------------------------
\ Clones are stored by commit and never move, so moving a package between
\ commits is: have the other tree on disk, rewrite the record, repoint the
\ links. upgrade fetches the commit the source's list pins NOW -- the list as
\ it is on this machine; refresh is what brings a newer one -- and keeps the
\ clone it leaves. rollback returns to that kept clone, with no network, and
\ keeps the one it leaves in turn, so a second rollback goes forward again.
\ One step of history: an upgrade past it deletes the older clone.
\
\ The order when applying: SETTLE the links onto the record as it stands,
\ then drop what is going (the older kept clone, links the new tree lacks),
\ then replace the record whole, then repoint the links from it. The record
\ allows a link to lead to its live clone or its kept one and nowhere else,
\ so every step has to leave every link on one of those two. Settling first
\ is what makes that hold when this move starts from an interrupted one:
\ links still leading into the kept clone are brought onto the live one
\ BEFORE the kept clone is deleted and the record moves on, or a failure
\ after that would strand them on a tree the record no longer names, where
\ neither rollback nor pkg-remove would accept them. Interrupted anywhere,
\ the record is entirely old or entirely new, a kept clone it names may be
\ missing (only rollback is lost), and every link is still one it accepts.
2variable (pk-okept)                        \ the record's kept clone; 0 0 for none
2variable (pk-okept-url)                    \ and the repository that came from
2variable (pk-ourl)                         \ the repository the live clone came from
2variable (pk-over)                         \ the version the record names
variable (pk-keep?)                         \ the live clone is there to be kept
variable (pk-fetched)                       \ this run cloned (pk-clonedir)
: (pk-mv-line) ( la lu -- )
    2dup (pk-line-kind) s" kept" compare 0= if
        2dup (pk-line-tgt) (pk-okept-url) 2!  (pk-line-path) (pk-okept) 2! exit  then
    2dup (pk-line-kind) s" clone" compare 0= if  (pk-line-tgt) (pk-ourl) 2! exit  then
    2dup (pk-pkg-line?) if  4 (pk-field) (pk-over) 2! exit  then
    2drop ;
: (pk-mv-origin) ( -- )                     \ (pk-nm$)'s record, taken apart
    (pk-old-origin)
    0 0 (pk-okept) 2!  0 0 (pk-okept-url) 2!  0 0 (pk-ourl) 2!  0 0 (pk-over) 2!
    ['] (pk-mv-line) (pk-old-each) ;
: (pk-rm-clone) ( a u -- )  (pk-arg$) (pk-sub-pkg) (pk-rm-tree) ;   \ one tree of (pk-arg$)'s
: (pk-mv-undo) ( -- )  (pk-fetched) @ if  (pk-clonedir) (pk-rm-clone)  then ;
\ The tree to move to is <root>/packages/<name>/<commit>. It may be here
\ already, as the kept clone. Anything else standing at that path is what an
\ interrupted run left, and is fetched again.
: (pk-mv-fetch) ( -- )
    false (pk-fetched) !
    (pk-clonedir) (pk-there?) if
        (pk-clonedir) (pk-canon) if  (pk-okept) 2@ compare 0= if  exit  then  then
        (pk-clonedir) (pk-rm-clone)
    then
    ." Fetching " (pk-c-repo$) (pk-type) ."  ..." cr
    true (pk-fetched) !
    (pk-c-repo$) (pk-clonedir) (pk-c-sha$) (pk-git-at) 0= if
        (pk-mv-undo)
        (pk-who.) ." could not fetch " (pk-c-repo$) (pk-type) ."  at " (pk-c-sha$) type cr
        abort  then ;
: (pk-mv-check) ( -- )                      \ at the commit it is named for -> (pk-dir$)
    (pk-clonedir) (pk-git-head) 0= if  0 0  then  (pk-c-sha$) compare if
        (pk-mv-undo)  (pk-who.) true abort" the clone is not at the commit it is named for"  then
    (pk-clonedir) (pk-canon) 0= if
        (pk-mv-undo)  (pk-who.) true abort" the package root's path is too long"  then
    (pk-dir) (pk-pmax) (pk-dir#) (pk-!) ;
: (pk-mv-prepare) ( -- )  true (pk-cloned) !  true (pk-moving) !  (pk-src-prepare) ;

: (pk-sha8.) ( path-a path-u -- )  (basename) 8 min (pk-type) ;
: (pk-kept-goes?) ( -- f )                  \ a kept clone this move leaves behind
    (pk-okept) 2@ nip 0= if  false exit  then
    (pk-okept) 2@ (pk-dir$) compare 0= 0= ;
: (pk-mv-new) ( la lu -- )                  \ a link the new tree adds
    2dup (pk-link-line?) 0= if  2drop exit  then
    2dup (pk-line-path) (pk-path-in-old?) if  2drop exit  then
    (pk-print-line) ;
: (pk-mv-gone?) ( la lu -- f )              \ a recorded link the new tree lacks
    2dup (pk-link-line?) 0= if  2drop false exit  then
    (pk-line-path) (pk-path-in-plan?) 0= ;
: (pk-mv-old)  ( la lu -- )  2dup (pk-mv-gone?) if  (pk-remove-print)  else  2drop  then ;
: (pk-mv-drop) ( la lu -- )  2dup (pk-mv-gone?) if  (pk-remove-line)   else  2drop  then ;
: (pk-mv-show) ( -- )
    ."   commit   " (pk-odir) 2@ (pk-sha8.) ."  -> " (pk-dir$) (pk-sha8.) cr
    (pk-over) 2@ (pk-ver$) compare if
        ."   version  " (pk-over) 2@ (pk-type) ."  -> " (pk-ver$) (pk-type) cr  then
    (pk-fetched) @ if  ."   clone   -> " (pk-dir$) type cr  then
    ['] (pk-mv-new) (pk-plan-each)
    ['] (pk-mv-old) (pk-old-each)
    (pk-keep?) @ if  ."   kept     " (pk-odir) 2@ type cr  then
    (pk-kept-goes?) if  ."   delete   " (pk-okept) 2@ type cr  then ;
: (pk-mv-settle) ( la lu -- )                \ a recorded link, onto its recorded target
    2dup (pk-link-line?) 0= if  2drop exit  then
    2dup (pk-line-path) (pk-readlink) 0= if  2drop exit  then      ( la lu ta tu )
    2over (pk-line-tgt) compare 0= if  2drop exit  then
    2dup (pk-line-tgt) 2swap (pk-line-path) (pk-ln) 0= if
        (pk-who.) true abort" could not repoint a link to where the record says"  then ;
: (pk-mv-apply) ( -- )
    ['] (pk-mv-settle) (pk-old-each)
    (pk-kept-goes?) if  (pk-okept) 2@ (pk-rm-clone)  then
    ['] (pk-mv-drop) (pk-old-each)
    (pk-keep?) @ if
        (pk-p0)  (pk-odir) 2@ (sp-add)  (pk-p!)
        (pk-t0)  (pk-ourl) 2@ (sp-add)  (pk-t!)
        s" kept" (pk-plan+)
    then
    (pk-plan-apply) ;
: (pk-mv-hint) ( a u -- )                   \ "  rollback <name>      <a u> <the kept commit>"
    (pk-keep?) @ 0= if  2drop exit  then
    ."   " s" rollback" (pk-verb.) space (pk-nm$) type
    (pk-nm#) @ 9 +  (pk-chip) @ if  5 +  then  (pk-col)  type  (pk-odir) 2@ (pk-sha8.) cr ;

: (pk-up-one) ( -- )                        \ (pk-arg$): upgrade it, or say why not
    (pk-arg$) (pk-nm) 64 (pk-nm#) (pk-!)  false (pk-moving) !
    (pk-installed?) 0= if  (pk-who.) (pk-nm$) type ."  is not installed" cr  (pk-rc!) exit  then
    (pk-mv-origin)
    (pk-osrc) 2@ s" local" compare 0= if
        (pk-who.) (pk-nm$) type ."  is installed from a directory, " (pk-odir) 2@ (pk-type) cr
        ."   a git pull there is the upgrade; " (pk-in.) ."  it again to link a new page" cr
        (pk-rc!) exit  then
    (pk-osrc) 2@ (pk-from) 64 (pk-from#) (pk-!cut)
    (pk-from$) (pk-src-url) 0= if
        (pk-who.) (pk-nm$) type ."  came from " (pk-from$) (pk-type)
        ." , which is no longer one of your sources; it stays as it is" cr  (pk-rc!) exit  then  2drop
    (pk-from$) (pk-cat-load) if  (pk-cat-find)  else  false  then  0= if
        (pk-who.) (pk-from$) (pk-type) ."  no longer offers " (pk-nm$) type
        ." ; it stays as it is" cr  (pk-rc!) exit  then
    (pk-odir) 2@ (basename) (pk-c-sha$) compare 0= if
        (pk-nm$) type ."  is up to date, at " (pk-c-sha$) 8 min type
        ." .  (" (pk-rf.) ."  fetches the latest lists.)" cr exit  then
    0 (pk-gone) !  (pk-okept) 2@ (pk-vkept) 2!  ['] (pk-verify-line) (pk-old-each)
    (pk-odir) 2@ (pk-there?) (pk-keep?) !
    (pk-mv-fetch)  (pk-mv-check)
    ['] (pk-mv-prepare) catch ?dup if  (pk-mv-undo)  throw  then
    ." Upgrading " (pk-nm$) type ." :" cr
    (pk-mv-show)
    s" Upgrade?" (pk-ask) 0= if  (pk-mv-undo)  ." Nothing done." cr exit  then
    (pk-mv-apply)
    (pk-nm$) type ."  upgraded." cr
    s" to go back to " (pk-mv-hint)
    (pk-req-name) deps-path ;

\ With no name: everything whose source has moved its pin. The names are
\ collected first, because each upgrade rewrites the record being read.
2048 constant (pk-upmax)
(pk-upmax)   (pk-alloc) constant (pk-ups)   variable (pk-ups#)   \ counted names
: (pk-up-want) ( la lu -- )                 \ a package line: note it if it is outdated
    2dup (pk-local-line?) if  2drop exit  then
    2dup (pk-offered?) 0= if  2drop exit  then
    2dup (pk-line-path) (basename) (pk-c-sha$) compare 0= if  2drop exit  then
    (pk-line-name)  (pk-ups#) @ over + 1+ (pk-upmax) > if  2drop exit  then
    (pk-ups) (pk-ups#) @ +  2dup c!  1+ swap dup >r cmove  r> 1+ (pk-ups#) +! ;
: (pk-ups-each) ( xt -- )                   \ xt ( name-a name-u -- )
    {: xt :}
    (pk-ups) (pk-ups#) @ +  (pk-ups)
    begin  2dup >  while  count 2dup + >r  xt execute  r>  repeat  2drop ;
: (pk-ups-name) ( a u -- )  (pk-n) @ if  ." , "  then  type  (pk-n+) ;
: (pk-up-name) ( a u -- )                   \ one failing does not stop the rest
    (pk-arg) 64 (pk-arg#) (pk-!cut)  ['] (pk-up-one) catch
    dup -28 = if  throw  then               \ ...but Ctrl-C does
    if  (pk-rc!)  then ;
: (pk-up-all) ( -- )
    (pk-plan0)  ['] (pk-gather-pkg) (pk-man-each)
    0 (pk-ups#) !  ['] (pk-up-want) (pk-plan-each)
    (pk-ups#) @ 0= if  ." Nothing to upgrade.  (" (pk-rf.) ."  fetches the latest lists.)" cr exit  then
    0 (pk-n) !  ['] (pk-n-line) (pk-ups-each)
    (pk-n) @ dup .  1 = if  ." package"  else  ." packages"  then  ."  to upgrade: "
    0 (pk-n) !  ['] (pk-ups-name) (pk-ups-each)  cr
    ['] (pk-up-name) (pk-ups-each) ;
: (pk-upgrade) ( a u -- )                   \ nothing: everything outdated
    (pk-begin)  s" upgrade" (pk-who) 2!  (pk-srcs-load)
    dup 0= if  2drop (pk-up-all) exit  then
    2dup (pk-name?) 0= if  (pk-who.) ." not a package name: " (pk-type) cr abort  then
    (pk-arg) 64 (pk-arg#) (pk-!)  (pk-up-one) ;
: upgrade ( ["name"] -- )  parse-word (pk-upgrade) ;

: (pk-unkept-line) ( la lu -- )             \ the record, without its kept line
    2dup (pk-line-kind) s" kept" compare 0= if  2drop exit  then
    dup 1+ (pk-plan-room)
    (pk-plan-begin)  (sp-add)  10 (sp-c)  (pk-plan-end) ;
: (pk-rollback) ( a u -- )
    (pk-begin)  s" rollback" (pk-who) 2!
    2dup (pk-name?) 0= if  (pk-who.) ." not a package name: " (pk-type) cr abort  then
    2dup (pk-arg) 64 (pk-arg#) (pk-!)  (pk-nm) 64 (pk-nm#) (pk-!)
    (pk-installed?) 0= if  (pk-who.) (pk-nm$) type ."  is not installed" cr  (pk-rc!) exit  then
    (pk-mv-origin)
    (pk-okept) 2@ nip 0= if
        (pk-who.) (pk-nm$) type ."  has no earlier version kept; an upgrade is what keeps one" cr
        (pk-rc!) exit  then
    0 (pk-gone) !  (pk-okept) 2@ (pk-vkept) 2!  ['] (pk-verify-line) (pk-old-each)
    (pk-okept) 2@ (pk-there?) 0= if
        (pk-who.) ." the earlier version is no longer on disk: " (pk-okept) 2@ type cr
        ."   there is nothing to go back to, and the record of it is dropped" cr
        (pk-plan0)  ['] (pk-unkept-line) (pk-old-each)  (pk-man-rewrite)  (pk-rc!) exit  then
    (pk-osrc) 2@ (pk-from) 64 (pk-from#) (pk-!cut)
    (pk-okept) 2@ (basename) (pk-c-sha) 64 (pk-c-sha#) (pk-!cut)
    (pk-okept-url) 2@ (pk-c-repo) 512 (pk-c-repo#) (pk-!cut)
    false (pk-fetched) !  (pk-mv-check)
    (pk-odir) 2@ (pk-there?) (pk-keep?) !
    (pk-mv-prepare)
    ." Rolling back " (pk-nm$) type ." :" cr
    (pk-mv-show)
    s" Roll back?" (pk-ask) 0= if  ." Nothing done." cr exit  then
    (pk-mv-apply)
    (pk-nm$) type ."  rolled back to " (pk-dir$) (pk-sha8.) ." ." cr
    s" to return to " (pk-mv-hint)
    (pk-req-name) deps-path ;
: rollback ( "name" -- )
    parse-word dup 0= if  2drop ." usage: rollback <name>" cr exit  then
    (pk-rollback) ;
