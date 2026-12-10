#!/usr/bin/env python3
"""Migrate Rig 0.5 programs to Rig 0.6 ("names").

    migrate-0.6.py PATH...          print the diff it would make, change nothing
    migrate-0.6.py --apply PATH...  rewrite the files in place

A PATH is a directory (every `.rig`, `.rig.tmpl`, `.rig.test`, and `.md`
file under it, except under docs/history and docs/releases, which are
read only when a PATH names them) or a file of one of those kinds. In a
Markdown file only the ```rig blocks are read. Each rule reads code
only: strings, comments, and a template's text are left as they are, and
a template's `{...}` slots are code. A second run changes nothing.

The rules work on one program at a time: a file, a case of a `.rig.test`
file (a `use` at the file's margin serves every case), or a ```rig
block. Each first reads the program's bindings, its `use M` and `use M
as A` lines: a rule rewrites `A.name` only where `A` is bound to the
std module the rule is for (`m.workers(` for `use std.task as m`), and
where the program also takes `A` as a local or a parameter, it prints a
CHECK line at each rewrite. A rule that would add a `use` whose name
the program already gives to another module, a local, a parameter, a
function, or a type prints MANUAL instead.

A line that ends with the comment `# migrate: keep` is left as it is:
the old spellings a test of their errors must hold, say. A statement
whose brackets run over lines is left whole when any of its lines is
kept, by every rule, and so are the lines of a chain written down the
page. A file may end
its lines with CRLF and open with a byte order mark; the lines the tool
adds end as the file's do (with LF in a file that mixes the two). The rules, in order:

  members   module members and types renamed: `http.ok` -> `http.text`,
            `http.Type` -> `http.ContentType`, `crypto.ChaCha` ->
            `crypto.ChaCha20Poly1305`, `crypto.XChaCha` ->
            `crypto.XChaCha20Poly1305`, `crypto.random` ->
            `crypto.fill_random`, `task.workers` ->
            `task.set_worker_count`, `target.debug` -> `target.is_debug`,
            `target.has` -> `target.has_feature`, `time.monotonic()` ->
            `time.Stopwatch.start()`, `time.Monotonic` -> `time.Stopwatch`
            (`Monotonic.at` -> `Stopwatch.at`), `datetime.Instant` ->
            `datetime.Timestamp`, `datetime.now()` ->
            `datetime.Timestamp.now()`, `datetime.today(tz)` ->
            `datetime.Date.today(tz)`, `math.PI` -> `math.pi`, `math.E`
            -> `math.e`, `math.ln` -> `math.log`, `utf8.rune_after` ->
            `utf8.rune_at`, `utf8.size` and `utf16.size` -> `len`,
            `utf8.REPLACEMENT` -> `utf8.replacement`,
            `utf16.rune_from_pair` -> `utf16.decode_rune`,
            `utf16.pair_from_rune` -> `utf16.encode_rune`, and
            `unicode.VERSION` and `ID_VERSION` -> `version` and
            `id_version`; `utf8.RUNE_SELF` becomes the literal `0x80`.

  errors    each module's error set is its `Error`: `file.FileError` ->
            `file.Error` (`f.Error` for `use std.file as f`), and likewise
            `net.NetError`, `json.JsonError`, `time.TimeError`,
            `datetime.DateTimeError`, and `task.Stop`. A bare
            `FileError`, `NetError`, `JsonError`, `TimeError`, or
            `DateTimeError` becomes `file.Error` and the rest, and a
            program that binds no std.file gets `use std.file`; one that
            declares its own `FileError` keeps it. Inside the module that
            declares it, the set is plain `Error` (`Stop` too, in
            std.task; in each file of std.datetime). A `use
            std.file.FileError` is MANUAL, and a string or a test's
            expected output that holds an error as 0.5 printed it
            (`FileError.not_found`, `TimeError.range`) is CHECK.

  makers    static functions renamed, in this order, so that no call is
            rewritten twice (a call may span lines): `Random.new()` -> `Random.from_os()`, then
            `Random.seeded(` -> `Random.new(`; `x25519.Secret.new()` ->
            `x25519.Secret.random()`, then `Secret.of(` -> `Secret.new(`;
            `ChaCha20Poly1305.of(` and `XChaCha20Poly1305.of(` -> `.new(`;
            and `bigint.parse(s)` -> `bigint.BigInt.parse(s, base: 0)`,
            which reads a prefix as `bigint.parse` did (a call that gives
            `base:` keeps it; one that gives a second argument by
            position is MANUAL).

  subject   a module function whose first argument is now a method's
            self: `text.trim(s)` -> `s.trim()`, `text.split(line, ",")`
            -> `line.split(",")`, and likewise `contains`, `starts_with`,
            `ends_with`, `trim_start`, `trim_end`, `lines`, `words`,
            `chars`, `char_count`, `replace`, and `replace_first` of
            std.text (`stdtext.trim(s)` for `use std.text as stdtext`);
            renamed, `text.find(s, x)` -> `s.index_of(x)`, `find_last` ->
            `last_index_of`, `upper_case` and `lower_case` ->
            `ascii_upper` and `ascii_lower`, and `text.join(parts, sep)`
            -> `parts.join(sep)`; of a byte, `text.to_upper(b)` and
            `to_lower` -> `b.ascii_upper()` and `ascii_lower`, and
            `is_digit`, `is_alpha`, and `is_space` -> `is_ascii_digit`,
            `is_ascii_alpha`, and `is_ascii_space`, a literal made a byte
            (`text.is_digit('7')` -> `U8('7').is_ascii_digit()`); and
            `utf8.push_rune(!s, r)` -> `!s.append_rune(r)` and
            `utf8.runes(s)` -> `s.runes()`; of a List, an array, or a
            slice, `slices.contains(xs, x)` and `index_of` ->
            `xs.contains(x)` and `xs.index_of(x)`, `slices.reverse(!xs)`
            -> `!xs.reverse()`, `sort.sort(!xs)` -> `!xs.sort()`,
            `sort.sort_by(!xs, less)` -> `!xs.sort_with(less)`, and
            `sort.sort_by_key(!xs, key)` -> `!xs.sort_by(key)`, each
            call rewritten once; of a number, `math.abs(x)` ->
            `x.abs()`, and `math.floor(x)`, `ceil`, and `trunc` ->
            `x.floor()` and the rest, an integer literal made a Float
            (`math.floor(3)` -> `Float(3).floor()`).
            The first argument loses a leading `?`, which stays in front
            only on a place before a method whose result views it
            (`text.trim(?s)` -> `?s.trim()`), keeps a leading `!` in
            front, and is put in parentheses unless it is a name, a
            literal, or a chain of calls, fields, and indexes
            (`(a + b).trim()`, `(-3).abs()`). A call may span lines, and
            one in another's arguments moves too. A call with the wrong
            count of arguments, a first argument that moves, is named, or
            holds a comment, `text.trim` with no call, and a `use
            std.text.trim` are MANUAL.

  methods   methods renamed by a name no other std type declares, on
            any receiver, on its line or the line above (a chain written
            down the page, as Rig's lexer joins it: `rig tokens`, of the
            `rig` that $RIG names, else this checkout's, else the one on
            PATH): `z.instant()` -> `z.timestamp()`,
            `!xs.swap_remove(i)` -> `!xs.swap_remove_at(i)`, and
            `!m.put_new(k, v)` -> `!m.put_if_absent(k, v)` (a Map, a
            HashMap, or a shared.Map), and a float's `x.to_bits()` ->
            `x.bits()`. A program that
            declares a `fun`, a `sub`, or an enum variant of the old
            name, or uses a module of the run that does, or is a file of
            a directory module another file of which does, gets MANUAL at
            each call instead; a rewrite in a program that uses a module
            the run does not hold gets a CHECK, and so does `z.instant`
            with no call. A call on a module (`lib.instant()`) and an
            enum variant with no receiver (`.instant(3)`, `return
            .instant(3)`) are left.

  keywords  `header:` -> `aad:` in the arguments of `.seal(`, `.open(`,
            `.seal_into(`, and `.open_into(`, in a program that binds
            std.crypto; MANUAL in one that declares a `fun` or `sub` of
            one of those names.

  prelude   the enums `Os`, `Arch`, and `Feature`, which are std.target's
            now: a bare `Os` becomes `target.Os` (or `t.Os` for `use
            std.target as t`), and a program that binds no std.target
            gets `use std.target`. A program that declares its own `Os`
            keeps its own; std.target itself is left alone.

  uses      a `use` that the rules above left unread is removed (a `use
            std.math` whose `abs` calls all moved, say), with the
            blank line that set it apart.

Lines it prints besides the diff:

  MANUAL path:line: what  a change the tool cannot make
  CHECK path:line: what   a change it made that may need a second look:
                          one in a `fail` case of a `.rig.test` file
                          that gives its errors' positions, or in a
                          ```rig reject or ```rig pending block, say
"""
import difflib
import os
import re
import shutil
import subprocess
import sys
import tempfile

KINDS = (".rig", ".rig.tmpl", ".rig.test", ".md")
# Directories a directory PATH does not descend into: they record what
# was, and are migrated only when a PATH names them.
UNMIGRATED = (os.path.join("docs", "history"), os.path.join("docs", "releases"))

# ---------------------------------------------------------------- tables

# Rule `members`: a module's member or type, renamed, by module.
MEMBERS = {
    "std.http": {"ok": "text", "Type": "ContentType"},
    "std.crypto": {"ChaCha": "ChaCha20Poly1305", "XChaCha": "XChaCha20Poly1305", "random": "fill_random"},
    "std.task": {"workers": "set_worker_count"},
    "std.target": {"debug": "is_debug", "has": "has_feature"},
    "std.time": {"monotonic": "Stopwatch.start", "Monotonic": "Stopwatch"},
    "std.datetime": {"Instant": "Timestamp", "now": "Timestamp.now", "today": "Date.today"},
    "std.math": {"PI": "pi", "E": "e", "ln": "log"},
    "std.utf8": {"rune_after": "rune_at", "size": "len", "REPLACEMENT": "replacement"},
    "std.utf16": {"size": "len", "rune_from_pair": "decode_rune", "pair_from_rune": "encode_rune"},
    "std.unicode": {"VERSION": "version", "ID_VERSION": "id_version"},
}

# Rule `members`: a module's constant that became a literal, by module:
# `utf8.RUNE_SELF` -> `0x80`.
LITERALS = {
    "std.utf8": {"RUNE_SELF": "0x80"},
}

# Rule `makers`: (module, type, old, new, only a call with no argument),
# applied one after another, in this order.
MAKERS = [
    ("std.random", "Random", "new", "from_os", True),
    ("std.random", "Random", "seeded", "new", False),
    ("std.crypto.x25519", "Secret", "new", "random", True),
    ("std.crypto.x25519", "Secret", "of", "new", False),
    ("std.crypto", "ChaCha20Poly1305", "of", "new", False),
    ("std.crypto", "XChaCha20Poly1305", "of", "new", False),
]

# Rule `makers`: a module function that became a type's static function,
# with the keyword argument that keeps its old default:
# (module, old, type, keyword, value).
STATICS = [
    ("std.bigint", "parse", "BigInt", "base", "0"),
]

# Rule `errors`: an error set renamed, by module: old name -> (new name,
# whether a bare old name outside the module is the set's). `FileError`
# -> `Error`, so `file.Error`; a bare `Stop` is std.task's only inside it.
ERROR_SETS = {
    "std.file": {"FileError": ("Error", True)},
    "std.net": {"NetError": ("Error", True)},
    "std.json": {"JsonError": ("Error", True)},
    "std.task": {"Stop": ("Error", False)},
    "std.time": {"TimeError": ("Error", True)},
    "std.datetime": {"DateTimeError": ("Error", True)},
}

# Rule `subject`: a module function whose first argument is now the
# self of a method, `m.f(x, rest)` -> `x.g(rest)`, by module: old
# function -> (new method, the arguments the function takes, whether the
# result views its first argument[, the type a literal self is made as]).
# A `?` on a place before a method whose result views it stays in front,
# `?s.trim()`; any other `?` is dropped, and a `!` stays in front,
# `!xs.sort()`. A byte's methods are a `U8`'s, and a literal is not one
# (`'a'` is text, `55` an Int), so a literal self is made one: `U8(55)`.
TEXT_METHODS = {
    "contains": 2, "starts_with": 2, "ends_with": 2,
    "trim": 1, "trim_start": 1, "trim_end": 1,
    "split": 2, "lines": 1, "words": 1, "chars": 1,
    "replace": 3, "replace_first": 3, "char_count": 1,
}
TEXT_VIEWS = {"trim", "trim_start", "trim_end", "split", "lines", "words", "chars"}
TEXT_RENAMED = {
    "find": ("index_of", 2, False), "find_last": ("last_index_of", 2, False),
    "upper_case": ("ascii_upper", 1, False), "lower_case": ("ascii_lower", 1, False),
    "join": ("join", 2, False),
    "to_upper": ("ascii_upper", 1, False, "U8"), "to_lower": ("ascii_lower", 1, False, "U8"),
    "is_digit": ("is_ascii_digit", 1, False, "U8"), "is_alpha": ("is_ascii_alpha", 1, False, "U8"),
    "is_space": ("is_ascii_space", 1, False, "U8"),
}
SUBJECT_MOVES = {
    "std.text": {**{old: (old, n, old in TEXT_VIEWS) for old, n in TEXT_METHODS.items()}, **TEXT_RENAMED},
    "std.utf8": {"push_rune": ("append_rune", 2, False), "runes": ("runes", 1, True)},
    "std.slices": {"contains": ("contains", 2, False), "index_of": ("index_of", 2, False), "reverse": ("reverse", 1, False)},
    # One pass over the table, so `sort.sort_by` -> `sort_with` and
    # `sort.sort_by_key` -> `sort_by` never meet.
    "std.sort": {"sort": ("sort", 1, False), "sort_by": ("sort_with", 2, False), "sort_by_key": ("sort_by", 2, False)},
    # A number's methods; an integer literal is made a Float before a
    # Float's, `Float(3).floor()`.
    "std.math": {"abs": ("abs", 1, False), "floor": ("floor", 1, False, "Float"), "ceil": ("ceil", 1, False, "Float"), "trunc": ("trunc", 1, False, "Float")},
}

# Rule `methods`: a method renamed by a name no other std type declares,
# old -> new, rewritten on any receiver.
UNIQUE_METHODS = {
    "instant": "timestamp",
    "swap_remove": "swap_remove_at",
    "put_new": "put_if_absent",
    "to_bits": "bits",
}

# Rule `keywords`: (module a program must bind, methods, old keyword, new).
KEYWORDS = [
    ("std.crypto", ("seal", "open", "seal_into", "open_into"), "header", "aad"),
]

# Rule `prelude`: built-in names that moved into a module.
PRELUDE = {"Os": "std.target", "Arch": "std.target", "Feature": "std.target"}

# ---------------------------------------------------------- code and units

TEXT_BLOCKS = ('"""', "'''")


def code_mask(text, markdown, comments=None):
    """For each character of `text`, whether it is code: not in a
    string, a comment, or (in Markdown) outside a ```rig block. A
    template's text is not code and its `{...}` slots are; text in
    triple quotes and a template may run over several lines. Each
    character of a comment is marked in `comments` when it is given."""
    n = len(text)
    mask = [False] * n
    if not markdown:
        lex(text, 0, n, mask, comments)
        return mask
    i, block = 0, None
    while i <= n:
        end = text.find("\n", i)
        end = n if end < 0 else end
        line = text[i:end].strip()
        if line.startswith("```"):
            if block is not None:
                lex(text, block, i, mask, comments)
                block = None
            elif line[3:].strip().split(" ")[0] == "rig":
                block = end + 1
        i = end + 1
    if block is not None:
        lex(text, block, n, mask, comments)
    return mask


def lex(text, i, n, mask, comments=None, slot=False):
    """Marks the code of `text[i:n]`. In a template's slot it stops
    after the slot's closing brace, and returns where it stopped."""
    depth = 0
    while i < n:
        c = text[i]
        block = next((q for q in TEXT_BLOCKS if text.startswith(q, i)), None)
        if block:
            close = text.find(block, i + 3, n)
            i = n if close < 0 else close + 3
        elif c == "`":
            i = template(text, i + 1, n, mask, comments)
        elif c in "\"'":
            j = i + 1
            while j < n and text[j] != c and text[j] != "\n":
                j += 2 if c == '"' and text[j] == "\\" else 1
            i = j + 1
        elif c == "#":
            end = text.find("\n", i, n)
            end = n if end < 0 else end
            if comments is not None:
                comments[i:end] = [True] * (end - i)
            i = end
        elif slot and c == "}" and depth == 0:
            return i + 1
        else:
            if slot and c in "{}":
                depth += 1 if c == "{" else -1
            mask[i] = True
            i += 1
    return i


def template(text, i, n, mask, comments=None):
    """Skips a template's text from `i` to past its closing backtick,
    marking the code of its slots; returns where it stopped."""
    while i < n:
        c = text[i]
        if c == "\\":
            i += 2
        elif c == "`":
            return i + 1
        elif c == "{":
            i = lex(text, i + 1, n, mask, comments, slot=True)
        else:
            i += 1
    return i


def kind_of(path):
    if path.endswith(".md"):
        return "md"
    if path.endswith(".rig.test"):
        return "test"
    return "rig"


QUOTES = ("'''", '"""')
SHARED = -1


def unit_lines(lines, kind):
    """Each line's program, as an index: the whole of a `.rig` file is
    program 0; each ```rig block of Markdown, and each case of a
    `.rig.test` file, is one. None for a line of no program (a fence, a
    case's header and its result, a comment at a test file's margin);
    SHARED for a `use` at a test file's margin, which serves every case."""
    if kind == "rig":
        return [0] * len(lines)
    if kind == "test":
        return test_cases(lines)[0]
    out, current, inside = [], -1, False
    for line in lines:
        fence = line.lstrip()
        if fence.startswith("```"):
            if inside:
                inside = False
            elif fence[3:].strip().split(" ")[0] == "rig":
                inside = True
                current += 1
            out.append(None)
        else:
            out.append(current if inside else None)
    return out


def test_cases(lines):
    """A test file's programs (`unit_lines`), and the line of each case's
    header: case `i`'s header is the `i`th."""
    out, heads, k = [], [], 0
    while k < len(lines):
        line = lines[k]
        if line[:1] in ("", " ", "\t"):
            out.append(len(heads) - 1 if heads else None)
        elif line.startswith("#"):
            out.append(None)
        elif re.match(r"use[ \t]", line):
            out.append(SHARED)
        else:
            heads.append(k)
            out.append(None)
            head = line.rstrip()
            # A result that opens a text block, whose text starts on the
            # next line: an odd count of its quotes in the header, which
            # options may follow (a result of one line holds both of its
            # own).
            opened = next((q for q in QUOTES if head.count(q) % 2 == 1), None)
            if opened:
                k += 1
                while k < len(lines) and lines[k].rstrip() != opened:
                    out.append(None)
                    k += 1
                if k < len(lines):
                    out.append(None)
        k += 1
    return out, heads


# A line the rules leave alone ends with this comment.
KEEP = re.compile(r"#[ \t]*migrate:[ \t]*keep[ \t\r]*$")


class Source:
    """A file's text as the rules read it: its lines, where each starts,
    which characters are code, and each line's program."""

    def __init__(self, path, text):
        self.path, self.text, self.kind = path, text, kind_of(path)
        self.lines = text.split("\n")
        self.starts, at = [], 0
        for line in self.lines:
            self.starts.append(at)
            at += len(line) + 1
        self.comment = [False] * len(text)
        self.mask = code_mask(text, self.kind == "md", self.comment)
        self.unit = unit_lines(self.lines, self.kind)
        self.of = {}
        for k, u in enumerate(self.unit):
            self.of.setdefault(u, []).append(k)
        self.units = sorted(u for u in self.of if u is not None and u != SHARED)
        self.compiled, self.rebound, self.used = {}, {}, None
        self.kept = set()
        for k, line in enumerate(self.lines):
            m = KEEP.search(line)
            if m and self.comment[self.starts[k] + m.start()]:
                self.kept.add(k)

    def line_of(self, at):
        lo, hi = 0, len(self.starts) - 1
        while lo < hi:
            mid = (lo + hi + 1) // 2
            if self.starts[mid] <= at:
                lo = mid
            else:
                hi = mid - 1
        return lo

    def kept_between(self, start, end):
        """Whether a line of the statement `start` is in, through the one
        `end` is in, is kept: a call, or any bracketed span, that runs
        over lines is left whole when one of its lines is. Every rule's
        matches (`finditer`) and edits (`apply_edits`) ask this."""
        if not self.kept:
            return False
        first, last = self.statement(self.line_of(start)), self.statement(self.line_of(end))
        return any(k in self.kept for k in range(first[0], last[1] + 1))

    def statement(self, k):
        """The lines of the statement line `k` is in: from the line where
        its brackets open to the one where they close, in its program."""
        if not hasattr(self, "depth"):
            # The bracket depth of code at each line's start, 0 at each
            # program's first line.
            self.depth, d = [], 0
            for j, line in enumerate(self.lines):
                if j == 0 or self.unit[j] != self.unit[j - 1]:
                    d = 0
                self.depth.append(d)
                at = self.starts[j]
                for i, c in enumerate(line):
                    if c in "([{" and self.code(at + i):
                        d += 1
                    elif c in ")]}" and self.code(at + i):
                        d = max(d - 1, 0)
        first, last = self.brackets(k)
        # A line that starts with `.` and a name, deeper than the
        # statement above it, continues it: a chain written down the page.
        while self.chained(first):
            above = self.code_line(first, -1)
            if above is None or indent(self.lines[first]) <= indent(self.lines[self.brackets(above)[0]]):
                break
            first = self.brackets(above)[0]
        while True:
            below = self.code_line(last, 1)
            if below is None or not self.chained(below) or indent(self.lines[below]) <= indent(self.lines[first]):
                break
            last = self.brackets(below)[1]
        return first, last

    def brackets(self, k):
        """The lines from where the brackets open around line `k` to where
        they close."""
        first = k
        while first > 0 and self.depth[first] > 0 and self.unit[first - 1] == self.unit[first]:
            first -= 1
        last = k
        while last + 1 < len(self.lines) and self.depth[last + 1] > 0 and self.unit[last + 1] == self.unit[k]:
            last += 1
        return first, last

    def code_line(self, k, step):
        """The next line from `k` in direction `step` with code, in its
        program, or None."""
        j = k + step
        while 0 <= j < len(self.lines) and self.unit[j] == self.unit[k]:
            if code_text(self, j).strip():
                return j
            j += step
        return None

    def chained(self, k):
        """Whether line `k`, outside brackets, starts with `.` and a
        name, and is no match arm."""
        code = code_text(self, k)
        return self.depth[k] == 0 and re.match(r"[ \t]*\.[A-Za-z_]", code) is not None and self.code(self.starts[k] + indent(code)) and "=>" not in code

    def unit_at(self, at):
        return self.unit[self.line_of(at)]

    def code(self, at):
        return 0 <= at < len(self.mask) and self.mask[at]

    def body(self, u):
        """The indexes of program `u`'s own lines."""
        return self.of.get(u, [])

    def lines_of(self, u):
        """The indexes of program `u`'s lines, a test file's margin uses
        among them."""
        return sorted(self.body(u) + (self.body(SHARED) if u != SHARED else []))

    def finditer(self, pattern, u=None):
        """The matches of `pattern` that start in code, on a line not
        kept, in program `u` when one is given (whose lines run from its
        first to its last)."""
        rx = self.compiled.get(pattern) or self.compiled.setdefault(pattern, re.compile(pattern))
        if u is None:
            start, end = 0, len(self.text)
        else:
            lines = self.body(u)
            if not lines:
                return
            start, end = self.starts[lines[0]], self.starts[lines[-1]] + len(self.lines[lines[-1]])
        for m in rx.finditer(self.text, start, end):
            if self.code(m.start()) and (u is None or self.unit_at(m.start()) == u) and not self.kept_between(m.start(), m.end()):
                yield m


USE = re.compile(r"^([ \t]*)use[ \t]+(\w+(?:\.\w+)*)(?:[ \t]+as[ \t]+(\w+))?[ \t]*(?:#.*)?\r?$")


def uses(src, u):
    """The `use` lines of program `u`, a test file's margin ones among
    them, as (line index, module, the name it binds): std's modules and
    the program's own."""
    if src.used is None:
        src.used = {}
        for k, line in enumerate(src.lines):
            m = USE.match(line)
            if m and src.code(src.starts[k] + len(m.group(1))):
                src.used.setdefault(src.unit[k], []).append((k, m.group(2), m.group(3) or m.group(2).rsplit(".", 1)[-1]))
    own = src.used.get(u, [])
    return own + src.used.get(SHARED, []) if u != SHARED else own


def bindings(src, u):
    """The names program `u` binds to modules: name -> module."""
    return {name: module for _, module, name in uses(src, u)}


def taken(src, u, name, module):
    """What else program `u` gives `name`, which `use MODULE` would bind:
    another module, or a local, a constant, a parameter, or a function of
    its own. None when the name is free or MODULE's already. A rule that
    adds a `use` asks this first."""
    bound = bindings(src, u).get(name)
    if bound is not None and bound != module:
        return f"module `{bound}`"
    if bound is None and rebinds(src, u, name):
        return "a local, a constant, a parameter, a function, or a type of its own"
    return None


def home_module(path):
    """The std module a file of the standard library is part of: a file
    `std/x.rig` is `std.x`, and a file in the directory `std/a/b/` is
    part of `std.a.b`. None for any other file."""
    parts = os.path.normpath(os.path.abspath(path)).split(os.sep)
    if "std" not in parts or not path.endswith(".rig"):
        return None
    i = len(parts) - 1 - parts[::-1].index("std")
    root = os.sep.join(parts[:i + 1])
    if not os.path.exists(os.path.join(root, "prelude.rig")):
        return None
    rest = parts[i + 1:]
    names = rest[:-1] if len(rest) > 1 else [rest[0][:-len(".rig")]]
    return "std." + ".".join(names)


def rebinds(src, u, name):
    """Whether program `u` also takes `name` as a local, a constant, a
    parameter, a loop's or closure's binding, an `as` binding, or the
    name of a function or a type of its own."""
    if name not in src.rebound:
        n = re.escape(name)
        patterns = [
            r"(?m)^[ \t]*" + n + r"[ \t]*(?:=(?!=)|:(?!:)[^\n=]*=(?!=)|,)",
            r"\bfor[ \t]+(?:[\w \t]*,[ \t]*)?" + n + r"\b[^\n]*\bin\b",
            r"\|[ \t]*(?:[!?<]?\w+[ \t]*,[ \t]*)*[!?<]?" + n + r"[ \t]*(?:,[^|\n]*)?\|",
            r"\bas[ \t]+" + n + r"\b",
            r"(?m)^[ \t]*(?:pub[ \t]+)?(?:\w+[ \t]+)*(?:fun|sub)\b[^\n]*[(,][ \t]*" + n + r"[ \t]*:(?!:)",
            r"(?m)^[ \t]*(?:pub[ \t]+)?(?:\w+[ \t]+)*(?:fun|sub|enum|obj|type|api|error|actor)[ \t]+" + n + r"\b",
        ]
        found = set()
        for p in patterns:
            for m in src.finditer(p):
                if not USE.match(src.lines[src.line_of(m.start())]):
                    found.add(src.unit_at(m.start()))
        src.rebound[name] = found
    return u in src.rebound[name]


def apply_edits(src, edits):
    """`src`'s text with each (start, end, replacement) made, none
    overlapping, except one that touches a kept line."""
    text, out, last = src.text, [], 0
    for start, end, new in sorted(edits):
        if start < last or src.kept_between(start, end):
            continue
        out.append(text[last:start])
        out.append(new)
        last = end
    out.append(text[last:])
    return "".join(out)


# What may come before a closure's `|` in an argument: nothing, or a
# keyword, `less: |a, b| ...`.
CLOSURE_START = re.compile(r"\s*(?:\w+[ \t]*:(?!:)\s*)?")


def call_args(src, open_at):
    """The arguments of the call whose `(` is at `open_at`: where its
    `)` is, and each top-level argument's (start, end). Brackets are
    counted in code alone, across lines, and a closure's parameters,
    `|a, b|` at an argument's start, are one. None when it has no
    `)`."""
    text, depth, args, start = src.text, 0, [], open_at + 1
    i = open_at
    while i < len(text):
        c = text[i]
        if src.code(i):
            if c == "|" and depth == 1 and CLOSURE_START.fullmatch(text, start, i):
                k = i + 1
                while k < len(text) and not (text[k] == "|" and src.code(k)):
                    k += 1
                i = k
            elif c in "([{":
                depth += 1
            elif c in ")]}":
                depth -= 1
                if depth == 0:
                    # A trailing comma leaves no argument after it.
                    if any(not text[j].isspace() and not src.comment[j] for j in range(start, i)):
                        args.append((start, i))
                    return i, args
            elif c == "," and depth == 1:
                args.append((start, i))
                start = i + 1
        i += 1
    return None


KEYWORD_ARG = re.compile(r"\s*(\w+)[ \t]*:(?!:)")


def keyword_of(src, arg):
    m = KEYWORD_ARG.match(src.text, arg[0])
    return (m.group(1), m.start(1)) if m and m.end() <= arg[1] else (None, None)


def note(notes, kind, src, at, what):
    notes.append(f"{kind} {src.path}:{src.line_of(at) + 1}: {what}")


def aliases(src, u, module):
    return [a for a, m in bindings(src, u).items() if m == module]


# ----------------------------------------------------------------- rules


def members(path, text, notes):
    """`A.old` -> `A.new` for each module member or type renamed, and
    `A.old` -> a literal for each constant that became one (LITERALS)."""
    src = Source(path, text)
    edits = []
    for u in src.units:
        for alias, module in bindings(src, u).items():
            table = MEMBERS.get(module, {})
            literals = LITERALS.get(module, {})
            if not table and not literals:
                continue
            checked = rebinds(src, u, alias)
            pattern = r"(?<![\w.@$])" + re.escape(alias) + r"\.(" + "|".join(map(re.escape, {**table, **literals})) + r")\b"
            for m in src.finditer(pattern, u):
                old = m.group(1)
                if old in literals:
                    edits.append((m.start(), m.end(1), literals[old]))
                    if checked:
                        note(notes, "CHECK", src, m.start(), f"`{literals[old]}` is std's `{alias}.{old}` only where no local or parameter `{alias}` is in scope")
                    continue
                new = table[old]
                edits.append((m.start(1), m.end(1), new))
                if checked:
                    note(notes, "CHECK", src, m.start(), f"`{alias}.{new}` is std's only where no local or parameter `{alias}` is in scope")
    # A `use std.M.member` binds no member: say what to write instead.
    for k, line in enumerate(src.lines):
        m = USE.match(line)
        if not m or not src.code(src.starts[k] + len(m.group(1))) or k in src.kept:
            continue
        module, _, last = m.group(2).rpartition(".")
        if last in MEMBERS.get(module, {}):
            note(notes, "MANUAL", src, src.starts[k], f"`use {m.group(2)}` names no module: write `use {module}`, then `{module.rsplit('.', 1)[1]}.{MEMBERS[module][last]}`")
        elif last in LITERALS.get(module, {}):
            note(notes, "MANUAL", src, src.starts[k], f"`use {m.group(2)}` names no module, and `{last}` is gone: write `{LITERALS[module][last]}`")
    return apply_edits(src, edits)


def errors(path, text, notes):
    """The error sets' names: a qualified use, `file.FileError` ->
    `file.Error` by ERROR_SETS; a bare one -> `<alias>.Error`, with the
    `use` the program then needs; `Error` in the module that declares it;
    MANUAL for a member import."""
    src = Source(path, text)
    home = home_module(path)
    edits, adds = [], {}
    for u in src.units:
        bound = bindings(src, u)
        for alias, module in list(bound.items()):
            table = ERROR_SETS.get(module)
            if not table:
                continue
            checked = rebinds(src, u, alias)
            pattern = r"(?<![\w.@$])" + re.escape(alias) + r"\.(" + "|".join(map(re.escape, table)) + r")\b"
            for m in src.finditer(pattern, u):
                new = table[m.group(1)][0]
                edits.append((m.start(1), m.end(1), new))
                if checked:
                    note(notes, "CHECK", src, m.start(), f"`{alias}.{new}` is std's only where no local or parameter `{alias}` is in scope")
        for module, table in ERROR_SETS.items():
            for old, (new, bare) in table.items():
                if home != module and (not bare or declares(src, u, old)):
                    continue
                hits = list(src.finditer(r"(?<![\w.@$])" + re.escape(old) + r"\b", u))
                if not hits:
                    continue
                if home == module:
                    edits.extend((m.start(), m.end(), new) for m in hits)
                    continue
                alias = next((a for a, m in bound.items() if m == module), None)
                if alias is None:
                    alias = module.rsplit(".", 1)[1]
                    other = taken(src, u, alias, module)
                    if other:
                        note(notes, "MANUAL", src, hits[0].start(), f"`{old}` is `{alias}.{new}` of `use {module}`, and this program gives `{alias}` to {other}: add `use {module} as other`, then write `other.{new}`")
                        continue
                    adds.setdefault(u, []).append(module)
                    bound[alias] = module
                checked = rebinds(src, u, alias)
                for m in hits:
                    edits.append((m.start(), m.end(), f"{alias}.{new}"))
                    if checked:
                        note(notes, "CHECK", src, m.start(), f"`{alias}.{new}` is std's only where no local or parameter `{alias}` is in scope")
    # A `use std.M.Name` of a renamed set binds no module.
    for k, line in enumerate(src.lines):
        m = USE.match(line)
        if not m or not src.code(src.starts[k] + len(m.group(1))) or k in src.kept:
            continue
        module, _, last = m.group(2).rpartition(".")
        if last in ERROR_SETS.get(module, {}):
            note(notes, "MANUAL", src, src.starts[k], f"`use {m.group(2)}` names no module: write `use {module}`, then `{module.rsplit('.', 1)[1]}.{ERROR_SETS[module][last][0]}`")
    shown_text(src, notes)
    text = apply_edits(src, edits)
    for u in sorted(adds, reverse=True):
        for module in adds[u]:
            text = add_use(Source(path, text), u, module)
    return text


# An error as 0.5 printed it: what a string, or a test's expected output,
# may still hold.
SHOWN = re.compile(r"(?<![\w.])(FileError|NetError|JsonError|Stop|TimeError|DateTimeError)\.(\w+)")


def shown_text(src, notes):
    """A CHECK line for each string, or expected output of a `.rig.test`
    case, that holds an error as 0.5 printed it (`FileError.not_found`),
    which the rules do not rewrite: 0.6 prints `file.Error.not_found`."""
    sets = {old: module for module, table in ERROR_SETS.items() for old in table}
    for m in SHOWN.finditer(src.text):
        at, k = m.start(), src.line_of(m.start())
        if src.code(at) or src.comment[at] or k in src.kept:
            continue
        if src.kind == "md" and src.unit[k] is None:
            continue
        old, member = m.group(1), m.group(2)
        if old == "Stop" and member not in ("canceled", "timeout", "panicked"):
            continue
        module = sets[old].rsplit(".", 1)[1]
        note(notes, "CHECK", src, at, f"`{old}.{member}` is how 0.5 printed the error; 0.6 prints `{module}.Error.{member}`")


def makers(path, text, notes):
    """Static functions renamed, one rule after another, so that
    `Random.new()` -> `Random.from_os()` comes before `Random.seeded(` ->
    `Random.new(`; then module functions that became static ones."""
    for module, owner, old, new, empty in MAKERS:
        src = Source(path, text)
        edits = []
        for u in src.units:
            for alias in aliases(src, u, module):
                checked = rebinds(src, u, alias)
                pattern = r"(?<![\w.@$])" + re.escape(alias) + r"[ \t]*\.[ \t]*" + re.escape(owner) + r"[ \t]*\.[ \t]*(" + re.escape(old) + r")[ \t]*(\()"
                for m in src.finditer(pattern, u):
                    found = call_args(src, m.start(2))
                    if empty and (found is None or found[1]):
                        continue
                    edits.append((m.start(1), m.end(1), new))
                    if checked:
                        note(notes, "CHECK", src, m.start(), f"`{alias}.{owner}.{new}` is std's only where no local or parameter `{alias}` is in scope")
        text = apply_edits(src, edits)
    for module, old, owner, keyword, value in STATICS:
        src = Source(path, text)
        edits = []
        for u in src.units:
            for alias in aliases(src, u, module):
                checked = rebinds(src, u, alias)
                pattern = r"(?<![\w.@$])" + re.escape(alias) + r"\.(" + re.escape(old) + r")[ \t]*(\()"
                for m in src.finditer(pattern, u):
                    found = call_args(src, m.start(2))
                    if found is None:
                        note(notes, "MANUAL", src, m.start(), f"the call `{alias}.{old}(` has no `)` the tool can find: write `{alias}.{owner}.{old}(..., {keyword}: {value})`")
                        continue
                    close, args = found
                    if len(args) > 1 and keyword_of(src, args[1])[0] is None:
                        note(notes, "MANUAL", src, m.start(), f"`{alias}.{old}` is given a second argument by position: write `{alias}.{owner}.{old}(s, {keyword}: ...)`")
                        continue
                    edits.append((m.start(1), m.end(1), f"{owner}.{old}"))
                    if args and not any(keyword_of(src, a)[0] == keyword for a in args):
                        # After the last argument, less the spaces and
                        # comments after it.
                        end = args[-1][1]
                        while end > args[-1][0] and (src.text[end - 1].isspace() or src.comment[end - 1]):
                            end -= 1
                        edits.append((end, end, f", {keyword}: {value}"))
                    if checked:
                        note(notes, "CHECK", src, m.start(), f"`{alias}.{owner}.{old}` is std's only where no local or parameter `{alias}` is in scope")
        text = apply_edits(src, edits)
    return text


def subject(path, text, notes):
    """The subject move: `A.f(first, rest...)` -> `recv.g(rest...)` by
    SUBJECT_MOVES, where `A` is bound to the module. `recv` is `first`
    less a leading `?`, which stays in front only before a method whose
    result views it, on a place (`?s.trim()`) or a chain after its root
    (`?r.get().split(",")`; CHECK when the root is a call), and a slice
    gets (`?w[1..].trim()`, `(?mk()[1..]).trim()`); and a leading `!`, which
    stays in front (`!xs.sort()`); it is in parentheses unless it is a
    name, a literal, or a chain of calls, fields, and indexes. A call may
    span lines, and one inside another's arguments moves too. A call
    given the wrong count of arguments, a first argument that moves
    (`<s`), is named, or holds a comment, and `A.f` with no call are
    MANUAL."""
    if not SUBJECT_MOVES:
        return text
    src = Source(path, text)
    sites = {}
    for u in src.units:
        for alias, module in bindings(src, u).items():
            table = SUBJECT_MOVES.get(module)
            if not table:
                continue
            checked = rebinds(src, u, alias)
            # Not a field (`e.text.trim`), but after a range's `..`.
            pattern = r"(?<![\w@$])(?:(?<=\.\.)|(?<!\.))" + re.escape(alias) + r"[ \t]*\.[ \t]*(" + "|".join(map(re.escape, table)) + r")\b"
            for m in src.finditer(pattern, u):
                old = m.group(1)
                new, arity, views = table[old][:3]
                site = subject_site(src, m, alias, old, new, arity, views, checked, notes)
                if site:
                    site["make"] = table[old][3] if len(table[old]) > 3 else None
                    sites[m.start()] = site
    # A `use std.text.trim` binds no member.
    for k, line in enumerate(src.lines):
        m = USE.match(line)
        if not m or not src.code(src.starts[k] + len(m.group(1))) or k in src.kept:
            continue
        module, _, last = m.group(2).rpartition(".")
        if last in SUBJECT_MOVES.get(module, {}):
            new = SUBJECT_MOVES[module][last][0]
            note(notes, "MANUAL", src, src.starts[k], f"`use {m.group(2)}` names no module: `{last}` is a method now, `x.{new}(...)`; drop the `use`")
    if not sites:
        return text

    def render(a, b):
        """`text[a:b]` with each move in it made, a move inside another's
        arguments too."""
        out, i = [], a
        for at in sorted(k for k in sites if a <= k < b):
            if at < i:
                continue
            site = sites[at]
            if site["end"] > b:
                continue
            out.append(text[i:at])
            out.append(moved(site))
            i = site["end"]
        out.append(text[i:b])
        return "".join(out)

    def moved(site):
        recv = render(*site["recv"])
        if recv.startswith("?") and simple(recv[1:]):
            # A move inside this one's self, `text.trim(text.trim(?s))`:
            # its `?` stays in front while each result views the last.
            recv = recv if site["views"] else recv[1:]
        elif site["make"] == "Float":
            # An integer literal is a Float only where a Float is
            # written: as a Float's self, it is made one, `Float(3).floor()`.
            if INTEGER.fullmatch(recv):
                recv = "Float(" + recv + ")"
            elif not simple(recv):
                recv = "(" + recv + ")"
        elif site["make"] and (literal_end(recv, 0) == len(recv) if recv[:1] in "\"'" else NUMBER.fullmatch(recv)):
            # A literal is a byte only where a byte is written: as a
            # byte's self, it is made one, `U8(55).is_ascii_digit()`.
            recv = site["make"] + "(" + recv + ")"
        elif recv.startswith("`") and literal_end(recv, 0) == len(recv):
            # A template is text only where text is written: as a self,
            # it is made a String.
            recv = "String(" + recv + ")"
        elif site["wrap"]:
            recv = "(?" + recv + ")"
        elif not simple(recv):
            recv = "(" + recv + ")"
        rest = render(*site["rest"]).lstrip(" \t\r\n") if site["rest"] else ""
        return site["sigil"] + recv + "." + site["new"] + "(" + rest + ")"

    return render(0, len(text))


def subject_site(src, m, alias, old, new, arity, views, checked, notes):
    """The move of the call `m` starts: its sigil, the spans of its self
    and its other arguments, and where it ends; None (with a MANUAL line
    when the tool cannot make it) when it is left."""
    text = src.text
    j = m.end()
    while j < len(text) and text[j] in " \t":
        j += 1
    call = f"`{alias}.{old}`"
    if j >= len(text) or text[j] != "(" or not src.code(j):
        note(notes, "MANUAL", src, m.start(), f"{call} is a method of its first argument now, `x.{new}(...)`: call it so")
        return None
    found = call_args(src, j)
    if found is None:
        note(notes, "MANUAL", src, m.start(), f"the call {call}( has no `)` the tool can find: write `x.{new}(...)`")
        return None
    close, args = found
    if src.kept_between(m.start(), close):
        return None
    counts = arity if isinstance(arity, tuple) else (arity,)
    if len(args) not in counts:
        # With the alias also a local, it is the local's method.
        if not checked:
            note(notes, "MANUAL", src, m.start(), f"{call} is given {len(args)} argument{'s' if len(args) != 1 else ''}, and std's takes {' or '.join(map(str, counts))}: write `x.{new}(...)`")
        return None
    a, b = args[0]
    while a < b and text[a].isspace():
        a += 1
    while b > a and text[b - 1].isspace():
        b -= 1
    if any(src.comment[a:b]) or keyword_of(src, (a, b))[0] is not None or text[a] == "<":
        note(notes, "MANUAL", src, m.start(), f"{call}'s first argument is its self now, `x.{new}(...)`, and the tool moves only one that is not named, moved, or commented")
        return None
    sigil = ""
    if text[a] == "!" and text[a + 1:a + 2] != "=":
        sigil, a = "!", a + 1
    elif text[a] == "?" and text[a + 1:a + 2] != "?" and simple(text[a + 1:b]):
        # A `?` before more than one operand, `?a if c else ?b`, or
        # before `o?`, stays with them, in parentheses.
        a += 1
        if views and place(text[a:b]):
            sigil = "?"
        elif views and not range_slice(text[a:b]) and root_end(text[a:b]) < b - a:
            # A chain whose result may view a place, `?r.get().split(",")`,
            # `?at(?r).name.trim()`, keeps its `?`; one from a call's
            # result, a temporary, may not want it.
            sigil = "?"
            if text[a + root_end(text[a:b]) - 1] == ")":
                note(notes, "CHECK", src, m.start(), f"`?{text[a:b]}.{new}(...)` keeps the `?` of a view of what the call gives: drop it if the call's result is a temporary")
    # A slice of a String is a view only with its `?`, `?t[1..]`, which
    # an argument did not need; a slice of a temporary takes it in
    # parentheses, `(?mk()[1..]).trim()`.
    wrap = False
    if not sigil and range_slice(text[a:b]):
        if place(text[a:b]):
            sigil = "?"
        elif simple(text[a:b]):
            wrap = True
    if sigil == "!" and not place(text[a:b]):
        note(notes, "MANUAL", src, m.start(), f"{call} writes its first argument, which is its self now: write `!x.{new}(...)` on a place")
        return None
    if text[a:b] == "@":
        note(notes, "MANUAL", src, m.start(), f"{call}'s first argument is its self now: write `@{new}(...)` or name the value")
        return None
    if checked:
        note(notes, "CHECK", src, m.start(), f"`{alias}.{old}(...)` is std's only where no local or parameter `{alias}` is in scope")
    rest = (args[1][0], close) if len(args) > 1 else None
    return {"sigil": sigil, "recv": (a, b), "rest": rest, "new": new, "views": views, "wrap": wrap, "end": close + 1}


NAME = re.compile(r"[@$]?[A-Za-z_]\w*|@")
NUMBER = re.compile(r"0[xob][0-9A-Fa-f_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?")
# An integer literal, or its negation.
INTEGER = re.compile(r"-?[ \t]*(?:0[xob][0-9A-Fa-f_]+|\d[\d_]*)")


def literal_end(t, i):
    """Where the string, byte, or template literal at `t[i]` ends, or
    None when none starts there."""
    for q in TEXT_BLOCKS:
        if t.startswith(q, i):
            k = t.find(q, i + 3)
            return None if k < 0 else k + 3
    c = t[i]
    if c in "\"'":
        j = i + 1
        while j < len(t) and t[j] != c:
            j += 2 if t[j] == "\\" else 1
        return j + 1 if j < len(t) else None
    if c == "`":
        j = i + 1
        while j < len(t):
            if t[j] == "\\":
                j += 2
            elif t[j] == "`":
                return j + 1
            elif t[j] == "{":
                j = bracket_end(t, j, "{", "}")
                if j is None:
                    return None
            else:
                j += 1
    return None


def bracket_end(t, i, open_, close):
    """Past the bracket that closes the one at `t[i]`, strings and
    templates skipped; None when none does."""
    depth, j = 0, i
    while j < len(t):
        c = t[j]
        end = literal_end(t, j) if c in "\"'`" else None
        if end is not None:
            j = end
            continue
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
            if depth == 0:
                return j + 1
        j += 1
    return None


def chain(t, calls):
    """Where a name, a literal, or a bracketed expression at the start
    of `t`, and the chain of fields, indexes, and (with `calls`) calls
    after it, ends; None when `t` starts with none."""
    m = NAME.match(t) or NUMBER.match(t)
    if m:
        i = m.end()
    elif t[:1] in "\"'`":
        i = literal_end(t, 0)
    elif t[:1] in "([" and calls:
        i = bracket_end(t, 0, t[0], ")]"[t[0] == "["])
    else:
        return None
    while i is not None and i < len(t):
        if t[i] == "." and NAME.match(t, i + 1) and t[i + 1] not in "@$":
            i = NAME.match(t, i + 1).end()
        elif t[i] == "[" or t[i] == "(" and calls:
            i = bracket_end(t, i, t[i], "]" if t[i] == "[" else ")")
        else:
            break
    return i


def range_slice(t):
    """Whether `t` ends in a slice, `[1..]`."""
    return t.endswith("]") and ".." in t[t.rfind("["):]


def root_end(t):
    """Where the root of the chain `t` ends: a name and a call of it, a
    number, a literal, or a bracketed expression."""
    m = NAME.match(t) or NUMBER.match(t)
    if m:
        i = m.end()
        if t[i:i + 1] == "(":
            i = bracket_end(t, i, "(", ")") or len(t)
        return i
    if t[:1] in "\"'`":
        return literal_end(t, 0) or len(t)
    if t[:1] in "([":
        return bracket_end(t, 0, t[0], ")]"[t[0] == "["]) or len(t)
    return len(t)


def simple(t):
    """Whether `t` needs no parentheses before `.method(`: a name, a
    literal, or a chain of calls, fields, and indexes."""
    return bool(t) and chain(t, True) == len(t)


def place(t):
    """Whether `t` is a place: a name, or a chain of its fields and
    indexes."""
    return bool(t) and (NAME.match(t) is not None) and chain(t, False) == len(t)


# Words after which a `.name(` has no receiver: an enum variant follows.
NO_RECEIVER = {"return", "break", "continue", "and", "or", "not", "in", "if", "else", "while", "match", "catch", "try", "defer", "errdefer", "is", "as", "of", "then", "for", "loop", "yield"}
# A statement whose line starts with one of these opens a block: a deeper
# line after it is its body, not a chain that continues it.
OPENS = {"fun", "sub", "if", "else", "while", "for", "loop", "match", "obj", "enum", "error", "api", "actor", "test", "fail", "code", "defer", "errdefer", "unique", "static", "select"}

# What the run's files declare, which `methods` reads (`survey`): each
# module name a file of the run answers to (its stem, and the directory
# a module of several files is), and for each, the old method names a
# file of it declares, with the file. None when no survey was made.
RUN = None


def survey(paths):
    """What the files of the run declare: RUN."""
    seen, declared, programs, texts = set(), {}, set(), {}
    for path in files(paths):
        if not path.endswith(".rig"):
            continue
        with open(path, newline="") as f:
            texts[path] = f.read().replace("\r\n", "\n")
        # A directory is a program's, not a module's, when a file of it
        # declares `sub main` or uses a module found in it (SPEC, "rig
        # check").
        here = os.path.dirname(os.path.abspath(path))
        if re.search(r"(?m)^[ \t]*(?:pub[ \t]+)?sub[ \t]+main\b", texts[path]):
            programs.add(here)
        for m in re.finditer(r"(?m)^[ \t]*use[ \t]+(\w+)", texts[path]):
            if os.path.exists(os.path.join(here, m.group(1) + ".rig")) or os.path.isdir(os.path.join(here, m.group(1))):
                programs.add(here)
    for path, text in texts.items():
        here = os.path.dirname(os.path.abspath(path))
        names = {os.path.basename(path)[:-len(".rig")], os.path.basename(here)}
        seen |= names
        olds = [old for old in UNIQUE_METHODS if re.search(r"\b" + re.escape(old) + r"\b", text)]
        if not olds:
            continue
        src = Source(path, text)
        for old in olds:
            if declares_fun(src, None, old) or declares_variant(src, None, old):
                for n in names:
                    declared.setdefault(n, {}).setdefault(old, []).append(path)
    return {"seen": seen, "declared": declared, "programs": programs}


def siblings_declare(path, old):
    """A file of `path`'s directory module, other than `path`, that
    declares `old`, which `path` sees with no `use`; None when there is
    none, or the directory is a program's."""
    if RUN is None or not path.endswith(".rig"):
        return None
    here = os.path.dirname(os.path.abspath(path))
    if here in RUN["programs"]:
        return None
    for other in RUN["declared"].get(os.path.basename(here), {}).get(old, []):
        if other != path and os.path.dirname(os.path.abspath(other)) == here:
            return other
    return None


def code_text(src, k):
    """Line `k`'s code, less a comment at its end."""
    line, at = src.lines[k], src.starts[k]
    end = len(line)
    for i in range(len(line)):
        if src.comment[at + i]:
            end = i
            break
    return line[:end].rstrip(" \t\r")


def indent(line):
    return len(line) - len(line.lstrip(" \t"))


def receiver_before(src, dot):
    """The code just before the `.` at `dot` that a call there is made
    on, through the end of its receiver; None when it has none (an enum
    variant). On the dot's line, the text before it. A dot that starts
    its line: inside brackets, the code before it past the line break;
    outside, the line above when this line continues its statement, a
    chain written down the page (deeper than a complete statement that
    opens no block, not a match arm)."""
    k = src.line_of(dot)
    before = src.text[src.starts[k]:dot].rstrip(" \t")
    if before:
        return before
    src.statement(k)
    if src.depth[k] > 0:
        j = dot - 1
        while j >= 0 and (src.text[j].isspace() or src.comment[j]):
            j -= 1
        return src.text[src.starts[src.line_of(j)]:j + 1] if j >= 0 else None
    if "=>" in code_text(src, k):
        return None
    u, above, j = src.unit[k], None, k - 1
    while j >= 0 and src.unit[j] == u:
        code = code_text(src, j).strip()
        if code and above is None:
            above = j
        if code and not code.startswith("."):
            break
        j -= 1
    if above is None or j < 0 or src.unit[j] != u:
        return None
    first = src.statement(j)[0]
    if indent(src.lines[k]) <= indent(src.lines[first]):
        return None
    for i in range(first, j + 1):
        words = re.findall(r"[A-Za-z_]\w*", code_text(src, i))
        if words and (words[0] if words[0] != "pub" or len(words) == 1 else words[1]) in OPENS or "match" in words:
            return None
    last = code_text(src, j)
    if last.endswith(("|", "=>", "=", ",", ":", "->")):
        return None
    return code_text(src, above)


# The tokens a receiver ends with, as `rig tokens` names them; a string's
# are `string_*`.
RECEIVES = {"ident", "rparen", "rbracket", "rbrace", "question", "not_sym", "integer", "float", "char", "tpl_tail"}
RECORD = re.compile(r" *(\d+) (\d+):(\d+) +(\w+) \"")


def rig_binary():
    """The `rig` whose lexer `methods` reads: $RIG, else this checkout's
    bin/rig, else the one on PATH; None when there is none."""
    if os.environ.get("RIG"):
        return os.environ["RIG"]
    own = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "bin", "rig"))
    return own if os.access(own, os.X_OK) else shutil.which("rig")


def unit_tokens(src, u):
    """For program `u`, what Rig's lexer puts before each `.` token, by
    the dot's offset in `src`: (category, text), or None for a dot that
    starts a line the lexer does not join to the one above (an indent or
    a newline before it: an enum variant, a block's first line). A dot
    past where the lexer stopped is absent. Empty without a `rig`."""
    if not hasattr(src, "tokens"):
        src.tokens = {}
    if u in src.tokens:
        return src.tokens[u]
    found = src.tokens[u] = {}
    rig, lines = rig_binary(), src.body(u)
    if not rig or not lines:
        return found
    span = range(lines[0], lines[-1] + 1)
    body = [src.lines[k] if src.unit[k] == u else "" for k in span]
    cut = min((indent(line) for line in body if line.strip()), default=0)
    fd, path = tempfile.mkstemp(suffix=".rig")
    try:
        with os.fdopen(fd, "w", newline="") as f:
            f.write("\n".join(line[cut:] for line in body))
        out = subprocess.run([rig, "tokens", path], capture_output=True).stdout.decode("utf-8", "replace")
    finally:
        os.unlink(path)
    toks, at = [], 0
    while True:
        m = RECORD.match(out, at)
        if not m or int(m.group(1)) != len(toks):
            break
        nxt = out.find(f"\n{len(toks) + 1:4} ", m.end())
        end = len(out) - 1 if nxt < 0 else nxt
        toks.append((m.group(4), int(m.group(2)), int(m.group(3)), out[m.end():end - 1]))
        if nxt < 0:
            break
        at = nxt + 1
    for i, (cat, line, col, text) in enumerate(toks):
        if cat != "dot" or text != "." or line > len(body):
            continue
        dot = src.starts[span[line - 1]] + cut + col - 1
        prev = toks[i - 1] if i else None
        found[dot] = None if prev is None or prev[0] in ("indent", "newline", "outdent") else (prev[0], prev[3])
    return found


def call_receiver(src, dot, modules, u=None):
    """Whether the `.` at `dot` follows a receiver that is a value: not
    none (an enum variant, a block's first line, or a keyword before
    one), and not a name the program's `use` binds (a module's
    function). Rig's lexer decides (`rig tokens`); where it cannot, the
    text around the dot does."""
    toks = unit_tokens(src, u) if u is not None else {}
    if dot in toks:
        prev = toks[dot]
        if prev is None or not (prev[0] in RECEIVES or prev[0].startswith("string")):
            return False
        return not (prev[0] == "ident" and prev[1] in modules)
    before = receiver_before(src, dot)
    if not before or before[-1] not in ")]}?!@\"'`" and not (before[-1].isalnum() or before[-1] == "_"):
        return False
    name = re.search(r"(?<![\w.@$])[A-Za-z_]\w*$", before)
    return not (name and (name.group() in modules or name.group() in NO_RECEIVER))


def methods(path, text, notes):
    """Methods renamed by a name no other std type declares: `x.old(` ->
    `x.new(` by UNIQUE_METHODS, whatever `x` is, on its line or the line
    above (a chain written down the page). A program that declares a
    `fun`, a `sub`, or an enum variant of the old name gets MANUAL at each
    call instead, and so does one that uses a module of the run that
    declares one; a rewrite in a program that uses a module the run does
    not hold gets a CHECK. A call on a name the program's `use` binds is
    a module's function, and `.old(` with no receiver an enum variant:
    both are left. `x.old` with no call is a CHECK."""
    if not UNIQUE_METHODS:
        return text
    src = Source(path, text)
    edits = []
    olds = "|".join(map(re.escape, UNIQUE_METHODS))
    calls = r"\.[ \t]*(" + olds + r")[ \t]*\("
    values = r"\.[ \t]*(" + olds + r")\b(?![ \t]*(?:\(|:(?!:)|=(?!=)))"
    for u in src.units:
        modules = bindings(src, u)
        own = {old for old in UNIQUE_METHODS if declares_fun(src, u, old) or declares_variant(src, u, old)}
        theirs, unknown = {}, []
        for module in sorted(set(modules.values())):
            if module.startswith("std."):
                continue
            last = module.rsplit(".", 1)[-1]
            if RUN is None or last not in RUN["seen"]:
                unknown.append(module)
            for old, where in (RUN or {"declared": {}})["declared"].get(last, {}).items():
                theirs.setdefault(old, (f"module `{module}`", where[0]))
        for old in UNIQUE_METHODS:
            other = siblings_declare(path, old)
            if other and old not in theirs:
                theirs[old] = ("this file's directory module", other)
        for m in src.finditer(calls, u):
            if in_declaration(src, m.start()) or not call_receiver(src, m.start(), modules, u):
                continue
            old = m.group(1)
            new = UNIQUE_METHODS[old]
            article = "an" if old[0] in "aeiou" else "a"
            if old in own:
                note(notes, "MANUAL", src, m.start(1), f"`.{old}()` is `.{new}()` on std's types, and this program declares {article} `{old}` of its own: rename it where the call is std's")
                continue
            if old in theirs:
                module, where = theirs[old]
                note(notes, "MANUAL", src, m.start(1), f"`.{old}()` is `.{new}()` on std's types, and {module} ({where}) declares {article} `{old}` of its own: rename it where the call is std's")
                continue
            edits.append((m.start(1), m.end(1), new))
            if unknown:
                note(notes, "CHECK", src, m.start(1), f"`.{new}()` is std's `.{old}()` renamed; module `{unknown[0]}` is not among the files migrated, and if it declares {article} `{old}` of its own, this call may be its")
        for m in src.finditer(values, u):
            old = m.group(1)
            if old in own or old in theirs or in_declaration(src, m.start()) or not call_receiver(src, m.start(), modules, u):
                continue
            note(notes, "CHECK", src, m.start(1), f"`.{old}` with no call is `.{UNIQUE_METHODS[old]}` on std's types: write `.{UNIQUE_METHODS[old]}` if the value is std's")
    return apply_edits(src, edits)


def keywords(path, text, notes):
    """A keyword argument renamed in the calls of some methods, in a
    program that binds their module."""
    src = Source(path, text)
    edits = []
    for module, names, old, new in KEYWORDS:
        pattern = r"\.(" + "|".join(names) + r")[ \t]*(\()"
        for u in src.units:
            if not aliases(src, u, module):
                continue
            own = [n for n in names if declares_fun(src, u, n)]
            for m in src.finditer(pattern, u):
                found = call_args(src, m.start(2))
                if found is None:
                    continue
                for a in found[1]:
                    name, at = keyword_of(src, a)
                    if name != old:
                        continue
                    if own:
                        note(notes, "MANUAL", src, at, f"`{old}:` is `{new}:` on std's `{m.group(1)}`, and this program declares a `{own[0]}` of its own: rename it where the call is std's")
                        continue
                    edits.append((at, at + len(old), new))
    return apply_edits(src, edits)


# The head of a `fun` or `sub` declaration up to its name, which may be
# a method of a type written out, `fun Pool.put_new(` or
# `sub Vec[T].swap_remove(`.
DECL_HEAD = r"(?:fun|sub)[ \t]+(?:\w+(?:\[[^\]\n]*\])?[ \t]*\.[ \t]*)?"


def declares_fun(src, u, name):
    """Whether program `u` declares a `fun` or `sub` named `name`, such
    as a method of its own type, in its body or written out
    (`fun Pool.put_new(`), which a rule for std's of that name must
    leave alone."""
    n = re.escape(name)
    return any(True for _ in src.finditer(r"(?m)^[ \t]*(?:pub[ \t]+)?(?:\w+[ \t]+)*" + DECL_HEAD + n + r"\b", u))


def in_declaration(src, at):
    """Whether the `.name` at `at` is the name of a method declaration
    written out, `fun Pool.put_new(`, and not a call."""
    line = src.text[src.text.rfind("\n", 0, at) + 1:at]
    return re.search(r"(?:^|[ \t])(?:fun|sub)[ \t]+\w+(?:\[[^\]\n]*\])?[ \t]*$", line) is not None


def declares_variant(src, u, name):
    """Whether program `u` (the whole file for None) declares an enum
    variant `name`: in an enum's body, a line of the name alone, or with
    its payload's types."""
    variant = re.compile(re.escape(name) + r"[ \t]*(?:\([^\n]*\))?")
    head = body = None
    for k in (src.lines_of(u) if u is not None else range(len(src.lines))):
        code = code_text(src, k)
        if not code.strip() or not src.code(src.starts[k] + indent(code)):
            continue
        at = indent(code)
        if head is not None and at <= head:
            head = body = None
        if head is None:
            if re.match(r"[ \t]*(?:pub[ \t]+)?enum\b", code):
                head = at
            continue
        if body is None:
            body = at
        if at == body and variant.fullmatch(code.strip()):
            return True
    return False


def declares(src, u, name):
    """Whether program `u` declares its own type `name`, or a type
    parameter of that name."""
    n = re.escape(name)
    own = r"(?m)^[ \t]*(?:pub[ \t]+)?(?:\w+[ \t]+)*(?:enum|obj|type|api|error|actor)[ \t]+" + n + r"\b"
    param = r"(?m)^[ \t]*(?:pub[ \t]+)?(?:\w+[ \t]+)*(?:fun|sub|obj|enum|api|type|actor)[ \t]+\w+[ \t]*\[(?:[^\]\n]*,)?[ \t]*" + n + r"[ \t]*[,:\]]"
    return any(True for _ in src.finditer(own, u)) or any(True for _ in src.finditer(param, u))


def prelude(path, text, notes):
    """A bare `Os`, `Arch`, or `Feature` -> `target.Os`, and the `use` the
    program then needs."""
    src = Source(path, text)
    home = home_module(path)
    edits, adds = [], []
    for u in src.units:
        bound = bindings(src, u)
        for name, module in PRELUDE.items():
            if home == module or declares(src, u, name):
                continue
            hits = list(src.finditer(r"(?<![\w.@$])" + name + r"\b", u))
            if not hits:
                continue
            alias = next((a for a, m in bound.items() if m == module), None)
            if alias is None:
                alias = module.rsplit(".", 1)[1]
                other = taken(src, u, alias, module)
                if other:
                    note(notes, "MANUAL", src, hits[0].start(), f"`{name}` is `{alias}.{name}` of `use {module}`, and this program gives `{alias}` to {other}: add `use {module} as other`, then write `other.{name}`")
                    continue
                if u not in adds:
                    adds.append(u)
                bound[alias] = module
            checked = rebinds(src, u, alias)
            for m in hits:
                edits.append((m.start(), m.start(), alias + "."))
                if checked:
                    note(notes, "CHECK", src, m.start(), f"`{alias}.{name}` is std's only where no local or parameter `{alias}` is in scope")
    text = apply_edits(src, edits)
    for u in sorted(adds, reverse=True):
        text = add_use(Source(path, text), u, "std.target")
    return text


def add_use(src, u, module):
    """`src`'s text with `use MODULE` added to program `u`: among the
    `use` lines it opens with, in order, or else after the comments that
    open it, set apart by a blank line."""
    lines = list(src.lines)
    body = src.body(u)
    code = [k for k in body if lines[k].strip()]
    if not code:
        return src.text
    indent = min(len(lines[k]) - len(lines[k].lstrip()) for k in code)
    pad = lines[code[0]][:indent]
    new = pad + "use " + module
    top = [k for k, m, _ in uses(src, u) if k in body and len(lines[k]) - len(lines[k].lstrip()) == indent]
    if top:
        run = [top[0]]
        while run[-1] + 1 in top:
            run.append(run[-1] + 1)
        at = next((k for k in run if USE.match(lines[k]).group(2) > module), run[-1] + 1)
        lines.insert(at, new)
        return "\n".join(lines)
    k = code[0]
    while k in body and lines[k].strip().startswith("#"):
        k += 1
    comments = k != code[0]
    if comments and k in body and not lines[k].strip():
        lines[k + 1:k + 1] = [new, ""] if k + 1 < len(lines) and lines[k + 1].strip() else [new]
    else:
        lines[k:k] = [new, ""] if comments or k == code[0] else [new]
    return "\n".join(lines)


def reads(src):
    """How many times each `use` is read, as {(program, line of the
    `use`'s text): count}; a margin `use` of a test file is read by
    every case."""
    out = {}
    for u in src.units + ([SHARED] if src.kind == "test" else []):
        for k, module, name in uses(src, u):
            if (u != SHARED and src.unit[k] == SHARED) or not module.startswith("std."):
                continue
            where = src.lines_of(u) if u != SHARED else range(len(src.lines))
            pattern = re.compile(r"(?<![\w.@$])" + re.escape(name) + r"\.")
            count = 0
            for j in where:
                if j == k:
                    continue
                for m in pattern.finditer(src.lines[j]):
                    if src.code(src.starts[j] + m.start()):
                        count += 1
            out[(u, src.lines[k].strip(), k)] = count
    return out


def drop_unread(before, text, path):
    """Removes each `use` that was read before the rules ran and is not
    now, with the blank line that set it apart."""
    src = Source(path, text)
    now = reads(src)
    had = {}
    for (u, line, _), count in before.items():
        had[(u, line)] = had.get((u, line), 0) + count
    drop = set()
    lines = src.lines
    for (u, line, k), count in sorted(now.items(), key=lambda e: e[0][2]):
        if count or not had.get((u, line)):
            continue
        drop.add(k)
        # The line before, past the `use` lines dropped already: the
        # program's start, or a blank line, takes the blank after too.
        j = k - 1
        while j >= 0 and j in drop and src.unit[j] == src.unit[k]:
            j -= 1
        first = j < 0 or src.unit[j] != src.unit[k]
        if k + 1 < len(lines) and lines[k + 1].strip() == "" and (first or lines[j].strip() == ""):
            drop.add(k + 1)
    if not drop:
        return text
    return "\n".join(line for k, line in enumerate(src.lines) if k not in drop)


RULES = [members, errors, makers, subject, methods, keywords, prelude]


def fail_cases_moved(path, old, new, notes):
    """In a test file, a CHECK line for each `fail` case that gives its
    errors' positions and whose body the rules changed: the positions
    may have moved."""
    if kind_of(path) == "md":
        reject_blocks_moved(path, old, new, notes)
    if kind_of(path) != "test":
        return

    def cases(text):
        lines = text.split("\n")
        unit, heads = test_cases(lines)
        bodies = [[] for _ in heads]
        for k, u in enumerate(unit):
            if u is not None and u != SHARED:
                bodies[u].append(lines[k])
        return [(k, lines[k]) for k in heads], bodies

    old_heads, old_bodies = cases(old)
    new_heads, new_bodies = cases(new)
    if len(old_heads) != len(new_heads):
        return
    for (k, head), a, b in zip(new_heads, old_bodies, new_bodies):
        if a != b and re.match(r'fail\b[^\n]*"\d+:\d+: ', head):
            notes.append(f"CHECK {path}:{k + 1}: the rules changed this case's body: check the positions its errors give")


BOM = "\ufeff"


def reject_blocks_moved(path, old, new, notes):
    """In Markdown, a CHECK line for each ```rig reject or ```rig pending
    block whose body the rules changed: the errors it gives may differ."""

    def blocks(text):
        lines = text.split("\n")
        found = {}
        for k, u in enumerate(unit_lines(lines, "md")):
            if u is not None:
                # A block's fence is the line before its first.
                found.setdefault(u, (k - 1, []))[1].append(lines[k])
        return [(k, lines[k], body) for k, body in (found[u] for u in sorted(found))]

    a, b = blocks(old), blocks(new)
    if len(a) != len(b):
        return
    for (_, _, was), (k, fence, now) in zip(a, b):
        if was != now and {"reject", "pending"} & set(fence.strip()[3:].split()[1:]):
            notes.append(f"CHECK {path}:{k + 1}: the rules changed this block, which is rejected: check the errors after it")


def migrate(path, text, notes):
    """`text` migrated. A byte order mark is set aside and put back, and
    the CRLF line ends of a file whose every line ends so are read as LF
    and written as CRLF again; in a file that mixes the two, each line
    keeps its own, and a line the tool adds ends with LF."""
    bom = BOM if text.startswith(BOM) else ""
    body = text[len(bom):]
    crlf = "\r\n" in body and body.count("\r\n") == body.count("\n")
    if crlf:
        body = body.replace("\r\n", "\n")
    before = reads(Source(path, body))
    new = body
    for rule in RULES:
        new = rule(path, new, notes)
    new = drop_unread(before, new, path)
    fail_cases_moved(path, body, new, notes)
    if new == body:
        return text
    return bom + (new.replace("\n", "\r\n") if crlf else new)


def files(paths):
    for p in paths:
        if os.path.isdir(p):
            for root, dirs, names in os.walk(p):
                dirs[:] = sorted(d for d in dirs if not d.startswith(".") and d not in ("zig-out", "node_modules") and not os.path.join(root, d).endswith(UNMIGRATED))
                for n in sorted(names):
                    if n.endswith(KINDS):
                        yield os.path.join(root, n)
        elif p.endswith(KINDS):
            yield p


def main():
    args = sys.argv[1:]
    apply = "--apply" in args
    paths = [a for a in args if a != "--apply"]
    if not paths or any(a.startswith("-") for a in paths):
        sys.stderr.write(__doc__)
        return 2
    global RUN
    RUN = survey(paths)
    changed = 0
    for path in files(paths):
        with open(path, newline="") as f:
            old = f.read()
        notes = []
        new = migrate(path, old, notes)
        for n in notes:
            print(n)
        if new == old:
            continue
        changed += 1
        if apply:
            with open(path, "w", newline="") as f:
                f.write(new)
            print(f"MIGRATED {path}")
        else:
            sys.stdout.writelines(difflib.unified_diff(old.splitlines(True), new.splitlines(True), path, path))
    print(f"{changed} file{'s' if changed != 1 else ''} {'rewritten' if apply else 'would change'}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
