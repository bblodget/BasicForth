\ BasicForth pkg.fs -- install, remove and list packages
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
64           (pk-alloc) constant (pk-src)   variable (pk-src#)   \ the source heading last printed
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

\ Building a path piecewise. (sp-end)/(sp-add) are core.fs's write pointer and
\ appender, the same pair path-join uses.
: (sp-c) ( ch -- )  (sp-end) @ c!  1 (sp-end) +! ;
: (pk-p0) ( -- )  (pk-p) (sp-end) ! ;
: (pk-p!) ( -- )  (sp-end) @ (pk-p) - (pk-p#) ! ;
: (pk-t0) ( -- )  (pk-t) (sp-end) ! ;
: (pk-t!) ( -- )  (sp-end) @ (pk-t) - (pk-t#) ! ;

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
    (pk-root!) (pk-bin!)
    (pk-root$) s" installed"     path-join (pk-man) (pk-pmax) (pk-man#) (pk-!)
    (pk-root$) s" installed.tmp" path-join (pk-tmp) (pk-pmax) (pk-tmp#) (pk-!) ;

\ --- the manifest ----------------------------------------------------------
\ One line per thing install made, tab-separated:
\   <name>  package  <package dir>  local  <version>
\   <name>  lib      <link>         <target>
\   <name>  page     <link>         <target>
\   <name>  lesson   <link>         <target>
\   <name>  command  <link>         <target>
\ Tabs, because a home directory can contain a space. Recording the target,
\ not just the link, is what lets remove check that a link still points where
\ it did -- and what a later version needs when a package moves its files.
: (pk-line-name) ( la lu -- a u )  0 (pk-field) ;
: (pk-line-kind) ( la lu -- a u )  1 (pk-field) ;
: (pk-line-path) ( la lu -- a u )  2 (pk-field) ;
: (pk-line-tgt)  ( la lu -- a u )  3 (pk-field) ;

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
    (pk-nm#) @ (pk-dir#) @ + (pk-ver#) @ + 32 + (pk-plan-room)
    (pk-plan-begin)
    (pk-nm$) (sp-add)  9 (sp-c)  s" package" (sp-add)  9 (sp-c)
    (pk-dir$) (sp-add)  9 (sp-c)  s" local" (sp-add)  9 (sp-c)
    (pk-ver$) (sp-add)  10 (sp-c)
    (pk-plan-end) ;
: (pk-lines-each) ( a u xt -- )              \ xt ( la lu -- ), one line at a time
    {: xt :}
    begin  dup  while
        10 (pk-split) 2swap xt execute
    repeat  2drop ;
: (pk-plan-each) ( xt -- )  >r  (pk-plan) (pk-plan#) @  r> (pk-lines-each) ;
: (pk-old-each)  ( xt -- )  >r  (pk-old)  (pk-old#)  @  r> (pk-lines-each) ;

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
    (pk-p$) (pk-link?) if
        (pk-p$) (pk-canon) if  (pk-t$) compare 0= if  exit  then  then
        ." pkg-install: " (pk-p$) type ."  already exists and points elsewhere" cr
        true abort" refusing to replace it -- move it aside, or pkg-remove what owns it"
    then
    (pk-p$) (pk-there?) if
        ." pkg-install: " (pk-p$) type ."  already exists and is not a link" cr
        true abort" refusing to replace it"
    then ;

\ One docs directory: <sub> under the package, <kind> in the manifest.
2variable (pk-sub)   2variable (pk-kind)
: (pk-plan-page) ( f-a f-u -- )             \ one *.md name from the listing
    2dup s" .md" (pk-ends?) 0= if  2drop exit  then
    2dup 3 - (pk-name?) 0= if
        ." pkg-install: " (pk-sub) 2@ type ." /" type
        cr true abort" a page name must be lowercase letters, digits and dashes (before .md)"
    then
    (pk-t0)  (pk-dir$) (sp-add) [char] / (sp-c) (pk-sub) 2@ (sp-add) [char] / (sp-c)
    2dup (sp-add)  (pk-t!)
    (pk-t$) (pk-file?) 0= if
        ." pkg-install: skipping " (pk-t$) type ."  -- not a file" cr  2drop exit  then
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
    \ lib/<name> -> <dir>/src
    (pk-t0)  (pk-dir$) (sp-add)  s" /src" (sp-add)  (pk-t!)
    (pk-t$) (pk-dir?) 0= abort" pkg-install: the package has no src/ directory"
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
    key dup emit cr  (lc) [char] y = ;

\ Applying it. The manifest goes FIRST: from then on every link, made or not
\ yet, is authorised -- so an install that dies halfway is undone by
\ pkg-remove, which treats a recorded link that is not there as already gone.
: (pk-apply-line) ( la lu -- )
    2dup (pk-line-kind) s" package" compare 0= if  2drop exit  then
    2dup (pk-line-tgt) 2swap (pk-line-path) 2over 2over (pk-ln) 0= if
        ." pkg-install: could not link " type ."  -> " type cr
        true abort" the install is recorded; pkg-remove it, fix the cause, and try again"
    then  2drop 2drop ;
: (pk-mkdirs) ( -- )
    (pk-p0) (pk-root$) (sp-add) s" /lib" (sp-add) (pk-p!)
    (pk-p$) (pk-dir?) 0= (pk-fresh) !
    (pk-p$) (pk-mkdir) 0= abort" pkg-install: cannot create the package root"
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
    dup 1 = abort" pkg-install: no package.info there -- is that a package?"
    2 = abort" pkg-install: cannot read package.info" ;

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
    ."   require " (pk-req-name) 2dup type  nip 8 + (pk-col) ." to use it here" cr
    (pk-t0)  (pk-dir$) (sp-add)  s" /bin/" (sp-add)  (pk-nm$) (sp-add)  (pk-t!)
    (pk-t$) (pk-file?) if
        ."   " (pk-nm$) type  (pk-nm#) @ (pk-col) ." to run it from a shell" cr  then
    (pk-fresh) @ if
        ." (the package root was just created; it joins the search paths at"
        ."  startup, so restart basicforth before either)" cr
    else  (pk-req-name) deps-path  then ;

\ pkg-remove checks every recorded entry BEFORE deleting any, so a manifest
\ that has drifted from the disk stops the whole operation with the entry
\ named, and nothing is half-removed.
variable (pk-gone)                          \ entries no longer on disk
\ The checks below serve pkg-remove and a refreshing pkg-install; a refusal
\ is signed with the verb that was typed.
2variable (pk-who)
: (pk-who.) ( -- )  (pk-who) 2@ type ." : " ;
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
: (pk-verify-line) ( la lu -- )
    2dup (pk-line-kind) s" package" compare 0= if  2drop exit  then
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
    2dup (pk-line-path) (pk-readlink) 0= abort" pkg: cannot read a recorded link"
    2over (pk-line-tgt) compare if
        (pk-who.) 2dup (pk-line-path) type ."  no longer points where it did" cr
        true abort" refusing -- the manifest does not match the disk"  then
    2drop ;
: (pk-remove-print) ( la lu -- )
    2dup (pk-line-kind) s" package" compare 0= if  2drop exit  then
    ."   unlink   " (pk-line-path) 2dup type (pk-there?) 0= if  ."   (already gone)" then  cr ;
: (pk-remove-line) ( la lu -- )
    2dup (pk-line-kind) s" package" compare 0= if  2drop exit  then
    (pk-line-path) 2dup (pk-there?) 0= if  2drop exit  then
    2dup (pk-rm) 0= if  (pk-who.) ." could not remove " type cr abort  then  2drop ;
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
: (pk-pkg-line?) ( la lu -- f )  (pk-line-kind) s" package" compare 0= ;
2variable (pk-odir)                         \ the checkout the record names
: (pk-odir-line) ( la lu -- )
    2dup (pk-pkg-line?) if  (pk-line-path) (pk-odir) 2!  else  2drop  then ;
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
    (pk-old<man)
    0 0 (pk-odir) 2!  ['] (pk-odir-line) (pk-old-each)
    (pk-odir) 2@ (pk-dir$) compare if
        ." pkg-install: " (pk-nm$) type ."  is already installed, from "
        (pk-odir) 2@ (pk-type) cr
        true abort" pkg-remove it first"  then
    (pk-plan-build)
    0 (pk-chg) !  ['] (pk-count-new) (pk-plan-each)  ['] (pk-count-old) (pk-old-each)
    (pk-chg) @ 0= if
        (pk-nm$) type ."  is already installed; nothing to change." cr exit  then
    s" pkg-install" (pk-who) 2!
    0 (pk-gone) !  ['] (pk-verify-old) (pk-old-each)
    ." Refreshing " (pk-nm$) type ."  from " (pk-dir$) type ." :" cr
    ['] (pk-show-new) (pk-plan-each)  ['] (pk-show-old) (pk-old-each)
    s" Refresh?" (pk-ask) 0= if  ." Nothing done." cr exit  then
    ['] (pk-drop-old) (pk-old-each)         \ unlink first: a recorded link that
    (pk-plan-apply)                         \ is gone is harmless, the reverse is not
    (pk-nm$) type ."  refreshed." cr ;

: pkg-install ( "path" -- )
    parse-word dup 0= if  2drop ." usage: pkg-install <path-to-package>" cr exit  then
    (pk-begin)  (pk-untilde)
    2dup (pk-canon) 0= if  ." pkg-install: no such directory: " type cr abort  then
    (pk-dir) (pk-pmax) (pk-dir#) (pk-!)  2drop
    (pk-dir$) (pk-dir?) 0= abort" pkg-install: that is not a directory"
    (pk-read-info)
    (pk-nm$) (pk-name?) 0= abort" pkg-install: package.info needs a Package: name of lowercase letters, digits and dashes"
    (pk-ent#) @ 0= abort" pkg-install: package.info has no Entry: line"
    (pk-ent$) s" src/" (pk-starts?) 0= abort" pkg-install: Entry: must be a file under src/"
    (pk-dir$) (pk-ent$) path-join (pk-file?) 0= abort" pkg-install: the Entry: file is not there"
    (pk-installed?) if  (pk-refresh) exit  then
    (pk-plan-build)
    ." Installing " (pk-nm$) type ."  from " (pk-dir$) type ." :" cr
    (pk-plan-print)
    s" Install?" (pk-ask) 0= if  ." Nothing done." cr exit  then
    (pk-plan-apply)
    (pk-nm$) type ."  installed." cr
    (pk-hints) ;

: pkg-remove ( "name" -- )
    parse-word dup 0= if  2drop ." usage: pkg-remove <name>" cr exit  then
    2dup (pk-name?) 0= if  ." pkg-remove: not a package name: " type cr abort  then
    (pk-nm) 64 (pk-nm#) (pk-!)
    (pk-begin)  s" pkg-remove" (pk-who) 2!
    (pk-installed?) 0= if
        ." pkg-remove: " (pk-nm$) type ."  is not installed (nothing recorded in "
        (pk-man$) type ." )" cr exit  then
    (pk-plan0)  ['] (pk-gather-line) (pk-man-each)
    0 (pk-gone) !
    ['] (pk-verify-line) (pk-plan-each)
    ." Removing " (pk-nm$) type ." :" cr
    ['] (pk-remove-print) (pk-plan-each)
    s" Remove?" (pk-ask) 0= if  ." Nothing done." cr exit  then
    ['] (pk-remove-line) (pk-plan-each)
    (pk-plan0)  (pk-man-rewrite)
    (pk-nm$) type ."  removed." cr ;

\ --- packages --------------------------------------------------------------
\ What is installed, read back from the manifest. The description, version
\ and homepage come from each package's own package.info at the moment of
\ asking: the checkout is the installed copy, so that file is the truth, and
\ the version the manifest holds is only what was true on the day.

variable (pk-w)                             \ the widest name in the listing
variable (pk-info-rc)                       \ what (pk-info) answered for this package
: (pk-gather-pkg) ( la lu -- )              \ the package lines, and only those
    2dup (pk-line-kind) s" package" compare if  2drop exit  then
    dup 1+ (pk-plan-room)
    (pk-plan-begin)  (sp-add)  10 (sp-c)  (pk-plan-end) ;
: (pk-width-line) ( la lu -- )  (pk-line-name) nip  (pk-w) @ max  (pk-w) ! ;
\ A package line -> (pk-dir$), its package.info read, and (pk-nm$). The name
\ is set LAST and from the manifest: package.info has a Package: line too,
\ and the name something was installed under is the one that removes it.
: (pk-line>pkg) ( la lu -- )
    2dup (pk-line-path) (pk-dir) (pk-pmax) (pk-dir#) (pk-!cut)
    false (pk-strict) !  (pk-info) (pk-info-rc) !  true (pk-strict) !
    (pk-line-name) (pk-nm) 64 (pk-nm#) (pk-!cut) ;
: (pk-no-info) ( -- )  ." (no package.info in " (pk-dir$) (pk-type) ." )" ;
\ The listing is grouped by where a package came from, which today is always
\ `local`: a checkout on this machine.
: (pk-source-head) ( la lu -- )
    (pk-line-tgt)
    (pk-src#) @ 0< 0= if
        2dup (pk-src) (pk-src#) @ compare 0= if  2drop exit  then  then
    2dup (pk-src) 64 (pk-src#) (pk-!cut)  (pk-type) ." :" cr ;
: (pk-list-line) ( la lu -- )
    2dup (pk-source-head)  (pk-line>pkg)
    ."   " (pk-nm$) (pk-type)  (pk-w) @ (pk-nm#) @ - 0 max 2 + spaces
    ." installed  "
    (pk-info-rc) @ if  (pk-no-info)  else  (pk-desc$) (pk-type)  then  cr ;
: (pk-list) ( -- )
    (pk-plan0)  ['] (pk-gather-pkg) (pk-man-each)
    (pk-plan#) @ 0= if
        ." No packages installed.  pkg-install <path> adds one." cr exit  then
    0 (pk-w) !  ['] (pk-width-line) (pk-plan-each)
    -1 (pk-src#) !
    ['] (pk-list-line) (pk-plan-each) ;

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
    2drop ;
: (pk-detail) ( a u -- )
    2dup (pk-name?) 0= if  ." packages: not a package name: " (pk-type) cr exit  then
    (pk-nm) 64 (pk-nm#) (pk-!)
    (pk-installed?) 0= if
        ." packages: " (pk-nm$) type ."  is not installed" cr exit  then
    (pk-plan0)  ['] (pk-gather-line) (pk-man-each)
    ['] (pk-detail-head) (pk-plan-each)
    ['] (pk-detail-line) (pk-plan-each)
    ."   installed" cr ;

: packages ( ["name"] -- )
    parse-word  (pk-begin)
    dup 0= if  2drop (pk-list) exit  then  (pk-detail) ;
