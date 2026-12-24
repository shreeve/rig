#!/usr/bin/env python3
"""Name the variable of every `for` that has none (0.7.10):

    for xs          ->  for _ in xs
    for <v          ->  for _ in <v
    for !it         ->  for _ in !it
    $l: for mk()    ->  $l: for _ in mk()

A loop over a range written there keeps its form, which repeats the
body: `for 0..8`, `for 0..=n`, `for (0..8)`. A method called on a range
is not one: `for (0..8).reverse()` is `for _ in (0..8).reverse()`.

`for _ in xs` means what `for xs` meant, so nothing else changes. Only
code does: comments and text are left alone, in a Markdown file only
```rig blocks are read, and in a .rig.test file a case's expected output
and its header are not. A column an expected error names is yours to
move, 5 to the right on a line this changes.

usage: tools/migrate-bare-for.py [--write] [--quiet] PATH...
  Each PATH is a file, read whatever its name, or a directory searched
  for .rig, .rig.test, .rig.tmpl, and .md files. It prints each loop as
  PATH:LINE: old -> new, then the totals, and changes no file unless
  --write is given. A second run finds nothing. --quiet prints only the
  totals.
"""
import os, re, sys

FENCE = re.compile(r"^\s*(`{3,}|~{3,})(.*)$")
# A loop starts a line, after a label or a match arm's `=>`. `for: Int`
# and `for = 1` are a field named `for`.
LOOP = re.compile(r"^(?P<head>\s*(?:.*?=>\s*)?(?:\$[A-Za-z_]\w*:\s*)*)for(?:[ \t]+(?=[^\s:=,.)\]}])|(?=[?!<(\[]))")
NAMED = re.compile(r"\w+\s*(?:,\s*\w+\s*)?in\b|\*")
OPEN, CLOSE = "([{", ")]}"


def mask(line, quote):
    """`line` with its comment cut and its text blanked, positions kept,
    and the triple quote it leaves open; `quote` is the one open before."""
    out, i, n = [], 0, len(line)
    while i < n:
        if quote:
            if line[i] == "\\" and quote != "'" and quote != "'''":
                out.append("  ")
                i += 2
            elif line.startswith(quote, i):
                out.append(quote)
                i += len(quote)
                quote = None
            else:
                out.append(" ")
                i += 1
            continue
        c = line[i]
        if c == "#":
            break
        if c in "\"'`":
            quote = c * 3 if line.startswith(c * 3, i) else c
            out.append(quote)
            i += len(quote)
            continue
        out.append(c)
        i += 1
    return "".join(out)[:n], quote if quote and len(quote) == 3 else None


def code_lines(path, lines):
    """Each line of `lines` as the code on it, blank where it has none."""
    kind = "md" if path.endswith(".md") else "test" if path.endswith(".rig.test") else "rig"
    out, quote, fence, result = [], None, None, False
    for line in lines:
        if kind == "md":
            m = FENCE.match(line)
            if m and (fence is None or (m[1][0] == fence[0][0] and len(m[1]) >= len(fence[0]) and not m[2].strip())):
                fence = None if fence else (m[1], m[2].split()[:1] == ["rig"])
                quote = None
                out.append("")
                continue
            if not (fence and fence[1]):
                out.append("")
                continue
        elif kind == "test":
            if result:
                result = not line.startswith("'''")
                out.append("")
                continue
            if line[:1] not in ("", " ", "\t", "#"):
                quote = None
                result = line.count("'''") % 2 == 1
                out.append("")
                continue
        code, quote = mask(line, quote)
        out.append(code)
    return out


def is_range(code, i, at):
    """Whether the source at `at` of line `i` is a range written there:
    a `..` outside every bracket, or in the parentheses around it all."""
    depth, text = 0, []
    for line in [code[i][at:]] + code[i + 1:]:
        text.append(line)
        depth += sum(line.count(c) for c in OPEN) - sum(line.count(c) for c in CLOSE)
        if depth <= 0:
            break
    source = " ".join(text).strip()
    while source.startswith("("):
        depth = 0
        for end, c in enumerate(source):
            depth += (c in OPEN) - (c in CLOSE)
            if depth == 0:
                break
        if end != len(source) - 1:
            break
        source = source[1:-1].strip()
    depth = 0
    for k, c in enumerate(source):
        depth += (c in OPEN) - (c in CLOSE)
        if depth == 0 and source.startswith("..", k):
            return True
    return False


def migrate(path, text):
    """`text` with its loops named, and each line changed."""
    lines = text.split("\n")
    code = code_lines(path, lines)
    changed = []
    for i, line in enumerate(code):
        m = LOOP.match(line)
        if not m or not line[m.end():].strip() or NAMED.match(line, m.end()) or is_range(code, i, m.end()):
            continue
        at = m.end()
        new = lines[i][: m.end("head")] + "for _ in " + lines[i][at:]
        changed.append((i, lines[i].strip(), new.strip()))
        lines[i] = new
    return "\n".join(lines), changed


def files(paths):
    for p in paths:
        if not os.path.isdir(p):
            yield p
            continue
        for root, dirs, names in os.walk(p):
            dirs[:] = sorted(d for d in dirs if not d.startswith(".") and d not in ("zig-cache", "zig-out", "node_modules"))
            for name in sorted(names):
                if name.endswith((".rig", ".rig.test", ".rig.tmpl", ".md")):
                    yield os.path.join(root, name)


def main(argv):
    write, quiet = "--write" in argv, "--quiet" in argv
    paths = [a for a in argv if a not in ("--write", "--quiet")]
    if not paths or any(p.startswith("--") for p in paths):
        print("usage: tools/migrate-bare-for.py [--write] [--quiet] PATH...", file=sys.stderr)
        return 2
    loops = touched = 0
    for path in files(paths):
        with open(path, encoding="utf-8", newline="") as f:
            text = f.read()
        new, changed = migrate(path, text)
        if not changed:
            continue
        loops += len(changed)
        touched += 1
        if not quiet:
            for i, old, now in changed:
                print(f"{path}:{i + 1}: {old} -> {now}")
        if write:
            with open(path, "w", encoding="utf-8", newline="") as f:
                f.write(new)
    print(f"{'named' if write else 'would name'} the variable of {loops} loops in {touched} files")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
