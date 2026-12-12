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
`migrate-0.7.ledger`, at the git top level of each file (at the PATH
when the file is in no git repository), one line per step and file:

    STEP SHA256 PATH

PATH is the file's, from the ledger's folder, and SHA256 is the hash of
its bytes as the run left them. A step skips a file whose path the
ledger holds for it, or whose bytes hash to any hash recorded for it (a
file moved unchanged). Commit the ledger with the migration, so that a
run on any checkout swaps nothing twice; it is deleted at 1.0. The
steps (`--once-steps`; those marked "not yet" run only when named):

  loops     `for x, i in` -> `for i, x in`: the index first (0.7 item 1)
            (not yet: 0.7 does not read `for i, x` so until item 1 lands)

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
order mark, and hold any UTF-8.

Options:
  --apply              write the files and the ledgers (without it: a diff)
  --dry-run            print the diff and change nothing (the default)
  --once-steps=WHICH   `all`, `off`, or a comma list of step names; by
                       default every step not marked "not yet"
  --rig PATH           the `rig` to run: else $RIG, else this checkout's
                       bin/rig, else the one on PATH
  -j N                 checks to run at once (default 1)

Lines it prints besides the diff:

  PATH:LINE: OLD -> NEW (RULE)   an edit made, by a fix or a once-step
  MANUAL PATH:LINE: MESSAGE      a suggestion: the writer chooses
  KEPT PATH:LINE: MESSAGE        an exact fix on a `# migrate: keep` line
  ERROR PATH:LINE: MESSAGE       an error that has no fix

It exits 0 when every program checks, 1 when anything is left (a
MANUAL, KEPT, or ERROR line, or fixes still coming after 10 rounds), and
2 on a usage error.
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
CASE_HEAD = re.compile(r'^(code|fail|fix|test|bomb) "((?:[^"\\]|\\.)*)"(.*)$')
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
    return re.match(r'^(pub )?(inline )?(fun|sub|obj|enum|error|type|use|extern|api) [A-Za-z_"]', line) is not None or re.match(r"^add [A-Za-z_?!*^~(\[]", line) is not None


def refers(c, use):
    """Whether case `c` reads the module a margin `use` imports, as
    test/rig.rip decides it."""
    m = re.match(r"^use\s+([\w.]+)(?:\s+as\s+(\w+))?", use)
    if not m:
        return True
    name = m.group(2) or m.group(1).split(".")[-1]
    lines = [t for t, _ in c["body"]] + [t for f in c["files"] if not f["hex"] for t, _ in f["lines"]]
    if not any(re.search(r"\b" + name + r"\.", l) for l in lines):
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


def swap_loops(path, kind, text):
    """`for x, i in` -> `for i, x in`, in code only. Returns the new text
    and a note for each swap: (line, old, new)."""
    lines = text.split("\n")
    mask = M6.code_mask(text, kind == "md")
    ok = edited_lines(kind, lines)
    kept = kept_lines(kind, text, lines)
    starts, at = [], 0
    for line in lines:
        starts.append(at)
        at += len(line) + 1
    edits, notes = [], []
    for m in LOOP.finditer(text):
        k = bisect.bisect_right(starts, m.start()) - 1
        if not ok[k] or k in kept or not all(mask[j] for j in range(m.start(), m.end()) if not text[j].isspace()):
            continue
        new = "for" + m.group(1) + m.group(5) + m.group(3) + "," + m.group(4) + m.group(2) + m.group(6) + "in"
        edits.append((m.start(), m.end(), new))
        notes.append((k + 1, m.group(0), new))
    for s, e, new in reversed(edits):
        text = text[:s] + new + text[e:]
    return text, notes


class Step:
    def __init__(self, name, what, run, ready):
        self.name, self.what, self.run, self.ready = name, what, run, ready


# The once-steps, in the order they run. A step is `ready` once 0.7
# reads what it writes; until then it runs only when named.
ONCE_STEPS = [
    Step("loops", "`for x, i in` -> `for i, x in` (0.7 item 1)", swap_loops, ready=False),
]


class Ledger:
    """A `migrate-0.7.ledger`: (step, path) -> hash, and each step's hashes."""

    def __init__(self, folder):
        self.folder = folder
        self.path = os.path.join(folder, LEDGER)
        self.head, self.rows = [], {}
        if os.path.exists(self.path):
            with open(self.path, encoding="utf-8") as f:
                for line in f.read().splitlines():
                    if not line.strip() or line.startswith("#"):
                        self.head.append(line)
                        continue
                    step, digest, rel = line.split(" ", 2)
                    self.rows[(step, rel)] = digest
        self.changed, self.hashes = False, {}

    def rel(self, real):
        return os.path.relpath(real, self.folder).replace(os.sep, "/")

    def done(self, step, real, digest):
        if (step, self.rel(real)) in self.rows:
            return True
        if step not in self.hashes:
            self.hashes[step] = {d for (s, _), d in self.rows.items() if s == step}
        return digest in self.hashes[step]

    def enter(self, step, real, digest):
        key = (step, self.rel(real))
        if self.rows.get(key) != digest:
            self.rows[key] = digest
            self.changed = True

    def write(self):
        head = self.head or ["# migrate-0.7.ledger: the files tools/migrate-0.7.py's once-steps have visited,",
                             "# as STEP SHA256 PATH. Commit it with the migration; it is deleted at 1.0."]
        rows = ["%s %s %s" % (s, self.rows[(s, r)], r) for s, r in sorted(self.rows)]
        tmp = self.path + ".tmp"
        with open(tmp, "w", encoding="utf-8", newline="\n") as f:
            f.write("\n".join(head + rows) + "\n")
        os.replace(tmp, self.path)


def sha256(data):
    return hashlib.sha256(data).hexdigest()


# -------------------------------------------------------------- the tree

def git_top(folder, cache={}):
    if folder not in cache:
        r = subprocess.run(["git", "-C", folder, "rev-parse", "--show-toplevel"], capture_output=True, text=True)
        cache[folder] = os.path.realpath(r.stdout.strip()) if r.returncode == 0 and r.stdout.strip() else None
    return cache[folder]


class Tree:
    """The files a run reads, and where it edits them: in place with
    --apply, else in a copy of each one's ledger folder (files linked,
    every write a new file), so nothing real changes."""

    def __init__(self, paths, apply):
        self.files, self.folder_of = [], {}
        for p in paths:
            real_p = os.path.realpath(p)
            own = real_p if os.path.isdir(real_p) else os.path.dirname(real_p)
            for f in M6.files([p]):
                real = os.path.realpath(f)
                if real in self.folder_of:
                    continue
                self.files.append(real)
                self.folder_of[real] = git_top(os.path.dirname(real)) or own
        self.ledgers = {d: Ledger(d) for d in sorted(set(self.folder_of.values()))}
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
        for d in sorted(self.ledgers, key=len):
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
        return os.path.relpath(real, self.cwd)

    def read(self, real):
        return read(self.to_work(real))

    def write(self, real, data):
        path = self.to_work(real)
        tmp = path + ".migrate-0.7.tmp"
        with open(tmp, "wb") as f:
            f.write(data)
        shutil.copymode(path, tmp)
        os.replace(tmp, path)

    def close(self):
        if self.scratch:
            shutil.rmtree(self.scratch, ignore_errors=True)


def link_or_copy(src, dst):
    try:
        os.link(src, dst)
    except OSError:
        shutil.copy2(src, dst)


def read(path):
    with open(path, "rb") as f:
        return f.read()


def kind_of(path):
    return "tmpl" if path.endswith(".rig.tmpl") else M6.kind_of(path)


def run_once_steps(tree, steps, report):
    """Each step over each file its ledger does not hold; returns every
    (step, file) visited, done before or not, to enter once the run is
    done (a file moved unchanged is entered at its new path)."""
    visited = []
    for step in steps:
        for real in tree.files:
            ledger = tree.ledgers[tree.folder_of[real]]
            data = tree.read(real)
            visited.append((step, real))
            if ledger.done(step.name, real, sha256(data)):
                continue
            text = text_of(data)
            new, notes = step.run(real, kind_of(real), text)
            for line, old, now in notes:
                report.edit(tree.show(real), line, old.strip(), now.strip(), step.name)
            if new != text:
                tree.write(real, bytes_of(new))
    return visited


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
    r = subprocess.run([rig, "check", "--fixes=json", root.target], capture_output=True, stdin=subprocess.DEVNULL)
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

    def offset(self, root, file, at):
        """The source (real path, offset) of byte `at` of `file`, or None
        for a byte of no source line."""
        file = os.path.abspath(file)
        if root.maps is None:
            real = self.tree.to_real(file)
            return (real, at) if real in self.tree.folder_of else None
        m = root.maps.get(file)
        if m is None:
            return None
        starts = self.line_starts(file)
        k = max(i for i, s in enumerate(starts) if s <= at)
        if k >= len(m) or m[k][1] is None:
            return None
        real, src, shift = m[k]
        col = at - starts[k] + shift
        src_starts = self.line_starts(self.tree.to_work(real))
        return (real, src_starts[src] + col) if col >= 0 else None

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


def fix_round(tree, rig, jobs, scratch, rnd):
    """One round: every program checked, every exact fix gathered.
    Returns the edits by file and what is left: (tag, where, message)."""
    unit_dir = os.path.join(scratch, "round%d" % rnd)
    os.makedirs(unit_dir)
    roots = rig_roots(tree) + unit_roots(tree, unit_dir)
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
            if fx.get("kind") != "exact" or not fx.get("edits"):
                left.append(("MANUAL", w, fx["message"]))
                continue
            mapped = []
            for e in fx["edits"]:
                a, b = places.offset(root, e["file"], e["start"]), places.offset(root, e["file"], e["end"])
                if a is None or b is None or a[0] != b[0] or a[1] > b[1]:
                    mapped = None
                    break
                mapped.append((a[0], a[1], b[1], e["text"], fx["rule"]))
            if mapped is None:
                left.append(("MANUAL", w, fx["message"] + " (its edit falls outside the files given)"))
                continue
            if any(kept(real, text_of(tree.read(real)[:s]).count("\n") + 1) for real, s, _, _, _ in mapped):
                left.append(("KEPT", w, fx["message"]))
                continue
            for real, s, e, t, rule in mapped:
                key = (real, s, e, t)
                if key not in seen:
                    seen.add(key)
                    edits.setdefault(real, []).append((s, e, t, rule))
        for er in doc.get("errors", []):
            w, _ = where(root, er)
            left.append(("ERROR", w, er["message"]))
    return edits, left


def apply_edits(tree, edits, report):
    """Each file's edits from its end; one that overlaps an edit already
    made waits for the next round. Returns how many were made."""
    made = 0
    for real in sorted(edits):
        data = tree.read(real)
        floor = len(data) + 1
        out = data
        for s, e, t, rule in sorted(edits[real], key=lambda x: (-x[0], -x[1])):
            if e > floor or (e == floor and s == e):
                continue
            line = data.count(b"\n", 0, s) + 1
            report.edit(tree.show(real), line, text_of(data[s:e]), t, rule)
            out = out[:s] + bytes_of(t) + out[e:]
            floor = s
            made += 1
        if out != data:
            tree.write(real, out)
    return made


def fix_loop(tree, rig, jobs, report):
    scratch = tempfile.mkdtemp(prefix="migrate-0.7-units-")
    try:
        for rnd in range(1, ROUNDS + 1):
            edits, left = fix_round(tree, rig, jobs, scratch, rnd)
            if not apply_edits(tree, edits, report):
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
    sys.stderr.write(__doc__)
    return 2


def main(argv):
    apply, which, rig, jobs, paths = False, None, None, 1, []
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--apply":
            apply = True
        elif a == "--dry-run":
            pass
        elif a.startswith("--once-steps="):
            which = a.split("=", 1)[1]
        elif a in ("--rig", "-j") and i + 1 < len(argv):
            i += 1
            if a == "--rig":
                rig = argv[i]
            elif argv[i].isdigit():
                jobs = int(argv[i])
            else:
                return usage("-j takes a number")
        elif a.startswith("--rig="):
            rig = a.split("=", 1)[1]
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
    if which is None:
        steps = [s for s in ONCE_STEPS if s.ready]
    elif which == "off":
        steps = []
    elif which == "all":
        steps = list(ONCE_STEPS)
    else:
        wanted = [w for w in which.split(",") if w]
        unknown = [w for w in wanted if w not in names]
        if unknown:
            return usage("no once-step " + ", ".join(unknown) + " (the steps: " + ", ".join(names) + ")")
        steps = [s for s in ONCE_STEPS if s.name in wanted]
    rig = rig_binary(rig)
    if not rig:
        return usage("no rig: give --rig PATH or set $RIG")

    tree = Tree(paths, apply)
    report = Report()
    try:
        visited = run_once_steps(tree, steps, report)
        settled = fix_loop(tree, rig, jobs, report)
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
        for step, real in visited:
            tree.ledgers[tree.folder_of[real]].enter(step.name, real, sha256(tree.read(real)))
        for ledger in tree.ledgers.values():
            if ledger.changed:
                if apply:
                    ledger.write()
                else:
                    n = sum(1 for _, r in visited if tree.folder_of[r] == ledger.folder)
                    print("migrate-0.7: would enter %d file%s in %s" % (n, "" if n == 1 else "s", tree.show(ledger.path)), file=sys.stderr)
        print("migrate-0.7: %d file%s %s" % (changed, "" if changed == 1 else "s", "rewritten" if apply else "would change"), file=sys.stderr)
    finally:
        tree.close()
    return 0 if settled and report.left == 0 else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
