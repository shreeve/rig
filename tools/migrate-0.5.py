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

Later breaking changes of 0.5.0 add their rules here.

Lines it prints besides the diff:

  MANUAL path:line: what  a change the tool cannot make
  CHECK path:line: what   a change it made that may need a second look
"""
import difflib
import os
import re
import sys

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


def kind_of(path):
    if path.endswith(".md"):
        return "md"
    if path.endswith(".rig.test"):
        return "test"
    return "rig"


RULES = [extremes]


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
        with open(path) as f:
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
            with open(path, "w") as f:
                f.write(new)
            print(f"MIGRATED {path}")
        else:
            sys.stdout.writelines(difflib.unified_diff(old.splitlines(True), new.splitlines(True), path, path))
    print(f"{changed} file{'s' if changed != 1 else ''} {'rewritten' if apply else 'would change'}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
