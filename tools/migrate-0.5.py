#!/usr/bin/env python3
"""Migrate Rig 0.4 programs to Rig 0.5.0.

    migrate-0.5.py PATH...          print the diff it would make, change nothing
    migrate-0.5.py --apply PATH...  rewrite the files in place

A PATH is a directory (every `.rig`, `.rig.tmpl`, `.rig.test`, and `.md`
file under it) or a file of one of those kinds. In a Markdown file only
the ```rig blocks are read. Each rule reads code only: strings and
comments are left as they are, and a second run changes nothing.

The rules of 0.5.0, applied in this order to each file:

  extremes  `math.max(`, `math.min(`, and `math.clamp(` -> `max(`,
            `min(`, and `clamp(`, the built-in functions, which need no
            `use` (`m.max(` where the file has `use std.math as m`).
            Then a `use std.math` that nothing reads any longer is
            removed. A program (a file, a case of a `.rig.test` file,
            or a ```rig block) that declares its own `fun max`, `min`,
            or `clamp` (or a `sub`; not a method of a type) keeps its
            calls, with a MANUAL line: the bare name would call its own.
            So does `math.max` as a value, which the built-in is not. One that also names a local or a
            parameter `max`, `min`, or `clamp` gets a CHECK line for each
            call rewritten: where that name is in scope, it hides the
            built-in, and the local needs another name.

  arrows    ` =>` after the pattern of each `match` arm whose body is a
            block below it: `.plus` becomes `.plus =>`, `n if n > 0`
            becomes `n if n > 0 =>`, and `.a  # note` becomes
            `.a =>  # note`. It reads Rig's own token stream (`rig
            tokens`, of the `rig` that $RIG names, else this checkout's
            bin/rig, else the one on PATH), so a string, a template, or
            a comment is never read as an arm. A line the lexer rejects
            is never changed: where it is such an arm, a MANUAL line
            names it, and where the lexer cannot read past a line, a
            MANUAL line names that line for the arms below it.

Later breaking changes of 0.5.0 add their rules here.

Lines it prints besides the diff:

  MANUAL path:line: what  a change the tool cannot make
  CHECK path:line: what   a change it made that may need a second look
"""
import difflib
import os
import re
import shutil
import subprocess
import sys
import tempfile

KINDS = (".rig", ".rig.tmpl", ".rig.test", ".md")
EXTREMES = ("max", "min", "clamp")


TEXT_BLOCKS = ('"""', "'''")


def code_mask(text, markdown):
    """For each character of `text`, whether it is code: not in a
    string, a comment, or (in Markdown) outside a ```rig block. A
    template's text is not code and its `{...}` slots are; text in
    triple quotes and a template may run over several lines."""
    n = len(text)
    mask = [False] * n
    if not markdown:
        lex(text, 0, n, mask)
        return mask
    # Code only in ```rig blocks, each lexed alone.
    i, block = 0, None
    while i <= n:
        end = text.find("\n", i)
        end = n if end < 0 else end
        line = text[i:end].strip()
        if line.startswith("```"):
            if block is not None:
                lex(text, block, i, mask)
                block = None
            elif line[3:].strip().split(" ")[0] == "rig":
                block = end + 1
        i = end + 1
    if block is not None:
        lex(text, block, n, mask)
    return mask


def lex(text, i, n, mask, slot=False):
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
            i = template(text, i + 1, n, mask)
        elif c in "\"'":
            j = i + 1
            while j < n and text[j] != c and text[j] != "\n":
                j += 2 if c == '"' and text[j] == "\\" else 1
            i = j + 1
        elif c == "#":
            end = text.find("\n", i, n)
            i = n if end < 0 else end
        elif slot and c == "}" and depth == 0:
            return i + 1
        else:
            if slot and c in "{}":
                depth += 1 if c == "{" else -1
            mask[i] = True
            i += 1
    return i


def template(text, i, n, mask):
    """Skips a template's text from `i` to past its closing backtick,
    marking the code of its slots; returns where it stopped."""
    while i < n:
        c = text[i]
        if c == "\\":
            i += 2
        elif c == "`":
            return i + 1
        elif c == "{":
            i = lex(text, i + 1, n, mask, slot=True)
        else:
            i += 1
    return i


def math_names(text, mask):
    """The names this file binds std.math to: `math`, or `m` for
    `use std.math as m`."""
    names = set()
    for m in re.finditer(r"(?m)^[ \t]*use[ \t]+std\.math(?:[ \t]+as[ \t]+([A-Za-z_]\w*))?[ \t]*$", text):
        if mask[m.start() + len(m.group(0)) - len(m.group(0).lstrip())]:
            names.add(m.group(1) or "math")
    return names


def line_of(text, at):
    return text.count("\n", 0, at) + 1


def programs(text, kind):
    """Each line's program: a ```rig block of Markdown, a case of a test
    file (its header is a line at the left margin), or the whole file."""
    out, current = [], 0
    for line in text.split("\n"):
        if (kind == "md" and line.strip().startswith("```")) or (kind == "test" and line[:1] not in ("", " ", "\t")):
            current += 1
        out.append(current if kind != "rig" else 0)
    return out


def extremes(path, text, notes):
    kind = kind_of(path)
    mask = code_mask(text, kind == "md")
    names = math_names(text, mask)
    if not names:
        return text
    program = programs(text, kind)
    # Per program, the names it declares a function of, and those it
    # names otherwise (a local, a parameter, a keyword argument).
    lines = text.split("\n")
    own, bound = set(), set()
    for n in EXTREMES:
        for m in re.finditer(r"(?m)^([ \t]*)(?:pub[ \t]+)?(?:\w+[ \t]+)?(?:fun|sub)[ \t]+" + n + r"\b", text):
            at = m.start() + len(m.group(1))
            if mask[at] and not in_type(lines, line_of(text, at) - 1):
                own.add((program[line_of(text, at) - 1], n))
        for m in re.finditer(r"(?<![\w.@])" + n + r"\b(?!\s*[\(\[])", text):
            if mask[m.start()]:
                bound.add((program[line_of(text, m.start()) - 1], n))
    call = re.compile(r"(?<![\w.@])(" + "|".join(map(re.escape, sorted(names))) + r")\.(" + "|".join(EXTREMES) + r")(?:\[[^\[\]\n]*\])?\(")
    out, last = [], 0
    for m in call.finditer(text):
        if not mask[m.start()]:
            continue
        fn = m.group(2)
        line = line_of(text, m.start())
        if (program[line - 1], fn) in own:
            notes.append(f"MANUAL {path}:{line}: `{m.group(1)}.{fn}(` stays: the program declares its own `{fn}`, which a bare `{fn}(` would call; rename it, then call the built-in `{fn}(`")
            continue
        if (program[line - 1], fn) in bound:
            notes.append(f"CHECK {path}:{line}: `{fn}(` is the built-in unless a local or parameter `{fn}` is in scope here; rename such a name")
        out.append(text[last:m.start()])
        out.append(fn + "(")
        last = m.end()
    out.append(text[last:])
    # `math.max` as a value, with no call: the built-in is no value.
    value = re.compile(r"(?<![\w.@])(" + "|".join(map(re.escape, sorted(names))) + r")\.(" + "|".join(EXTREMES) + r")\b(?!\s*[\(\[])")
    for m in value.finditer(text):
        if mask[m.start()]:
            notes.append(f"MANUAL {path}:{line_of(text, m.start())}: `{m.group(1)}.{m.group(2)}` as a value stays: the built-in `{m.group(2)}` is no function value; pass a closure, `|a, b| {m.group(2)}(a, b)`")
    return drop_unused_uses("".join(out), kind)


def in_type(lines, k):
    """Whether line `k` is in the body of an `obj`, `enum`, or `api`: the
    nearest line above it that is less indented declares one."""
    indent = len(lines[k]) - len(lines[k].lstrip())
    for j in range(k - 1, -1, -1):
        line = lines[j]
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if len(line) - len(line.lstrip()) < indent:
            return re.match(r"[ \t]*(?:pub[ \t]+)?(?:obj|enum|api|actor)\b", line) is not None
    return False


def drop_unused_uses(text, kind):
    """Removes each `use std.math` whose program no longer names the
    module: a ```rig block of a Markdown file, a case of a test file (a
    `use` at the file's margin serves every case), or the whole file."""
    markdown = kind == "md"
    lines = text.split("\n")
    mask = code_mask(text, markdown)
    starts, at = [], 0
    for line in lines:
        starts.append(at)
        at += len(line) + 1
    program = programs(text, kind)
    use = re.compile(r"^([ \t]*)use[ \t]+std\.math(?:[ \t]+as[ \t]+([A-Za-z_]\w*))?[ \t]*$")
    drop = set()
    for k, line in enumerate(lines):
        m = use.match(line)
        if not m or not mask[starts[k] + len(m.group(1))]:
            continue
        reads = re.compile(r"(?<![\w.@])" + re.escape(m.group(2) or "math") + r"\.")
        serves_all = kind == "test" and m.group(1) == ""
        named = any(
            mask[starts[j] + r.start()]
            for j in range(len(lines))
            if j != k and (serves_all or program[j] == program[k])
            for r in reads.finditer(lines[j])
        )
        if named:
            continue
        drop.add(k)
        # The blank line that set a leading `use` apart goes with it.
        first = k == 0 or program[k - 1] != program[k] or lines[k - 1].strip().startswith("```") or (kind == "test" and lines[k - 1][:1] not in ("", " ", "\t"))
        if k + 1 < len(lines) and lines[k + 1].strip() == "" and (first or lines[k - 1].strip() == ""):
            drop.add(k + 1)
    return "\n".join(line for k, line in enumerate(lines) if k not in drop)


def rig_binary():
    """The `rig` whose lexer the arrows rule reads: $RIG, else this
    checkout's bin/rig, else the one on PATH."""
    if os.environ.get("RIG"):
        return os.environ["RIG"]
    own = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "bin", "rig")
    if os.access(own, os.X_OK):
        return os.path.normpath(own)
    found = shutil.which("rig")
    if not found:
        sys.exit("migrate-0.5.py: no `rig` to read tokens with: set RIG=/path/to/bin/rig")
    return found


RECORD = re.compile(r" *(\d+) (\d+):(\d+) +(\w+) \"")


def tokens(source, scratch):
    """Rig's token stream of `source`, as (category, line, column, text),
    the column counted in characters, and whether the lexer stopped at
    an error. A token's text may hold newlines (a text block), so a
    record ends only where the next index starts."""
    path = os.path.join(scratch, "program.rig")
    with open(path, "w", newline="") as f:
        f.write(source)
    rig = rig_binary()
    run = subprocess.run([rig, "tokens", path], capture_output=True)
    out = run.stdout.decode("utf-8", "replace")
    if not RECORD.match(out):
        # Even an empty program has its end-of-file token.
        err = run.stderr.decode("utf-8", "replace").strip().splitlines()
        sys.exit(f"migrate-0.5.py: `{rig} tokens` gave no tokens ({err[0] if err else 'no output'}); set RIG to a rig of 0.4 or later")
    toks, at = [], 0
    while True:
        m = RECORD.match(out, at)
        if not m or int(m.group(1)) != len(toks):
            break
        nxt = out.find(f"\n{len(toks) + 1:4} ", m.end())
        end = len(out) - 1 if nxt < 0 else nxt
        # The text, less the `"` that closes it.
        toks.append((m.group(4), int(m.group(2)), int(m.group(3)), out[m.end():end - 1]))
        if nxt < 0:
            break
        at = nxt + 1
    return toks, run.returncode != 0


def lexed(body, scratch):
    """The tokens of a program; the indexes of the lines the lexer
    rejected, each read as `_` at its indent, which keeps the lines
    around it as they were, before the program is lexed again; and the
    index of the line the lexer could not get past even so (layout it
    cannot follow), or None."""
    body, skipped = list(body), set()
    while True:
        toks, failed = tokens("\n".join(body), scratch)
        if not failed:
            return toks, skipped, None
        k = toks[-1][1] - 1 if toks else 0
        if k >= len(body) or k in skipped or not body[k].strip():
            return toks, skipped, min(k, len(body) - 1)
        skipped.add(k)
        body[k] = body[k][:len(body[k]) - len(body[k].lstrip(" \t"))] + "_"


QUOTES = ("'''", '"""')
OPENS = ("lparen", "lbracket", "lbrace")
CLOSES = ("rparen", "rbracket", "rbrace")


def chunks(text, kind):
    """The programs of a file, each as (index of its first line, its
    lines, the indent taken off them): the whole of a `.rig` file; each
    ```rig block of Markdown, less the indent its lines share; each case
    body of a `.rig.test` file, less its two spaces (a header's result
    of several lines is not code)."""
    lines = text.split("\n")
    if kind == "rig":
        return [(0, lines, 0)]
    out = []
    if kind == "md":
        k = 0
        while k < len(lines):
            fence = lines[k].lstrip()
            if not fence.startswith("```"):
                k += 1
                continue
            indent = len(lines[k]) - len(fence)
            close = k + 1
            while close < len(lines) and not lines[close].lstrip().startswith("```"):
                close += 1
            if fence[3:].strip().split(" ")[0] == "rig":
                block = lines[k + 1:close]
                # A block may be indented past its fence, as an excerpt
                # of a body is.
                indent = min((len(l) - len(l.lstrip(" ")) for l in block if l.strip()), default=indent)
                out.append((k + 1, [dedent(l, indent) for l in block], indent))
            k = close + 1
        return out
    # A test file: a case's header is at the left margin, its body the
    # indented lines after it.
    k, start = 0, None
    while k <= len(lines):
        line = lines[k] if k < len(lines) else "end"
        if line[:1] in ("", " ", "\t"):
            k += 1
            continue
        if start is not None:
            body = lines[start:k]
            while body and body[-1].strip() == "":
                body.pop()
            if body:
                out.append((start, [dedent(l, 2) for l in body], 2))
            start = None
        if k == len(lines):
            break
        head = line.rstrip()
        if not line.startswith("#") and head.endswith(QUOTES) and head not in QUOTES:
            k += 1
            while k < len(lines) and lines[k].rstrip() != head[-3:]:
                k += 1
        if not line.startswith(("#", "use ")):
            start = k + 1
        k += 1
    return out


def dedent(line, n):
    return line[n:] if line[:n].strip() == "" else line.lstrip(" \t")


def arrows(path, text, notes):
    """` =>` after the pattern of each arm whose block is below it: in
    the token stream, an indent inside a `match`'s arms with no `=>`
    since the arm's line began."""
    if not re.search(r"\bmatch\b", text):
        return text
    lines = text.split("\n")
    starts, at = [], 0
    for line in lines:
        starts.append(at)
        at += len(line) + 1
    bom = 1 if text.startswith("\ufeff") else 0
    inserts = set()
    with tempfile.TemporaryDirectory() as scratch:
        for first, body, indent in chunks(text, kind_of(path)):
            source = "\n".join(body)
            if not re.search(r"\bmatch\b", source):
                continue
            toks, skipped, stop = lexed(body, scratch)

            def offset(line, col):
                # A body's line and column, in the file.
                k = first + line - 1
                shift = indent if lines[k][:indent].strip() == "" else len(lines[k]) - len(lines[k].lstrip(" \t"))
                return starts[k] + shift + col - 1 + (bom if k == 0 else 0)

            # Per open block: whether it holds a match's arms, whether
            # the current arm has its `=>`, and the bracket depth it
            # opened at. A `match` opens its arms at the bracket depth of
            # its own line: an indent deeper in brackets, as a closure's
            # body in the subject, is not its arm list, and a `match` in
            # that closure opens its own first.
            frames = []
            pending = []  # the bracket depths of the `match`es whose arms are not yet open
            depth = 0
            last = None  # where the last real token ends, as (line, column)
            for cat, line, col, tok in toks:
                if cat == "indent":
                    arms = bool(pending) and pending[-1] == depth
                    top = frames[-1] if frames else None
                    if not arms and top and top[0] and not top[1] and top[2] == depth and last:
                        if last[0] - 1 in skipped:
                            notes.append(f"MANUAL {path}:{first + last[0]}: the lexer rejects this arm's line, which is left as it is; put `=>` after its pattern")
                        else:
                            inserts.add(offset(*last))
                    frames.append([arms, False, depth])
                    if arms:
                        pending.pop()
                elif cat == "outdent":
                    if frames:
                        frames.pop()
                elif cat == "newline":
                    while pending and pending[-1] >= depth:
                        pending.pop()
                    if frames:
                        frames[-1][1] = False
                elif cat == "fat_arrow":
                    if frames:
                        frames[-1][1] = True
                elif cat not in ("eof", "err"):
                    if cat == "match":
                        pending.append(depth)
                    depth += cat in OPENS
                    depth -= cat in CLOSES and depth > 0
                    parts = tok.split("\n")
                    last = (line + len(parts) - 1, (col if len(parts) == 1 else 1) + len(parts[-1]))
            if stop is not None and any(re.search(r"\bmatch\b", l) for l in body[stop:]):
                notes.append(f"MANUAL {path}:{first + stop + 1}: the lexer cannot read past this line, so no arm below it is read; fix the line, or put `=>` after each block arm's pattern below it by hand")
    out, last = [], 0
    for at in sorted(inserts):
        out.append(text[last:at])
        out.append(" =>")
        last = at
    out.append(text[last:])
    return "".join(out)


def kind_of(path):
    if path.endswith(".md"):
        return "md"
    if path.endswith(".rig.test"):
        return "test"
    return "rig"


RULES = [extremes, arrows]


def files(paths):
    for p in paths:
        if os.path.isdir(p):
            for root, dirs, names in os.walk(p):
                dirs[:] = sorted(d for d in dirs if not d.startswith(".") and d != "zig-out")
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
    changed = 0
    for path in files(paths):
        with open(path, newline="") as f:
            old = f.read()
        notes = []
        new = old
        for rule in RULES:
            new = rule(path, new, notes)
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
