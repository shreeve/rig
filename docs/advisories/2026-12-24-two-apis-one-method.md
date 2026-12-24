# Safety advisory: a type can break one of two APIs that share a method's name, in 0.7.10 and earlier

**Who should upgrade:** anyone whose program has an API built on two others,
`api Both: First + Second`, that each declare a method of the same name. No
other program is affected.

**Published:** 2026-12-24. **Affects:** [[OPEN D: releases]] through 0.7.10.
**Fixed in:** 0.7.11. **Severity:** memory safety. The compiler accepts a
program, with no `raw`, that reads memory that was freed, or frees it twice.

## What is wrong

A type that names `Both` on its header must meet both APIs. Where the two
declare a method of one name, the compiler held the type's method against the
API named first, and never against the other. A call through the other then
relied on a promise nobody had checked. With the two APIs named on the header
itself, `obj X: First + Second`, both were always checked.

### 1. The method's result views more than the second API says

`Last.pick` promises that its result views `b` only. `X.pick` gives back `a`,
which `Either.pick` allows:

```
api Either
  fun pick[T](?@, a: ?T, b: ?T) -> ?T from a, b

api Last
  fun pick[T](?@, a: ?T, b: ?T) -> ?T from b

api Both: Either + Last
  fun size(?@) -> Int

obj X: Both
  n: Int

  fun pick[T](?@, a: ?T, b: ?T) -> ?T from a, b
    a

  fun size(?@) -> Int
    @n

fun go[M: Last](m: ?M, b: ?String) -> ?String from b
  a = String("a text that lives in the heap ", 5)
  m.pick(?a, b)

sub main()
  x = X(n: 1)
  b = String("kept")
  r = go(?x, ?b)
  t = String("something else in its place now ", 6)
  print(r)
  print(t)
```

`go` drops its own `a` when it returns, and `r` still views it. 0.7.10 accepts
the program and prints freed memory: the beginning of the first line is
overwritten. The same went unseen for other things the second API says of the
method, and some of those are unsafe too: what the method keeps, whether it
takes its value or only reads it, and whether it runs a function once.

0.7.11 rejects it: "`X.pick` may give a view of `a`, but `Last.pick` does not:
a call through `Last` would leave `a` free while the result still views it; add
`a` to the `from` of `Last.pick`".

### 2. The two APIs ask different `$plain` questions

A call through an API passes the answers to the `$plain` questions that the
API's method asks. `First.count` asks whether the items are plain, and
`Second.count` asks whether the iterator is. `X.count` asks what `First` asks:

```
api First
  fun count[I: Iter](?@, it: I) -> Int
    (1 if $plain(I.Item) else 0)

api Second
  fun count[I: Iter](?@, it: I) -> Int
    (1 if $plain(I) else 0)

api Both: First + Second
  fun size(?@) -> Int

obj X: Both
  n: Int

  fun count[I: Iter](?@, it: I) -> Int
    new i = <it
    while !i.next() as v
      if $plain(I.Item)
        l = List[I.Item]()
        !l.push(v)
        !l.push(v)                 # plain data copies
        return l.len
      _ = ?v
    0

  fun size(?@) -> Int
    @n

obj Texts                          # plain itself, and gives Strings, which are not
  n: Int

  fun next(!@) -> String?
    @n += 1
    return none if @n > 3
    String("a text that lives in the heap ", @n)

fun go[M: Second](m: ?M) -> Int
  m.count(Texts(n: 0))

sub main()
  x = X(n: 1)
  print(go(?x))
```

`Texts` is plain and its items are not. The call through `Second` passes the
answer about `Texts`, and `X.count` takes it for the answer about the items. It
copies a `String` as if it were a number, and the text is freed twice. 0.7.10
stops with "double free or free of memory that was never allocated"; what it
does without that check is not defined. 0.7.11 stops the build, and names
`Second.count` and the question.

[[OPEN D: a third part, if there is one]]

## What to do

Upgrade to 0.7.11 and build again. A program it accepts needs no change.
[MIGRATING-0.7](../MIGRATING-0.7.md#a-method-meets-every-api-that-declares-it-0711)
says what to write in one it rejects.

Until you upgrade, look for an API built on two that declare a method of one
name. Name the two on the type's header in its place, `obj X: First + Second`:
0.7.10 then checks the method against both, and gives the error 0.7.11 gives.

## How it was found, and what we did

By a review of the change that lets APIs share a name. The compiler now holds a
type's method against every API that declares it. Of 671 generated unsafe
programs of these kinds, and 168 over two modules, 0.7.11 rejects every one, and
their safe counterparts run. That is evidence, not proof.

## Which releases

[[OPEN D: the table; each release built from its tag and run]]

| Release | 1 | 2 |
|---|---|---|
| 0.7.10 | yes | yes |
