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
            or `clamp` keeps its calls, with a MANUAL line: the bare
            name would call its own. One that also names a local or a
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


def code_mask(text, markdown):
    """For each character of `text`, whether it is code: not in a
    string, a comment, or (in Markdown) outside a ```rig block."""
    mask = [False] * len(text)
    i, n = 0, len(text)
    in_block = not markdown
    line_start = True
    while i < n:
        if markdown and line_start:
            end = text.find("\n", i)
            end = n if end < 0 else end
            line = text[i:end].strip()
            if line.startswith("```"):
                in_block = (not in_block) and line[3:].strip().split(" ")[0] == "rig"
                i = end
                continue
        if not in_block:
            line_start = text[i] == "\n"
            i += 1
            continue
        c = text[i]
        if text.startswith("'''", i):
            close = text.find("'''", i + 3)
            i = n if close < 0 else close + 3
            line_start = False
            continue
        if c in "\"'":
            j = i + 1
            while j < n and text[j] != c and text[j] != "\n":
                j += 2 if text[j] == "\\" else 1
            i = j + 1
            line_start = False
            continue
        if c == "#":
            end = text.find("\n", i)
            i = n if end < 0 else end
            continue
        mask[i] = True
        line_start = c == "\n"
        i += 1
    return mask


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
    own, bound = set(), set()
    for n in EXTREMES:
        for m in re.finditer(r"(?m)^[ \t]*(?:pub[ \t]+)?(?:inline[ \t]+)?fun[ \t]+" + n + r"\b", text):
            own.add((program[line_of(text, m.start()) - 1], n))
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
    return drop_unused_uses("".join(out), kind)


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
        first = k == 0 or program[k - 1] != program[k] or lines[k - 1][:1] not in ("", " ", "\t") or lines[k - 1].strip().startswith("```")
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
