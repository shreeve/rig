# The diagnostics `rig lsp` publishes are the compiler's own: for every
# program of the rejection tests (`fail` cases, which test/rig.rip writes
# out under $RIG_TESTS/reject as `<name>.rig` or `<name>/main.rig`), opening its
# root in the server publishes, in each file, exactly the diagnostics
# `rig check` prints for it (the line, the column in UTF-16 units, the
# severity, and the message), a note in the standard library built into
# the compiler as its error's related information. Then a change to the
# root's text that leaves its meaning alone (a comment appended) publishes
# the parse errors the server reads as the text is typed: none, or exactly
# what `rig check` printed, when the root does not parse. Last, the
# root's text, whole and cut short, has semantic tokens in order and
# apart, symbols whose names lie in their ranges, and folds of two lines
# or more, with no error from the server.
#
# The default run checks the programs where the server's view and the
# compiler's are likeliest to part: every program of the syntax tests
# (most of those that do not parse), every program of several files,
# every one with text past ASCII (a column in UTF-16 units differs from
# one in characters), every one that uses the standard library (a note
# in it is related information), and every eighth of the rest.
# LSP_CHECK_FULL=1 checks every program.
# timeout: 300
source "$ROOT/test/cli/_lib.sh"

python3 - "$RIG" "$ROOT" <<'PY' || exit 1
import glob, os, sys

rig, root = sys.argv[1], sys.argv[2]
sys.path.insert(0, os.path.join(root, "test", "cli"))
import _lsp

roots = []
tests = os.environ.get("RIG_TESTS")
if not tests:
    print("FAIL: RIG_TESTS is not set: run this script with test/rig.rip")
    sys.exit(1)
for p in sorted(glob.glob(os.path.join(tests, "reject", "*", "*"))):
    if p.endswith(".rig"):
        roots.append(p)
    elif os.path.isfile(os.path.join(p, "main.rig")):
        roots.append(os.path.join(p, "main.rig"))
# A `fail` case known to be accepted (`known: "accepted"`) has no diagnostics to compare.
known = os.path.join(tests, "reject", "known-accepted.txt")
if os.path.isfile(known):
    with open(known, encoding="utf-8") as f:
        skip = {os.path.join(tests, l.strip()) for l in f if l.strip()}
    roots = [p for p in roots if p not in skip]
if len(roots) < 1000:
    print(f"FAIL: only {len(roots)} rejection programs in {tests}")
    sys.exit(1)


def likely(path):
    with open(path, "rb") as f:
        text = f.read()
    area = os.path.relpath(path, os.path.join(tests, "reject")).split(os.sep)[0]
    return area == "syntax" or os.path.basename(path) == "main.rig" or any(b > 127 for b in text) or b"use std" in text


every = len(roots)
if not os.environ.get("LSP_CHECK_FULL"):
    roots = [p for i, p in enumerate(roots) if i % 8 == 0 or likely(p)]

c = _lsp.Client(rig)
c.request("initialize", {"capabilities": {}})
c.notify("initialized", {})
failed = 0
typed = 0


def before(p, q):
    return (p["line"], p["character"]) <= (q["line"], q["character"])


def editor_view(text, rel):
    """Tokens, symbols, and folds of `text` as an untitled document: no
    error, tokens in order and apart, each symbol's name in its range."""
    uri = "untitled:lsp-check"
    c.notify("textDocument/didOpen", {"textDocument": {"uri": uri, "languageId": "rig", "version": 1, "text": text}})
    doc = {"textDocument": {"uri": uri}}
    problems = []
    data = c.request("textDocument/semanticTokens/full", doc).get("result", {}).get("data")
    if data is None or len(data) % 5:
        problems.append("semantic tokens")
    else:
        line, end, prev_start = 0, 0, 0
        for i in range(0, len(data), 5):
            dl, dc, n = data[i : i + 3]
            if dl:
                line, end = line + dl, 0
            start = dc if dl else (prev_start + dc)
            if n == 0 or start < end:
                problems.append(f"token {i // 5} overlaps or is empty")
                break
            prev_start, end = start, start + n
    stack = list(c.request("textDocument/documentSymbol", doc).get("result") or [])
    while stack:
        s = stack.pop()
        r, sel = s["range"], s["selectionRange"]
        if not s["name"] or not (before(r["start"], sel["start"]) and before(sel["end"], r["end"])):
            problems.append(f"symbol {s['name']!r}")
        stack += s["children"]
    for f in c.request("textDocument/foldingRange", doc).get("result") or []:
        if f["startLine"] >= f["endLine"]:
            problems.append(f"fold {f}")
    c.notify("textDocument/didClose", {"textDocument": {"uri": uri}})
    c.sync()
    for p in problems:
        print(f"FAIL: {rel}: {p}")
    return len(problems)


for path in roots:
    rel = os.path.relpath(path, root)
    status, cli = _lsp.cli_diagnostics(rig, path, os.path.dirname(path))
    if status != 1 or not cli:
        print(f"FAIL: {rel}: `rig check` exited {status} with {len(cli)} diagnostics")
        failed += 1
        continue
    got = _lsp.lsp_diagnostics(c, path)
    if sorted(got) != sorted(cli):
        failed += 1
        print(f"FAIL: {rel}: the server's diagnostics differ from `rig check`'s")
        for d in sorted(set(cli) - set(got)):
            print("  only rig check:", d)
        for d in sorted(set(got) - set(cli)):
            print("  only rig lsp:  ", d)
        continue

    # As typed: the same text with a comment line after it.
    with open(path, encoding="utf-8", errors="surrogateescape", newline="") as f:
        text = f.read()
    edited = text + ("#\n" if text.endswith("\n") else "\n#\n")
    uri = _lsp.uri(path)
    c.notify("textDocument/didOpen", {"textDocument": {"uri": uri, "languageId": "rig", "version": 1, "text": text}})
    c.sync()
    c.notify("textDocument/didChange", {"textDocument": {"uri": uri, "version": 2}, "contentChanges": [{"text": edited}]})
    notes = [n["params"] for n in c.sync() if n.get("method") == "textDocument/publishDiagnostics"]
    c.notify("textDocument/didClose", {"textDocument": {"uri": uri}})
    c.sync()
    if len(notes) != 1 or notes[0]["uri"] != uri:
        failed += 1
        print(f"FAIL: {rel}: a change published {len(notes)} times")
        continue
    # The editor's view of the text, whole and cut short at three places.
    for cut in (len(text), len(text) // 3, len(text) // 2, 2 * len(text) // 3):
        failed += editor_view(text[:cut], rel)

    as_typed = [(_lsp.path_of(uri), d["range"]["start"]["line"], d["range"]["start"]["character"],
                 _lsp.severity(d), d["message"]) for d in notes[0]["diagnostics"]]
    if as_typed:
        typed += 1
        if sorted(as_typed) != sorted(cli):
            failed += 1
            print(f"FAIL: {rel}: the parse errors as typed differ from `rig check`'s diagnostics")
            for d in sorted(set(cli) - set(as_typed)):
                print("  only rig check:", d)
            for d in sorted(set(as_typed) - set(cli)):
                print("  only as typed: ", d)

c.request("shutdown")
status, err = c.finish()
if status != 0 or err:
    failed += 1
    print(f"FAIL: rig lsp exited {status}: {err}")
if typed < 100:
    failed += 1
    print(f"FAIL: only {typed} programs fail to parse; the as-typed check proves little")
print(f"{len(roots)} of {every} programs, {typed} of them parse errors as typed, {failed} failed")
sys.exit(1 if failed else 0)
PY
