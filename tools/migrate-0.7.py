#!/usr/bin/env python3
"""Migrate Rig 0.6 programs to Rig 0.7.

    migrate-0.7.py [options] PATH...           print the diff it would make, change nothing
    migrate-0.7.py --apply [options] PATH...   rewrite the files in place

A PATH is a directory (every `.rig`, `.rig.tmpl`, `.rig.test`, and `.md`
file under it, except under docs/history and docs/releases, which are
read only when a PATH names them) or a file of one of those kinds. In a
Markdown file only the ```rig blocks are read. Nothing in a string, a
comment, or a template's text is changed.

It works in two parts, in this order.

Once-steps: textual rewrites, by tokens, of what 0.6 text means that
0.7 would read another way without an error. Each must run once on a
file and never again, so each run enters the files it visits in
`migrate-0.7.ledger`, at the git top level of each file, one line per
step and file:

    STEP SHA256 PATH

PATH is the file's, from the ledger's folder, as the disk spells it, and
SHA256 is the hash of its bytes as the run left them. Outside git (and
where git's top level is the home folder) the ledger's place must be
given, `--ledger PATH`. Commit the ledger with the migration, so that a
run on any checkout changes nothing twice; it is deleted at 1.0.

A step runs on every file the first time it runs in a repository (its
ledger holds no file for it). After that, it skips a file the ledger
holds at its hash, or whose hash it holds at another path (a file moved
unchanged), and it never runs, whatever PATH is given, on a file that
may hold 0.7 code: one the ledger has not seen (UNSEEN: a new file, or
one renamed and edited), or one it holds whose bytes changed (CHANGED:
0.7 code edited, maybe with a 0.6 branch merged in). For each it prints
what it would change and leaves the file. A person decides, file by
file: `--once-steps=STEP --swap FILE` runs the step on that file and enters it (for a
CHANGED file, whose migrated lines would swap back too, fix the merged
lines by hand instead), and `--mark` enters the files as they are,
printing each change it does not make. A file with nothing the step
would change is entered silently. The steps
(`--once-steps`; those marked "not yet" run only when named):

  loops     `for x, i in` -> `for i, x in`: the index first (0.7 item 1);
            a loop over a `zip`, whose two names are its two items in
            order, is left. The fix loop then drops a last `.enumerate()`
            (`loop.enumerate`) and walks a Map or a Set itself
            (`loop.items`).

On a first run (no ledger row for the step), each file is taken for 0.6's;
a file that is 0.7's already is not swapped back: after the swaps `rig
check` runs again, and a file that now has an error or a loop-order
warning (`loop.index_name`, `loop.indexes_source`) it did not have is
left unswapped and printed `READS-0.7`, to run with `--swap` if it is
0.6's. Only the swapped loops' own lines are compared. rig warns of
most loops it reads in 0.6's order, `print(i, x)` too, so these are
held; a loop it cannot tell (a body that reads neither name as a
type, over elements named like indexes) is swapped: for 0.7 code of
that kind use `--once-steps=off`.

The fix loop: `rig check --fixes=json` of each program under the PATHs
(a directory module, a `.rig` file of a program's directory, a case of
a `.rig.test` file, a ```rig block with the ```rig file= blocks before
it), every `exact` fix applied, and again, until a round applies nothing
(at most 10 rounds). Within a round a file's edits apply from its end,
one that overlaps an edit already made waiting for the next round. A
`fail` or `fix` case of a test file, and a ```rig reject, pending, or
fragment block, holds old spellings on purpose: it is not checked or
edited, and the once-steps leave it too.

A line that ends with the comment `# migrate: keep` is left as it is by
every step and fix. A file may end its lines with CRLF, open with a byte
order mark, and hold any UTF-8. A file under a PATH that is a link to
a file outside it is left (OUTSIDE).

Options:
  --apply              write the files and the ledgers (without it: a diff)
  --dry-run            print the diff and change nothing (the default)
  --once-steps=WHICH   `all`, `off`, or a comma list of step names; by
                       default every step not marked "not yet"
  --only=RULES         make only the fixes of these rules (a comma list of
                       src/fixits.zig ids); any other is printed MANUAL
  --swap FILE          run the steps named on FILE, UNSEEN or CHANGED in
                       its ledger, and enter it (repeat for each file)
  --mark               enter the files in the ledger for the steps named,
                       as they are (MARKED: each change not made), and
                       run nothing else
  --ledger PATH        the ledger, for files in no git repository (in
                       one, only its top level's migrate-0.7.ledger)
  --rig PATH           the `rig` to run: else $RIG, else this checkout's
                       bin/rig, else the one on PATH
  -j N                 checks to run at once (default 1)

Lines it prints besides the diff:

  PATH:LINE: OLD -> NEW (RULE)   an edit made, by a fix or a once-step
  CHECK PATH:LINE: OLD (STEP)    what a step left: in a string, a comment,
                                 prose, a `fail` case, a reject block
  MANUAL PATH:LINE: MESSAGE      a suggestion: the writer chooses
  KEPT PATH:LINE: MESSAGE        an exact fix on a `# migrate: keep` line
  ERROR PATH:LINE: MESSAGE       an error that has no fix
  UNSEEN, CHANGED PATH:LINE: ... a step not run on a file (above)
  READS-0.7 PATH:LINE: ...       a step not run on a first run: the file is 0.7's
  OUTSIDE PATH: ...              a link out of the PATH, left

It exits 0 when every program checks and nothing is left, 1 when
anything is (every line above but an edit and CHECK, or fixes still
coming after 10 rounds), 2 on a usage error, and 3 when it fails or is
stopped (the ledger then holds every file a step changed).
"""
import bisect
import concurrent.futures
import difflib
import hashlib
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))


def _load(name, file):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, file))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


# migrate-0.6.py reads code the same way: its code mask (strings,
# comments, templates), its file kinds, and its walk of the PATHs.
M6 = _load("migrate06", "migrate-0.6.py")

LEDGER = "migrate-0.7.ledger"
ROUNDS = 10
# The rules whose fixes are made (`--only`); empty: every exact fix.
ONLY = set()
KEEP = M6.KEEP
ENC = "surrogateescape"  # bytes that are not UTF-8 survive a round trip


def text_of(data):
    return data.decode("utf-8", ENC)


def bytes_of(text):
    return text.encode("utf-8", ENC)


# ------------------------------------------------------------- the units

# Verbs of a test file whose cases are checked and edited; `fail` and
# `fix` cases hold old spellings on purpose.
EDITED_VERBS = ("test", "bomb", "code")
CASE_HEAD = re.compile(r'^(code|fail|fix|warn|test|bomb) "((?:[^"\\]|\\.)*)"(.*)$')
FILE_HEAD = re.compile(r'^file "([^"]+)"(, hex)?\s*$')


def header_items(s):
    """The comma-separated items of a case header after its name, as
    test/rig.rip splits them (quotes and brackets hold commas)."""
    out, cur, depth, quote, i = [], "", 0, False, 0
    while i < len(s):
        ch = s[i]
        if quote:
            cur += ch
            if ch == "\\":
                cur += s[i + 1:i + 2]
                i += 1
            elif ch == '"':
                quote = False
        elif ch == '"':
            quote, cur = True, cur + ch
        elif ch in "[({":
            depth, cur = depth + 1, cur + ch
        elif ch in "])}":
            depth, cur = depth - 1, cur + ch
        elif ch == "," and depth == 0:
            out.append(cur.strip())
            cur = ""
        else:
            cur += ch
        i += 1
    if cur.strip():
        out.append(cur.strip())
    return out


def test_file(lines):
    """A test file's cases, as test/rig.rip reads them: each a dict of
    its verb, options, whether it gives a result, its body as (text,
    source line) pairs, and the file's margin `use` lines; and for each
    line, the verb of the case whose body holds it (None for a header,
    a result, a comment, or a margin `use`)."""
    shared, cases, verbs = [], [], [None] * len(lines)
    cur, i = None, 0
    while i < len(lines):
        line = lines[i].rstrip("\r")
        if i == 0:
            line = line.lstrip("\ufeff")
        m = CASE_HEAD.match(line)
        if m:
            if cur:
                cases.append(cur)
            cur = {"verb": m.group(1), "whole": False, "args": False, "body": []}
            items = header_items(m.group(3).strip()[1:]) if m.group(3).strip().startswith(",") else []
            for it in items:
                kv = re.match(r"^([a-z]+):\s*(.*)$", it)
                if kv:
                    cur["whole"] = cur["whole"] or (kv.group(1) == "whole" and kv.group(2) == "true")
                    continue
                cur["args"] = True
                if it == "'''":
                    i += 1
                    while i < len(lines) and lines[i].rstrip("\r") != "'''":
                        i += 1
        elif cur and (line == "" or line.startswith("  ")):
            cur["body"].append((lines[i][2:], i))
            verbs[i] = cur["verb"]
        elif line.startswith("use "):
            if cur:
                cases.append(cur)
            cur = None
            shared.append((lines[i], i))
        elif cur:
            cases.append(cur)
            cur = None
        i += 1
    if cur:
        cases.append(cur)
    for c in cases:
        c["shared"] = shared
        c["files"] = []
        at = next((k for k, (t, _) in enumerate(c["body"]) if FILE_HEAD.match(t.rstrip("\r"))), None)
        if at is not None:
            for t, src in c["body"][at:]:
                m = FILE_HEAD.match(t.rstrip("\r"))
                if m:
                    c["files"].append({"path": m.group(1), "hex": bool(m.group(2)), "lines": []})
                else:
                    c["files"][-1]["lines"].append((t[2:] if t.startswith("  ") else t, src))
            c["body"] = c["body"][:at]
            for f in c["files"]:
                while f["lines"] and not f["lines"][-1][0].strip():
                    f["lines"].pop()
        while c["body"] and not c["body"][-1][0].strip():
            c["body"].pop()
    return cases, verbs


def declares(line):
    return re.match(r'^(pub )?(open )?(inline )?(fun|sub|obj|enum|error|type|use|extern|api) [A-Za-z_"]', line) is not None or re.match(r"^add [A-Za-z_?!*^~(\[]", line) is not None


def refers(c, use):
    """Whether case `c` reads the module a margin `use` imports, as
    test/rig.rip decides it."""
    m = re.match(r"^use\s+([\w.]+)(?:\s+as\s+(\w+))?", use)
    if not m:
        return True
    name = m.group(2) or m.group(1).split(".")[-1]
    lines = [t for t, _ in c["body"]]

    def code(line):
        line = re.sub(r'"(\\.|[^"\\])*"', '""', line)
        return re.sub(r"#.*$", "", re.sub(r"'([^']|'')*'", "''", line))

    if not any(not re.match(r"^\s*use\s", l) and re.search(r"\b" + name + r"\.", code(l)) for l in lines):
        return False
    binds = [re.compile(p) for p in (
        r"^\s*(pub )?(inline )?(fun|sub)\b[^(]*\(.*\b" + name + r"\s*:",
        r"^\s*(new\s+)?" + name + r"\s*(:[^=]*)?=(?!=)",
        r"\bfor\s+(\w+\s*,\s*)?" + name + r"\b",
        r"\|[^|]*\b" + name + r"\b[^|]*\|",
        r"^\s*\.\w+\([^)]*\b" + name + r"\b(?!\.)[^)]*\)\s*(=>|$|if\b)",
    )]
    return not any(b.search(l) for l in lines for b in binds)


def case_program(c):
    """The program a case runs as (test/rig.rip's `program`): its lines,
    each with the source line it came from (None for a line the program
    adds) and how many bytes further right its text is there."""
    out = []
    body_texts = [t for t, _ in c["body"]]
    for u, src in c["shared"]:
        if refers(c, u) and u not in body_texts:
            out.append((u, src, 0))
    if c["whole"] or any(re.match(r"^(?![\s#]).*\b(sub|fun) main\b", t) for t in body_texts):
        out += [(t, src, 2) for t, src in c["body"]]
        return out
    decl, stmt, in_decl = [], [], False
    for t, src in c["body"]:
        if t.rstrip("\r") and not t.startswith(" ") and not t.startswith("#"):
            in_decl = declares(t)
        (decl if in_decl else stmt).append((t, src))
    out += [(t, src, 2) for t, src in decl]
    while stmt and not stmt[-1][0].strip():
        stmt.pop()
    last_print = False
    if c["verb"] == "test" and c["args"] and stmt and not any(re.search(r"\bprint\(", t) for t in body_texts):
        last = stmt[-1][0]
        last_print = (re.match(r"^(if|for|while|match|return|break|continue|defer|errdefer|print|warn|panic)\b", last) is None
                      and re.match(r"^[A-Za-z_][\w.\[\]]*\s*([-+*/%|&^]|<<|>>)?=(?!=)", last) is None
                      and not last.startswith(" ") and not last.startswith("#"))
    fallible = any(re.search(r"\)!(?!=)", t) for t, _ in stmt)
    out.append(("sub main()!" if fallible else "sub main()", None, 0))
    for k, (t, src) in enumerate(stmt):
        if last_print and k == len(stmt) - 1:
            cr = "\r" if t.endswith("\r") else ""
            out.append(("  print(" + t.rstrip("\r") + ")" + cr, src, -6))
        else:
            out.append(("" if t == "" else "  " + t, src, 0))
    if not any(t.strip() and not t.lstrip().startswith("#") for t, _ in stmt):
        out.append(("  pass", None, 0))
    return out


RIG_FENCE = re.compile(r"^```rig([ \t]|$)")
# A ```rig block with one of these words is not checked or edited.
UNEDITED_BLOCKS = {"reject", "pending", "fragment"}


def doc_blocks(lines):
    """The ```rig blocks of a Markdown file, as test/rig.rip reads them:
    for each, its words, the source lines of its body, and its file=
    name, if any. A block of words test/rig.rip does not know is marked
    `bad`."""
    out, i = [], 0
    while i < len(lines):
        if not RIG_FENCE.match(lines[i]):
            i += 1
            continue
        words = [w for w in re.split(r"[ \t]+", lines[i].rstrip("\r")[6:]) if w]
        start, i = i + 1, i + 1
        while i < len(lines) and lines[i].rstrip("\r") != "```":
            i += 1
        name, bad = None, i >= len(lines)
        for w in words:
            if re.match(r"^file=([A-Za-z_]\w*/)*[A-Za-z_]\w*\.\w+$", w):
                name = w[5:]
            elif w not in ("reject", "fragment", "facts", "pending"):
                bad = True
        out.append({"words": set(words), "lines": list(range(start, min(i, len(lines)))), "file": name, "bad": bad})
        i += 1
    return out


def doc_programs(blocks):
    """Each checked program of a Markdown file: its main block and the
    file= blocks just before it."""
    modules = []
    for b in blocks:
        if b["file"] and not b["bad"] and not (b["words"] & UNEDITED_BLOCKS):
            modules.append(b)
            continue
        if not b["bad"] and not (b["words"] & UNEDITED_BLOCKS) and not b["file"]:
            yield b, modules
        modules = []


def edited_lines(kind, lines):
    """For each line, whether the steps and fixes may edit it."""
    if kind == "test":
        _, verbs = test_file(lines)
        shared = [t.startswith("use ") for t in lines]
        return [v in EDITED_VERBS or s for v, s in zip(verbs, shared)]
    if kind == "md":
        ok = [False] * len(lines)
        for b in doc_blocks(lines):
            if not b["bad"] and not (b["words"] & UNEDITED_BLOCKS):
                for k in b["lines"]:
                    ok[k] = True
        return ok
    return [True] * len(lines)


def kept_lines(kind, text, lines):
    """The lines that end with the comment `# migrate: keep`."""
    comments = [False] * len(text)
    M6.code_mask(text, kind == "md", comments)
    out, at = set(), 0
    for k, line in enumerate(lines):
        m = KEEP.search(line)
        if m and comments[at + m.start()]:
            out.add(k)
        at += len(line) + 1
    return out


# ------------------------------------------------------------ once-steps

LOOP = re.compile(r"(?<![\w$@.])for([ \t]+)([A-Za-z_]\w*)([ \t]*),([ \t]*)([A-Za-z_]\w*)([ \t]+)in(?!\w)")


def zips(text, mask, at):
    """Whether the loop source that starts at `at` holds `.zip(`, in code,
    at any depth (inside parentheses, a call's arguments, or a closure
    too): on its line, on a line its open brackets carry on to, or on a
    line after it that starts with `.`."""
    depth, i, n, line_start = 0, at, len(text), True
    while i < n:
        c = text[i]
        if c == "\n":
            j = i + 1
            while j < n and text[j] in " \t":
                j += 1
            if depth > 0 or (j < n and text[j] == "." and text[j + 1:j + 2] != "."):
                i = j
                continue
            return False
        if mask[i]:
            if c in "([{":
                depth += 1
            elif c in ")]}":
                depth -= 1
            elif text.startswith(".zip(", i) and not text[i - 1:i] == ".":
                return True
        i += 1
    return False


def swap_loops(path, kind, text):
    """`for x, i in` -> `for i, x in`, in code only, except over a chain
    with a `zip`, whose names keep their order. Returns the new text,
    a note for each swap, (line, old, new), and one for each two-name
    loop it leaves on a line not kept, (line, text): in a string, a
    comment, Markdown's prose, a `fail` or `fix` case, a ```rig reject,
    pending, or fragment block; and (line, text, "zip") for a loop whose
    source holds a `zip` anywhere, which keeps its order or not as the
    `zip` stands, so the writer decides (MANUAL)."""
    lines = text.split("\n")
    mask = M6.code_mask(text, kind == "md")
    ok = edited_lines(kind, lines)
    kept = kept_lines(kind, text, lines)
    starts, at = [], 0
    for line in lines:
        starts.append(at)
        at += len(line) + 1
    edits, notes, left = [], [], []
    for m in LOOP.finditer(text):
        k = bisect.bisect_right(starts, m.start()) - 1
        if k in kept:
            continue
        if not ok[k] or not all(mask[j] for j in range(m.start(), m.end()) if not text[j].isspace()):
            left.append((k + 1, m.group(0)))
            continue
        if zips(text, mask, m.end()):
            left.append((k + 1, m.group(0), "zip"))
            continue
        new = "for" + m.group(1) + m.group(5) + m.group(3) + "," + m.group(4) + m.group(2) + m.group(6) + "in"
        edits.append((m.start(), m.end(), new))
        notes.append((k + 1, m.group(0), new))
    for s, e, new in reversed(edits):
        text = text[:s] + new + text[e:]
    return text, notes, left


class Step:
    def __init__(self, name, what, run, ready):
        self.name, self.what, self.run, self.ready = name, what, run, ready


# The once-steps, in the order they run. A step is `ready` once 0.7
# reads what it writes; until then it runs only when named.
ONCE_STEPS = [
    Step("loops", "`for x, i in` -> `for i, x in` (0.7 item 1)", swap_loops, ready=True),
]


HEAD = ["# migrate-0.7.ledger: the files tools/migrate-0.7.py's once-steps have visited,",
        "# as STEP SHA256 PATH. Commit it with the migration; it is deleted at 1.0."]


class Ledger:
    """A `migrate-0.7.ledger`: (step, path) -> hash. With --apply it is
    locked for the whole run, so two runs on one repository take turns,
    and each write merges the rows on disk with the run's own."""

    def __init__(self, path, lock):
        self.path, self.folder = path, os.path.dirname(path)
        self.lock_path, self.lock = lock, None
        self.load()
        self.mine, self.hashes = {}, {}

    def load(self):
        self.head, self.rows = [], {}
        if os.path.exists(self.path):
            with open(self.path, encoding="utf-8") as f:
                for line in f.read().splitlines():
                    if not line.strip() or line.startswith("#"):
                        self.head.append(line)
                        continue
                    step, digest, rel = line.split(" ", 2)
                    self.rows[(step, rel)] = digest

    def take(self):
        import fcntl
        self.lock = open(self.lock_path, "a")
        try:
            fcntl.flock(self.lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            print("migrate-0.7: waiting for another run's lock on %s" % self.path, file=sys.stderr)
            fcntl.flock(self.lock, fcntl.LOCK_EX)
        self.load()

    def release(self):
        if self.lock:
            self.lock.close()
            self.lock = None

    def rel(self, real):
        return os.path.relpath(real, self.folder).replace(os.sep, "/")

    def holds(self, step):
        """Whether the ledger, as the run found it, holds any file for
        `step`: a step's first run in a repository is the one before."""
        return any(s == step for s, _ in self.rows)

    def row(self, step, real):
        return self.rows.get((step, self.rel(real)))

    def moved(self, step, digest):
        if step not in self.hashes:
            self.hashes[step] = {d for (s, _), d in self.rows.items() if s == step}
        return digest in self.hashes[step]

    def enter(self, step, real, digest):
        self.mine[(step, self.rel(real))] = digest

    def write(self):
        if not self.mine:
            return
        self.load()
        self.rows.update(self.mine)
        rows = ["%s %s %s" % (s, self.rows[(s, r)], r) for s, r in sorted(self.rows)]
        tmp = self.path + ".tmp"
        with open(tmp, "w", encoding="utf-8", newline="\n") as f:
            f.write("\n".join((self.head or HEAD) + rows) + "\n")
        os.replace(tmp, self.path)


def sha256(data):
    return hashlib.sha256(data).hexdigest()


# -------------------------------------------------------------- the tree

def canonical(path, cache={}):
    """`path` with every link resolved and each name spelled as the disk
    spells it, so that `src` and `SRC` on a disk that ignores case are
    one path."""
    real = os.path.realpath(path)
    if real in cache:
        return cache[real]
    parent, name = os.path.split(real)
    if not name:
        return real
    parent = canonical(parent)
    try:
        names = os.listdir(parent)
    except OSError:
        names = []
    if name not in names:
        same = [n for n in names if n.lower() == name.lower()]
        if len(same) == 1:
            name = same[0]
    cache[real] = os.path.join(parent, name)
    return cache[real]


def git_top(folder, cache={}):
    """The git top level of `folder`, canonical; None outside git, and
    for the home folder, where a ledger never goes."""
    if folder not in cache:
        r = subprocess.run(["git", "-C", folder, "rev-parse", "--show-toplevel"], capture_output=True, text=True)
        top = canonical(r.stdout.strip()) if r.returncode == 0 and r.stdout.strip() else None
        cache[folder] = None if top == canonical(os.path.expanduser("~")) else top
    return cache[folder]


def git_dir(folder):
    r = subprocess.run(["git", "-C", folder, "rev-parse", "--git-common-dir"], capture_output=True, text=True)
    return os.path.join(folder, r.stdout.strip()) if r.returncode == 0 and r.stdout.strip() else None


class Refused(Exception):
    pass


class Tree:
    """The files a run reads, and where it edits them: in place with
    --apply, else in a copy of the folder each PATH is in (its git top
    level, or the PATH), files linked and every write a new file, so
    nothing real changes."""

    def __init__(self, paths, apply, steps, ledger_path, report):
        self.apply = apply
        self.files, self.base_of = [], {}
        for p in paths:
            top = canonical(p)
            own = top if os.path.isdir(top) else os.path.dirname(top)
            for f in M6.files([p]):
                real = canonical(f)
                if real in self.base_of:
                    continue
                if real != top and not real.startswith(own + os.sep):
                    report.remain("OUTSIDE", os.path.relpath(f), "a link to %s, outside %s: left" % (real, p))
                    continue
                self.files.append(real)
                self.base_of[real] = git_top(os.path.dirname(real)) or own
        self.ledger_of, self.ledgers = {}, {}
        if steps:
            fixed = canonical(ledger_path) if ledger_path else None
            if fixed and os.path.dirname(fixed) == canonical(os.path.expanduser("~")):
                raise Refused("a ledger never goes in the home folder: " + ledger_path)
            for real in self.files:
                top = git_top(os.path.dirname(real))
                if fixed:
                    if top is not None and fixed != os.path.join(top, LEDGER):
                        raise Refused("%s is in the git repository %s, whose ledger is %s: --ledger is for files in none"
                                      % (os.path.relpath(real), top, os.path.join(top, LEDGER)))
                    if not real.startswith(os.path.dirname(fixed) + os.sep):
                        raise Refused("%s is outside the folder of --ledger %s" % (real, ledger_path))
                    path = fixed
                else:
                    if top is None:
                        raise Refused("%s is in no git repository: give --ledger PATH for the once-steps' ledger" % os.path.relpath(real))
                    path = os.path.join(top, LEDGER)
                if path not in self.ledgers:
                    gd = git_dir(os.path.dirname(path)) if path != fixed or git_top(os.path.dirname(path)) else None
                    lock = (os.path.join(gd, "migrate-0.7.lock") if gd else
                            os.path.join(tempfile.gettempdir(), "migrate-0.7-%s.lock" % sha256(path.encode())[:16]))
                    self.ledgers[path] = Ledger(path, lock)
                self.ledger_of[real] = self.ledgers[path]
            if apply:
                for ledger in self.ledgers.values():
                    ledger.take()
        self.work, self.scratch = {}, None
        if not apply:
            self.scratch = tempfile.mkdtemp(prefix="migrate-0.7-")
            for k, d in enumerate(self.roots()):
                dest = os.path.join(self.scratch, "tree%d" % k)
                shutil.copytree(d, dest, symlinks=True, copy_function=link_or_copy,
                                ignore=shutil.ignore_patterns(".git", ".zig-cache", "zig-out", "node_modules", ".swarm"))
                self.work[d] = dest
        self.original = {f: read(f) for f in self.files}
        self.cwd = os.getcwd()

    def roots(self):
        out = []
        for d in sorted(set(self.base_of.values()), key=len):
            if not any(d.startswith(o + os.sep) for o in out):
                out.append(d)
        return out

    def to_work(self, real):
        for d, w in self.work.items():
            if real == d or real.startswith(d + os.sep):
                return w + real[len(d):]
        return real

    def to_real(self, work):
        for d, w in self.work.items():
            if work == w or work.startswith(w + os.sep):
                return d + work[len(w):]
        return work

    def show(self, real):
        return os.path.relpath(real, canonical(self.cwd))

    def read(self, real):
        return read(self.to_work(real))

    def write(self, real, data):
        if real not in self.base_of:
            raise RuntimeError("migrate-0.7: a write outside the files given: " + real)
        path = self.to_work(real)
        if not self.apply and path == real:
            raise RuntimeError("migrate-0.7: a dry run's write outside its copy: " + real)
        if os.path.islink(path):
            raise RuntimeError("migrate-0.7: a write through a link: " + path)
        tmp = path + ".migrate-0.7.tmp"
        with open(tmp, "wb") as f:
            f.write(data)
        shutil.copymode(path, tmp)
        os.replace(tmp, path)

    def close(self):
        for ledger in self.ledgers.values():
            ledger.release()
        if self.scratch:
            shutil.rmtree(self.scratch, ignore_errors=True)


def link_or_copy(src, dst):
    """A file of a dry run's copy: a hard link, else a copy, but not of a
    large file no `rig check` reads (where links cannot be made, as from
    one disk to another)."""
    try:
        os.link(src, dst)
    except OSError:
        if os.path.getsize(src) > (1 << 20) and not src.endswith(M6.KINDS) and not src.endswith(".zig"):
            return
        shutil.copy2(src, dst)


def read(path):
    with open(path, "rb") as f:
        return f.read()


def kind_of(path):
    return "tmpl" if path.endswith(".rig.tmpl") else M6.kind_of(path)


class OnceSteps:
    """The once-steps over the tree, and what each has entered: a file is
    entered at the hash it has when the run ends, or stops."""

    def __init__(self, tree, steps, swap, mark, report, rig=None, jobs=1):
        self.tree, self.steps, self.swap, self.mark, self.report = tree, steps, swap, mark, report
        self.rig, self.jobs = rig, jobs
        self.entered = []
        # The files whose loops a step held back (UNSEEN or CHANGED): the
        # fix loop makes no loop fix in them, which would read 0.6's order
        # as 0.7's.
        self.held = set()

    def status(self, step, real):
        """What `step` does with the file: `held` (the ledger holds it at
        its hash, or at another path when it moved unchanged), `first`
        (the step's first run in its repository: it runs), or, after the
        first, `UNSEEN` (a file the ledger has not seen: a new file, maybe
        0.7 code) or `CHANGED` (one it holds whose bytes changed: 0.7 code,
        maybe with 0.6 merged in). The step runs on neither unless the
        file is given with --swap: a person decides, file by file."""
        ledger = self.tree.ledger_of[real]
        digest = sha256(self.tree.read(real))
        held = ledger.row(step.name, real)
        if held == digest or (held is None and ledger.moved(step.name, digest)):
            return "held"
        if not ledger.holds(step.name):
            return "first"
        return "CHANGED" if held is not None else "UNSEEN"

    def run(self):
        tree, report = self.tree, self.report
        pending = []
        for step in self.steps:
            for real in tree.files:
                data = tree.read(real)
                show = tree.show(real)
                state = self.status(step, real)
                if state == "held":
                    if tree.ledger_of[real].row(step.name, real) is None:
                        self.entered.append((step, real))  # moved unchanged
                    continue
                text = text_of(data)
                new, notes, left = step.run(real, kind_of(real), text)
                doubt = state if state in ("UNSEEN", "CHANGED") and real not in self.swap else None
                if self.mark:
                    for line, old, now in notes:
                        print("MARKED %s:%d: %s -> %s (%s): entered as it is" % (show, line, old.strip(), now.strip(), step.name))
                    self.entered.append((step, real))
                    continue
                if doubt and not notes:
                    self.entered.append((step, real))
                    continue
                if doubt:
                    self.held.add(real)
                    for line, old, now in notes:
                        report.remain(doubt, "%s:%d" % (show, line), "%s (%s): would be %s; not run. If this file is still 0.6 order: --once-steps=%s --swap %s"
                                      % (old.strip(), step.name, now.strip(), step.name, show))
                    continue
                if state == "first" and notes and real not in self.swap and step.name in VERIFIED:
                    pending.append((step, real, text, new, notes, left))
                else:
                    self.commit(step, real, text, new, notes, left)
        if pending:
            self.verify(pending)

    def commit(self, step, real, text, new, notes, left, written=False):
        tree, report = self.tree, self.report
        show = tree.show(real)
        for line, old, now in notes:
            report.edit(show, line, old.strip(), now.strip(), step.name)
        for line, old, *why in left:
            if why:
                report.remain("MANUAL", "%s:%d" % (show, line), "%s (%s): left as it is; a loop over a chain with a `zip` keeps its names' order (`for x, y in xs.zip(ys)`), and one where the `zip` is not the source's own stage may need the swap: check it by hand"
                              % (old.strip(), step.name))
            else:
                print("CHECK %s:%d: %s (%s): left as it is" % (show, line, old.strip(), step.name))
        if new != text and not written:
            tree.write(real, bytes_of(new))
        self.entered.append((step, real))

    def verify(self, pending):
        """A step's first run in a repository takes every file for 0.6's,
        and a file that is 0.7's already would be swapped back. `rig`
        tells: after the swaps, each file is checked again, and one that
        now has an error or a loop-order warning (`loop.index_name`,
        `loop.indexes_source`) it did not have is 0.7's: its swap is
        undone, and it is held as an UNSEEN file is. Only the swapped
        loops' own lines count. A loop that checks both ways and draws no
        warning (rig warns of most: `print(i, x)` does) is swapped as it
        was."""
        tree, report = self.tree, self.report
        watch = {}
        for step, real, text, new, notes, left in pending:
            watch[real] = watch.get(real, set()) | loop_lines(text, notes)
        try:
            before = diagnostics(tree, self.rig, self.jobs, watch)
        except OSError:
            # No rig to ask: swap as before; the fix loop reports it.
            for p in pending:
                self.commit(*p)
            return
        written = []
        try:
            for step, real, text, new, notes, left in pending:
                if new != text:
                    tree.write(real, bytes_of(new))
                    written.append((real, text))
            after = diagnostics(tree, self.rig, self.jobs, watch)
        except BaseException:
            # Stopped: every file is as it was, never swapped and out of
            # the ledger.
            for real, text in written:
                tree.write(real, bytes_of(text))
            raise
        for step, real, text, new, notes, left in pending:
            if after.get(real, 0) > before.get(real, 0):
                tree.write(real, bytes_of(text))
                self.held.add(real)
                show = tree.show(real)
                for line, old, now in notes:
                    report.remain("READS-0.7", "%s:%d" % (show, line), "%s (%s): not run: the swapped loop checks worse (%d against %d errors and loop-order warnings in it), so it reads as 0.7 already. If it is 0.6 order: --once-steps=%s --swap %s"
                                  % (old.strip(), step.name, after.get(real, 0), before.get(real, 0), step.name, show))
            else:
                self.commit(step, real, text, new, notes, left, written=True)

    def record(self):
        """Enters each file visited at its hash now, and writes the
        ledgers (with --apply)."""
        for step, real in self.entered:
            self.tree.ledger_of[real].enter(step.name, real, sha256(self.tree.read(real)))
        if self.tree.apply:
            for ledger in self.tree.ledgers.values():
                ledger.write()


# -------------------------------------------------------------- fix loop

MAIN = re.compile(rb"^(pub[ \t]+)?sub[ \t]+main\b", re.M)
USE = re.compile(rb"^use[ \t]+(\w+)", re.M)


class Root:
    """One program to check: a path on disk to hand `rig check`, and the
    way back from what it reports to the source. `maps` is None for a
    file of the tree, which is its own source; else, per scratch file,
    each line's (source path, source line, byte shift)."""

    def __init__(self, target, maps=None):
        self.target, self.maps = target, maps


def rig_roots(tree):
    """The `.rig` programs of the tree: a directory whose files form a
    module is one root; in a program's directory (one of its files
    declares `sub main`, or `use`s a module found in the directory), each
    file is."""
    by_dir = {}
    for real in tree.files:
        if real.endswith(".rig"):
            by_dir.setdefault(os.path.dirname(real), []).append(real)
    out = []
    for d, files in sorted(by_dir.items()):
        program = False
        for f in files:
            data = tree.read(f)
            if MAIN.search(data) or any(os.path.exists(tree.to_work(os.path.join(d, u.decode()))) or os.path.exists(tree.to_work(os.path.join(d, u.decode() + ".rig")))
                                       for u in USE.findall(data) if u != b"std"):
                program = True
                break
        out += [Root(tree.to_work(f)) for f in files] if program else [Root(tree.to_work(d))]
    return out


def unit_roots(tree, scratch):
    """The checked cases of test files and the checked blocks of
    Markdown files, each written out as a program in `scratch`."""
    out, n = [], 0
    for real in tree.files:
        kind = kind_of(real)
        if kind not in ("test", "md"):
            continue
        lines = text_of(tree.read(real)).split("\n")
        progs = []
        if kind == "test":
            cases, _ = test_file(lines)
            for c in cases:
                if c["verb"] not in EDITED_VERBS:
                    continue
                files = {"main.rig": case_program(c)}
                for f in c["files"]:
                    if f["hex"]:
                        files[f["path"]] = bytes.fromhex("".join("".join(t.split()) for t, _ in f["lines"]))
                    else:
                        files[f["path"]] = [(t, src, 4) for t, src in f["lines"]]
                progs.append(files)
        else:
            for b, modules in doc_programs(doc_blocks(lines)):
                files = {m["file"]: [(lines[k], k, 0) for k in m["lines"]] for m in modules}
                files["main.rig"] = [(lines[k], k, 0) for k in b["lines"]]
                progs.append(files)
        for files in progs:
            d = os.path.join(scratch, "unit%d" % n)
            n += 1
            maps = {}
            for name, body in files.items():
                p = os.path.join(d, name)
                os.makedirs(os.path.dirname(p), exist_ok=True)
                if isinstance(body, bytes):
                    data = body
                else:
                    data = bytes_of("\n".join(t for t, _, _ in body) + "\n")
                    maps[p] = [(real, src, shift) for _, src, shift in body]
                with open(p, "wb") as f:
                    f.write(data)
            out.append(Root(os.path.join(d, "main.rig"), maps))
    return out


def check(rig, root):
    # A directory module is checked with its `_test.rig` files, which
    # `rig check` alone leaves out.
    tests = ["--tests"] if os.path.isdir(root.target) else []
    r = subprocess.run([rig, "check", "--fixes=json"] + tests + [root.target], capture_output=True, stdin=subprocess.DEVNULL)
    try:
        return json.loads(r.stdout.decode("utf-8", "replace"))
    except ValueError:
        tail = (r.stderr or r.stdout).decode("utf-8", "replace").strip().splitlines()
        return {"fixes": [], "errors": [{"file": root.target, "line": 0, "col": 0,
                                         "message": "rig check --fixes=json failed: " + (tail[-1] if tail else "exit %d" % r.returncode)}]}


class Places:
    """Turns what `rig check` reports, in the files it read, into places
    in the source: (real path, byte offset) for an edit, (real path,
    line) for a message."""

    def __init__(self, tree):
        self.tree, self.starts = tree, {}

    def line_starts(self, path):
        if path not in self.starts:
            data = read(path)
            out, at = [0], data.find(b"\n")
            while at >= 0:
                out.append(at + 1)
                at = data.find(b"\n", at + 1)
            self.starts[path] = out
        return self.starts[path]

    def offset(self, root, file, at, end=False):
        """The source (real path, offset) of byte `at` of `file`, or None
        for a byte of no source line. The `end` of an edit at the start of
        a line ends the line before it, its line break with it (a deleted
        line), so it is that line's place past its line break."""
        file = os.path.abspath(file)
        if root.maps is None:
            real = self.tree.to_real(file)
            return (real, at) if real in self.tree.base_of else None
        m = root.maps.get(file)
        if m is None:
            return None
        starts = self.line_starts(file)
        k = max(i for i, s in enumerate(starts) if s <= at)
        past = end and k > 0 and at == starts[k]
        if past:
            k -= 1
        if k >= len(m) or m[k][1] is None:
            return None
        real, src, shift = m[k]
        col = at - starts[k] + shift
        src_starts = self.line_starts(self.tree.to_work(real))
        last = src_starts[src + 1] - 1 if src + 1 < len(src_starts) else len(read(self.tree.to_work(real)))
        # A byte the program adds (the `)` of a printed last line) is in
        # no source line.
        if col < 0 or src_starts[src] + col > last + (1 if past else 0):
            return None
        return real, src_starts[src] + col

    def line(self, root, file, line):
        if not file:
            return None
        file = os.path.abspath(file)
        if root.maps is None:
            return self.tree.to_real(file), line
        m = root.maps.get(file)
        if m is None or not (1 <= line <= len(m)) or m[line - 1][1] is None:
            return None
        return m[line - 1][0], m[line - 1][1] + 1


class Report:
    def __init__(self):
        self.left = 0

    def edit(self, path, line, old, new, rule):
        print("%s:%d: %s -> %s (%s)" % (path, line, old, new, rule))

    def remain(self, tag, where, message):
        print("%s %s: %s" % (tag, where, message))
        self.left += 1


# The fixes that read a loop's names in 0.7's order.
LOOP_FIXES = ("loop.enumerate", "loop.items")
# What rig says of a loop it reads in 0.6's order, and the steps whose
# first run in a repository is checked against it (OnceSteps.verify).
LOOP_WARNINGS = ("loop.index_name", "loop.indexes_source")
VERIFIED = ("loops",)


def diagnostics(tree, rig, jobs, watch):
    """Per file, how many errors and loop-order warnings `rig check`
    reports now at the lines `watch` names for it ({file: set of lines}:
    the swapped loops, headers and bodies). Errors elsewhere are no
    sign: a misread loop's type error can hide later ones that its
    swap shows."""
    scratch = tempfile.mkdtemp(prefix="migrate-0.7-units-")
    try:
        roots = rig_roots(tree) + unit_roots(tree, scratch)
        places = Places(tree)
        with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, jobs)) as pool:
            results = list(pool.map(lambda r: check(rig, r), roots))
        count = {}
        for root, doc in zip(roots, results):
            items = list(doc.get("errors", []))
            items += [w for w in doc.get("warnings", []) + doc.get("fixes", []) if w.get("rule") in LOOP_WARNINGS]
            for item in items:
                at = places.line(root, item.get("file", ""), item.get("line", 0))
                if at is not None and at[1] in watch.get(at[0], ()):
                    count[at[0]] = count.get(at[0], 0) + 1
        return count
    finally:
        shutil.rmtree(scratch, ignore_errors=True)


def loop_lines(text, notes):
    """The lines of the loops `notes` swapped: each header, and the
    indented lines after it."""
    lines = text.split("\n")
    out = set()
    for k, _, _ in notes:
        out.add(k)
        head = lines[k - 1]
        indent = len(head) - len(head.lstrip())
        j = k
        while j < len(lines) and (not lines[j].strip() or len(lines[j]) - len(lines[j].lstrip()) > indent):
            j += 1
            out.add(j)
    return out


def fix_round(tree, rig, jobs, scratch, rnd, held=frozenset()):
    """One round: every program checked, every exact fix gathered.
    Returns the edits by file and what is left: (tag, where, message)."""
    unit_dir = os.path.join(scratch, "round%d" % rnd)
    os.makedirs(unit_dir)
    roots = rig_roots(tree) + unit_roots(tree, unit_dir)
    read_at = {real: tree.read(real) for real in tree.files}
    places = Places(tree)
    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, jobs)) as pool:
        results = list(pool.map(lambda r: check(rig, r), roots))
    edits, left, seen, kept_cache = {}, [], set(), {}

    def kept(real, line):
        if real not in kept_cache:
            text = text_of(tree.read(real))
            lines = text.split("\n")
            kept_cache[real] = kept_lines(kind_of(real), text, lines)
        return line - 1 in kept_cache[real]

    def where(root, item):
        at = places.line(root, item.get("file", ""), item.get("line", 0))
        if at is None:
            return "%s:%d" % (item.get("file") or "?", item.get("line", 0)), None
        return "%s:%d" % (tree.show(at[0]), at[1]), at

    for root, doc in zip(roots, results):
        for fx in doc.get("fixes", []):
            w, _ = where(root, fx)
            # An exact fix with no edits is made by an earlier fix's,
            # which `rig check --fixes=json` writes once.
            if fx.get("kind") == "exact" and not fx.get("edits"):
                continue
            if fx.get("kind") != "exact":
                left.append(("MANUAL", w, fx["message"]))
                continue
            if ONLY and fx["rule"] not in ONLY:
                left.append(("MANUAL", w, fx["message"] + " (%s, not among --only's rules)" % fx["rule"]))
                continue
            mapped = []
            for e in fx["edits"]:
                a, b = places.offset(root, e["file"], e["start"]), places.offset(root, e["file"], e["end"], end=e["end"] > e["start"])
                if a is None or b is None or a[0] != b[0] or a[1] > b[1]:
                    mapped = None
                    break
                mapped.append((a[0], a[1], b[1], e["text"], fx["rule"]))
            if mapped is None:
                left.append(("MANUAL", w, fx["message"] + " (its edit falls outside the files given)"))
                continue
            if fx["rule"] in LOOP_FIXES and any(real in held for real, _, _, _, _ in mapped):
                left.append(("MANUAL", w, fx["message"] + " (not made: this file's loops were not swapped; --once-steps=loops --swap it, or check it by hand)"))
                continue
            # A test file's margin `use` belongs to every case: one case
            # that names its module only in a comment or a string does
            # not make it unused.
            if fx["rule"] == "use.unused" and any(kind_of(real) == "test" and tree.read(real)[s:s + 4] == b"use " and (s == 0 or tree.read(real)[s - 1:s] == b"\n") for real, s, _, _, _ in mapped):
                left.append(("MANUAL", w, fx["message"] + " (a margin `use`, which every case of the file shares)"))
                continue
            if any(kept(real, k) for real, s, e, _, _ in mapped
                   for k in range(tree.read(real).count(b"\n", 0, s) + 1, tree.read(real).count(b"\n", 0, e) + 2)):
                left.append(("KEPT", w, fx["message"]))
                continue
            for real, s, e, t, rule in mapped:
                # A deleted line takes its indentation in the source with
                # it (a case's body line is indented where the program's
                # is not).
                if rule == "use.unused":
                    data = tree.read(real)
                    whole = e >= len(data) or data[e - 1:e] == b"\n"
                    while whole and s > 0 and data[s - 1:s] in (b" ", b"\t"):
                        s -= 1
                key = (real, s, e, t)
                if key not in seen:
                    seen.add(key)
                    edits.setdefault(real, []).append((s, e, t, rule))
        for er in doc.get("errors", []):
            w, _ = where(root, er)
            left.append(("ERROR", w, er["message"]))
    return edits, left, read_at


def apply_edits(tree, edits, read_at, report):
    """Each file's edits from its end; one that overlaps an edit already
    made waits for the next round, and so does a file changed since the
    round read it. Returns how many were made."""
    made = 0
    for real in sorted(edits):
        data = tree.read(real)
        if data != read_at.get(real):
            continue
        floor = len(data) + 1
        out = data
        for s, e, t, rule in sorted(edits[real], key=lambda x: (-x[0], -x[1])):
            if e > floor or (e == floor and s == e):
                continue
            # A deleted line's break, before or after it, is no part of
            # what the report shows, and the line is the one it held.
            old = data[s:e]
            lead = len(old) - len(old.lstrip(b"\r\n"))
            line = data.count(b"\n", 0, s + lead) + 1
            report.edit(tree.show(real), line, text_of(old).strip("\r\n"), t, rule)
            out = out[:s] + bytes_of(t) + out[e:]
            floor = s
            made += 1
        if out != data:
            tree.write(real, out)
    return made


def fix_loop(tree, rig, jobs, report, held=frozenset()):
    scratch = tempfile.mkdtemp(prefix="migrate-0.7-units-")
    try:
        for rnd in range(1, ROUNDS + 1):
            edits, left, read_at = fix_round(tree, rig, jobs, scratch, rnd, held)
            if not apply_edits(tree, edits, read_at, report):
                done = set()
                for tag, w, msg in left:
                    if (tag, w, msg) not in done:
                        done.add((tag, w, msg))
                        report.remain(tag, w, msg)
                return True
        print("migrate-0.7: fixes still to make after %d rounds" % ROUNDS, file=sys.stderr)
        return False
    finally:
        shutil.rmtree(scratch, ignore_errors=True)


# ------------------------------------------------------------------ main

def rig_binary(given):
    if given:
        return given
    if os.environ.get("RIG"):
        return os.environ["RIG"]
    own = os.path.normpath(os.path.join(HERE, "..", "bin", "rig"))
    return own if os.access(own, os.X_OK) else shutil.which("rig")


def usage(msg=None):
    if msg:
        sys.stderr.write("migrate-0.7: %s\n" % msg)
    else:
        sys.stderr.write(__doc__)
    return 2


def main(argv):
    apply, mark, which, rig, ledger, jobs, paths, swap = False, False, None, None, None, 1, [], []
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--apply":
            apply = True
        elif a == "--dry-run":
            pass
        elif a == "--mark":
            mark = True
        elif a.startswith("--once-steps="):
            which = a.split("=", 1)[1]
        elif a.startswith("--only="):
            ONLY.update(r for r in a.split("=", 1)[1].split(",") if r)
        elif a in ("--rig", "--ledger", "--swap", "-j") and i + 1 < len(argv):
            i += 1
            if a == "--swap":
                swap.append(argv[i])
            elif a == "--rig":
                rig = argv[i]
            elif a == "--ledger":
                ledger = argv[i]
            elif argv[i].isdigit():
                jobs = int(argv[i])
            else:
                return usage("-j takes a number")
        elif a.startswith("--rig="):
            rig = a.split("=", 1)[1]
        elif a.startswith("--ledger="):
            ledger = a.split("=", 1)[1]
        elif a in ("-h", "--help"):
            sys.stdout.write(__doc__)
            return 0
        elif a.startswith("-"):
            return usage("unknown option " + a)
        else:
            paths.append(a)
        i += 1
    if apply and "--dry-run" in argv:
        return usage("--apply and --dry-run together")
    if not paths:
        return usage()
    for p in paths:
        if not os.path.exists(p):
            return usage("no such file or directory: " + p)
    names = {s.name: s for s in ONCE_STEPS}
    named = set()
    if which is None:
        steps = [s for s in ONCE_STEPS if s.ready]
    elif which == "off":
        steps = []
    elif which == "all":
        steps = list(ONCE_STEPS)
    else:
        named = {w for w in which.split(",") if w}
        unknown = sorted(named - set(names))
        if unknown:
            return usage("no once-step " + ", ".join(unknown) + " (the steps: " + ", ".join(names) + ")")
        steps = [s for s in ONCE_STEPS if s.name in named]
    if mark and not named:
        return usage("--mark enters files for the steps --once-steps names")
    if swap and not named:
        return usage("--swap runs the steps --once-steps names")
    if swap and mark:
        return usage("--swap and --mark together")
    for f in swap:
        if not os.path.isfile(f):
            return usage("--swap takes a file, not a folder: " + f)
        if not any(canonical(f) == canonical(p) or canonical(f).startswith(canonical(p) + os.sep) for p in paths if os.path.isdir(p)):
            paths.append(f)
    rig = rig_binary(rig)
    if not rig:
        return usage("no rig: give --rig PATH or set $RIG")

    report = Report()
    try:
        tree = Tree(paths, apply, steps, ledger, report)
    except Refused as e:
        return usage(str(e))
    swapped = {canonical(f) for f in swap}
    once = OnceSteps(tree, steps, swapped, mark, report, rig, jobs)
    for f in swap:
        for step in steps:
            state = once.status(step, canonical(f))
            if state not in ("UNSEEN", "CHANGED"):
                tree.close()
                return usage("--swap %s: the step %s would %s it already; --swap is for a file UNSEEN or CHANGED"
                             % (f, step.name, "run on" if state == "first" else "skip"))
    try:
        try:
            once.run()
        finally:
            # Written now, before any check, so that a run stopped later
            # never leaves a swapped file out of its ledger.
            once.record()
        settled = mark or fix_loop(tree, rig, jobs, report, once.held)
        once.record()
        changed = 0
        for real in tree.files:
            new = tree.read(real)
            old = tree.original[real]
            if new == old:
                continue
            changed += 1
            if not apply:
                show = tree.show(real)
                sys.stdout.writelines(difflib.unified_diff(text_of(old).splitlines(True), text_of(new).splitlines(True), show, show))
        for ledger in tree.ledgers.values():
            if ledger.mine:
                n = len(ledger.mine)
                print("migrate-0.7: %s %d file%s in %s" % ("entered" if apply else "would enter", n, "" if n == 1 else "s", tree.show(ledger.path)), file=sys.stderr)
        print("migrate-0.7: %d file%s %s" % (changed, "" if changed == 1 else "s", "rewritten" if apply else "would change"), file=sys.stderr)
    finally:
        try:
            once.record()
        finally:
            tree.close()
    return 0 if settled and report.left == 0 else 1


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except KeyboardInterrupt:
        print("migrate-0.7: stopped", file=sys.stderr)
        sys.exit(3)
    except Exception:
        import traceback
        traceback.print_exc()
        print("migrate-0.7: failed; the ledger holds every file a once-step changed", file=sys.stderr)
        sys.exit(3)
