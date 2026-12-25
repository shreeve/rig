#!/usr/bin/env python3
"""Wrong programs: does `rig check` crash on one that the last release refuses
in order? The suite holds right programs and chosen errors; this breaks each
program of the repository a few ways, as a person's slip would, and looks for
a fault of the compiler: a signal or a panic, an "internal error", an exit
status that is not 0 or 1, a refusal that shows no error, or no end.

usage: tools/wrong-programs.py seeds OUT [--root REPO]
       tools/wrong-programs.py check OUT --rig DIR [--base DIR] [OPTION]...
       tools/wrong-programs.py join OUT --rig DIR [--base DIR] [--floor N] [OPTION]...
       tools/wrong-programs.py show OUT ID [--rig DIR]

`seeds` writes the programs it starts from to OUT (a new folder): every test
body of test/rig, every tracked .rig file, and every `rig` block of the docs.
`check` breaks and checks its part of them, the one RIPSAW_INDEX of
RIPSAW_COUNT names (`ripsaw run -n N`), or all; `join`, after every part,
prints what they found, and the verdict last: `wrong-programs GREEN` (exit 0)
or `wrong-programs RED: ...` (exit 1). `show` prints one broken program.

DIR is a tree of Rig with bin/rig and std, best a self-check build. The base
is the last release's:

  - a fault that the base has too, or a worse one, is counted, not red;
  - a program the base refuses and the new compiler accepts is listed, never
    red, by the error the base gave: a hole in a rule shows here first;
  - so is one the base accepts and the new compiler refuses, by its new
    error: a right program refused by mistake shows here.

A reviewer who did not write the change reads both lists. Each kind has one whole program, and every id.

A program's id is its seed's name and a number, and the number alone decides
how it is broken, so an id gives the same program while its seed's text is
the same.

A seed with an associated type (`type Item` in an API, `S.Item`) is broken in
every place in turn as well, since a few slips at random seldom meet what a
bound stands on: each type name misspelled (`#T1`, `#T2`, ...), each function
taken away (`#F1`), and each line of a body made an unknown name (`#L1`). 
A check that does not end in --seconds (60) is run once more by
`join`, with no other part running, before it counts.

options: --per N       programs made of each seed at random (3)
         --one-in N    only the programs whose id's checksum N divides
         --seconds S   how long a check may take (60)
"""
import collections, glob, json, os, random, re, resource, shutil, subprocess, sys, zlib

# No end in the time a part has, or a check that wants this much memory, is a
# fault too; these nest types until they take minutes, each on purpose.
MEMORY = 4 << 30
DEEP = re.compile(r"^types-closure-depth |/(fastdepth|r29_depth24_argg)\.rig #")
LONGEST = 12000  # characters of a seed

WORDS = set("""and or not if else elif match for in while loop break continue return fun sub obj enum error api add use
    pub const extern type defer errdefer catch as is matches none true false once inline test pass raw file int from do
    then with self""".split())
DECL = re.compile(r"(pub |inline |once )*(use|error|obj|enum|api|add|fun|sub|type|const|extern|raw)\b|@|[A-Z]\w*\s*=")

# ---- The programs it starts from: name -> {file: text}.


def program(lines):
    """A test's body or a doc's block as the files of a program: `file "X"`
    starts another one, and statements outside a `main` become its body."""
    files = {"main.rig": []}
    name = "main.rig"
    for l in lines:
        m = re.match(r'file "([^"]+)"', l)
        if m:
            name = m[1]
            files[name] = []
        else:
            files[name].append(l[2:] if name != "main.rig" and l.startswith("  ") else l)
    main = files["main.rig"]
    if not any(re.match(r"(pub )?(sub|fun) main\b", l) for l in main):
        top, body, declares = [], [], False
        for l in main:
            if l and l[0] not in " #":
                declares = bool(DECL.match(l))
            (top if declares or not l.strip() else body).append(l)
        if not any(l.strip() and not l.strip().startswith("#") for l in body):
            body = ["pass"]
        files["main.rig"] = top + ["", "sub main()"] + ["  " + l if l else "" for l in body]
    return {n: "\n".join(ls) + "\n" for n, ls in files.items()}


def test_bodies(path):
    """(title, program) for each case of a test file."""
    lines = open(path, newline="").read().split("\n")
    shared = [l for l in lines if l.startswith("use ")]
    i = 0
    while i < len(lines):
        m = re.match(r"""[a-z]+ ("[^"]*"|'[^']*')""", lines[i])
        i += 1
        if not m:
            continue
        if lines[i - 1].count("'''") == 1:  # a result of many lines, closed at the margin
            while i < len(lines) and lines[i] != "'''":
                i += 1
            i += 1
        body = []
        while i < len(lines) and (lines[i].startswith("  ") or not lines[i].strip()):
            body.append(lines[i][2:])
            i += 1
        text = "\n".join(body)
        uses = [u for u in shared if u not in body and re.search(r"\b%s\." % re.split(r"[. ]", u)[-1], text)]
        yield m[1][1:-1], program(uses + body)


def seeds(root):
    found = {}

    def put(name, files):
        if sum(map(len, files.values())) <= LONGEST:
            n, k = name, 1
            while n in found:
                k += 1
                n = "%s ~%d" % (name, k)
            found[n] = files

    for path in sorted(glob.glob(root + "/test/rig/*.rig.test")):
        for title, files in test_bodies(path):
            put("%s %s" % (os.path.basename(path)[:-9], title), files)
    tracked = subprocess.run(["git", "-C", root, "ls-files", "-z"], capture_output=True, text=True, check=True).stdout.split("\0")
    for path in sorted(tracked):
        if path.endswith(".rig") and not path.startswith("std/"):
            text = open(os.path.join(root, path), errors="replace", newline="").read()
            if not re.search(r"^use (?!std)", text, re.M):  # a file of a program of several is no program
                put(path, {"main.rig": text})
        elif path.endswith(".md") and "/history/" not in path:
            for block in re.findall(r"^```rig[^\n]*\n(.*?)^```", open(os.path.join(root, path)).read(), re.M | re.S):
                put("%s %08x" % (path, zlib.crc32(block.encode())), program(block.split("\n")))
    return found


# ---- One wrong program from a right one.

# What the wrong uses below call, in the program itself or in a module of its own ({pub} is then `pub `).
HELP = """
{pub}api Shapeq
  fun areaq(?@) -> Int

{pub}api Itemq
  type Item

  fun itemq(?@) -> Item from @

{pub}sub needsq[Q: Shapeq](x: ?Q)
  print(x.areaq())

{pub}sub itemsq[Q: Itemq](x: ?Q)
  y = x.itemq()
  _ = ?y

{pub}sub twoq[Q: Copy](x: Q)
  y = x
  _ = y

{pub}sub seesq(x: ?{Shapeq})
  print(x.areaq())

{pub}fun plainq[Q](x: ?Q) -> Bool
  $plain(Q)

{pub}sub takesq[Q](t: Task[Q])
  _ = ?t

{pub}sub callsq[Q](f: ?fun(Int) -> Q)
  _ = f(1)
"""
# X is a local, a parameter, or `@`; LIB is the module of HELP, or nothing; a second line is indented under the first.
USES = """X.nosuch()
!X.nosuch(1)
<X.nosuch()
print(X.nofield)
X.nofield = 1
X = 3
X = "s"
print(X == X)
print(X < X)
print(X + 1)
print(X)
for q in X|print(q)
print(X[0])
LIBneedsq(?X)
LIBneedsq(X)
LIBitemsq(?X)
LIBtwoq(X)
LIBtwoq(<X)
LIBseesq(?X)
LIBseesq(X)
print(LIBplainq(?X))
LIBtakesq(X)
LIBtakesq(<X)
LIBcallsq(?X)
X(1)
print(>X)
print(>X!)
_ = >X catch 0
!X.add(1)
!X.push(1)
X.len()
print(X.len)
match X|.a => print(1)
if X as q|print(q)
X.eq(X)
y_q = +X
y_q = *X
Shapeq.areaq(X)
X.areaq()
X.on_end()
X.check()
X.cancel()
X.wait()
return X
_ = X catch 1
_ = X?
_ = X!
X.text
X.map(|v| v)""".split("\n")


def use_line(use, x, indent, lib):
    """The lines of wrong use `use` of `x`. Only the two-line forms have a `|`
    that starts their second line."""
    use = use.replace("LIB", lib).replace("X", x)
    first, bar, second = use.partition("|")
    if bar and re.match(r"(for|match|if) ", use):
        return [indent + first, indent + "  " + second]
    return [indent + use]


def wrong_use(files, name, r):
    """A line that uses a local, a parameter, or `@` as what it may not be."""
    lines = files[name].split("\n")
    at = []
    for i, l in enumerate(lines):
        m = re.match(r"( +)(\w+)(?:: [^=]+)? = ", l)
        if m and m[2] not in WORDS:
            at.append((i, m[1], m[2]))
        m = re.match(r"( *)(?:pub )?(?:fun|sub) [\w.\[\]:, +]*\((.*)\)(?: ->.*)?$", l)
        if m:
            at += [(i, m[1] + "  ", p) for p in re.findall(r"(\w+): ", m[2])]
            if "@" in m[2]:
                at.append((i, m[1] + "  ", "@"))
    if not at:
        return False
    i, indent, x = r.choice(at)
    lib = r.random() < 0.35 and "libq.rig" not in files
    lines[i + 1 : i + 1] = use_line(r.choice(USES), x, indent, "libq." if lib else "")
    text = "\n".join(lines)
    if lib:
        files["libq.rig"] = HELP.replace("{pub}", "pub ")
        files[name] = "use libq\n" + text
    else:
        files[name] = text.rstrip("\n") + "\n" + HELP.replace("{pub}", "")
    return True


def lines_changed(files, name, r):
    """A line gone, a line twice, or a declaration gone."""
    lines = files[name].split("\n")
    i, how = r.randrange(len(lines)), r.random()
    if how < 0.6:
        del lines[i]
    elif how < 0.8:
        lines.insert(i, lines[i])
    else:
        j = i + 1
        while j < len(lines) and (lines[j].startswith(" ") or not lines[j].strip()):
            j += 1
        del lines[i:j]
    files[name] = "\n".join(lines)
    return True


def arguments(m, r):
    args = m[1].split(",")
    return "(%s)" % r.choice(["", ",".join(args[:-1]), m[1] + ", 1", ",".join(reversed(args))])


def type_arguments(m, r):
    bare, asks = re.sub(r": \w+", "", m[1]), re.sub(r": \w+", ": Shapeq", m[1])
    turned = ",".join(reversed(m[1].split(",")))
    return r.choice(["", "[%s]" % bare, "[%s]" % asks, "[%s, Int]" % m[1], "[Int]", "[Int!]", "[Task[Int!]]", "[%s]" % turned])


def header(m, r):
    if m[1]:
        return m[1] if m[2] else m[1] + ": Shapeq"
    return r.choice(["", "-> Int", "-> Int!", "-> Item", "$plain(x)", "$plain(Int!)"])


# One place that the pattern finds, written another way.
PLACES = [
    (r"(?<=\.)[a-z_]\w*", lambda m, r: m[0] + "q"),
    (r"\b[A-Z]\w*", lambda m, r: r.choice([m[0] + "q", "Int", "String", "Task[Int]", "Print", "Copy"])),
    (r"\b[a-z_]\w*", lambda m, r: m[0] + "q"),
    (r"(?<=\w)\((?!\))", lambda m, r: r.choice(["(1, ", '("s", ', "(none, "])),
    (r"(?<=[\w\]])\(([^()\n]*)\)", arguments),
    (r'\b\d+\b|"[^"\n]*"', lambda m, r: r.choice(['"s"', "3", "none", "true", "[1, 2]", "f"])),
    (r"\[([^\[\]\n]*)\]", type_arguments),
    (r"[!?&<>+*^~]", lambda m, r: r.choice(["", "!", "?", "&", "<", ">", "+", "*", "!!", "??"])),
    (
        r"^((?:pub )?(?:obj|enum|error) \w+(?:\[[^\]\n]*\])?)(: [^\n]+)?$|^add [^\n]*$|^  type Item$|-> [^\n]+$|\$plain\([^)\n]*\)",
        header,
    ),
]


def place(pattern, write):
    def change(files, name, r):
        text = files[name]
        found = [m for m in re.finditer(pattern, text, re.M) if m[0].strip() not in WORDS]
        if not found:
            return False
        m = r.choice(found)
        files[name] = text[: m.start()] + write(m, r) + text[m.end() :]
        return True

    return change


# A wrong use is as likely as seven of the others: it is what found most.
WAYS = [wrong_use] * 7 + [lines_changed] + [place(p, w) for p, w in PLACES]


def broken_once(files, r):
    """`files` with one fault put in, or None where this way finds no place."""
    new = dict(files)
    names = [n for n in sorted(new) if new[n].strip()]
    if not names:
        return None  # an empty program, or one whose only line went
    name = r.choice(names)
    return new if r.choice(WAYS)(new, name, r) and new != files else None


ASSOCIATED = re.compile(r"^ +type [A-Z]\w*\s*$|\b[A-Z]\w*\.[A-Z]", re.M)
# A line of a body that is a whole statement: no header, field, or line that the next one goes on from.
STATEMENT = re.compile(r"  +(?!(?:pub |inline |once )*(?:fun|sub|type|obj|enum|error|api|if|elif|else|for|while|match|loop|raw|defer|errdefer)\b|\w+: |[)\]}])\S.*(?<![(\[{|,])(?<!=>)")


def code(text):
    """`text` with its comments and strings blank, each place where it was."""
    return re.sub(r'"(?:\\.|[^"\\\n])*"|#[^\n]*', lambda m: " " * len(m[0]), text)


def in_turn(files):
    """Every single fault of a program with an associated type: {mark: (file, from, to, what stands there instead)}."""
    texts = {n: code(files[n]) for n in sorted(files) if n.endswith(".rig")}
    if not any(ASSOCIATED.search(t) for t in texts.values()):
        return {}
    found = collections.defaultdict(list)
    for name, text in texts.items():
        found["T"] += [(name, m.end(), m.end(), "q") for m in re.finditer(r"\b[A-Z]\w*", text)]
        found["F"] += [
            (name, m.start(), m.end(), "")
            for m in re.finditer(r"^( *)(?:pub |inline |once )*(?:fun|sub) .*\n(?:(?:\1 +\S.*| *)(?:\n|\Z))*", text, re.M)
        ]
        at = 0
        for line in text.split("\n"):
            bare = line.rstrip()
            if STATEMENT.fullmatch(bare):
                found["L"].append((name, at + len(bare) - len(bare.lstrip()), at + len(line), "nosuch"))
            at += len(line) + 1
    return {"%s%d" % (kind, k): place for kind, places in found.items() for k, place in enumerate(places, 1)}


def broken(name, files):
    """The wrong program with id `name`; a quarter of those with a number have two faults."""
    mark = name.rpartition(" #")[2]
    if not mark.isdigit():
        file, start, end, new = in_turn(files)[mark]
        return dict(files, **{file: files[file][:start] + new + files[file][end:]})
    r = random.Random(name)
    for _ in range(20):
        new = broken_once(files, r)
        if new:
            return (broken_once(new, r) or new) if r.random() < 0.25 else new
    return None


# ---- What a compiler does with it.

# From harmless to worst. A fault is red when it is worse than the base's.
RANK = ["accepts", "refuses", "shows no error", "does not end", "internal error", "ends with a strange status", "crashes"]
# The compiler's own lines: a place and a word or two, each ending in a colon,
# come before what it says, so no line of the program, which it shows, is one.
FRAME = re.compile(r"^(?:\S+: )*0x[0-9a-f]+ in (\S+) \(", re.M)
INTERNAL = re.compile(r"^(?:\S+: )*(internal error: .*)", re.M)
ERROR = re.compile(r"^(?:\S+: )*error: (\S.*)", re.M)


class Compiler:
    def __init__(self, tree, seconds):
        self.rig, self.std, self.seconds = os.path.join(tree, "bin/rig"), os.path.join(tree, "std"), seconds
        if not os.access(self.rig, os.X_OK) or not os.path.isdir(self.std):
            sys.exit("wrong-programs: no bin/rig and std in " + tree)

    def check(self, files, folder):
        """(what it does, one of RANK, and the text that says why)."""
        shutil.rmtree(folder, ignore_errors=True)
        for name, text in files.items():
            path = os.path.join(folder, "p", name)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w", newline="") as f:
                f.write(text)
        env = dict(os.environ, RIG_STD=self.std, XDG_CACHE_HOME=folder + "/cache", RIG_OUT_DIR=folder + "/out")
        limit = lambda: resource.setrlimit(resource.RLIMIT_AS, (MEMORY, MEMORY)) if sys.platform == "linux" else None
        try:
            p = subprocess.run(
                [self.rig, "check", "main.rig"], cwd=folder + "/p", env=env, capture_output=True, stdin=subprocess.DEVNULL,
                timeout=self.seconds, preexec_fn=limit)  # fmt: skip
        except subprocess.TimeoutExpired:
            return "does not end", "no end in %g s" % self.seconds
        said = (p.stderr + p.stdout).decode("utf-8", "replace")
        frames, internal, error = FRAME.findall(said), INTERNAL.search(said), ERROR.search(said)
        why = " < ".join(frames[:4]) or (internal or error or ["", ""])[1]
        if p.returncode < 0 or frames:
            return "crashes", why or "signal %d" % -p.returncode
        if internal:
            return "internal error", kind(internal[1])
        if p.returncode not in (0, 1):
            return "ends with a strange status", "exit status %d" % p.returncode
        if p.returncode == 0:
            return "accepts", ""
        return ("refuses", kind(error[1])) if error else ("shows no error", "exit status 1 and no error")


def kind(text):
    """An error's text without its place and with no names, to group by."""
    return re.sub(r"`[^`]*`", "`_`", re.sub(r"^\S+:\d+:\d+: ", "", text))[:200]


def judge(files, new, base, folder):
    """What `new` does, and None or the finding: a fault, or a program that
    one of the two accepts and the other does not, each beside what `base`
    does."""
    does, why = new.check(files, folder)
    if not base and does in ("accepts", "refuses"):
        return does, None
    was, was_why = base.check(files, folder) if base else ("refuses", "no base")
    if does == was == "accepts" or does == "refuses" and was != "accepts":
        return does, None
    return does, dict(does=does, why=why, was=was, was_why=was_why, files=files)


# ---- The commands.


def option(args, name, default, of=str):
    if name not in args:
        return default
    i = args.index(name)
    if i + 1 == len(args):
        sys.exit("wrong-programs: %s needs a value" % name)
    value = of(args[i + 1])
    del args[i : i + 2]
    return value


def check(out, new, base, per, one_in):
    index, count = int(os.environ.get("RIPSAW_INDEX", 1)), int(os.environ.get("RIPSAW_COUNT", 1))
    found = json.load(open(out + "/seeds.json"))
    ids = [(s, "%s #%s" % (s, k)) for s in sorted(found) for k in [*range(1, per + 1), *in_turn(found[s])]]
    ids = [(s, i) for s, i in ids if zlib.crc32(i.encode()) % one_in == 0 and not DEEP.search(i)]
    did, findings, folder = collections.Counter(), [], "%s/part-%d" % (out, index)
    for s, i in ids[index - 1 :: count]:
        files = broken(i, found[s])
        if not files:
            did["no place to break"] += 1
            continue
        does, finding = judge(files, new, base, folder)
        did[does] += 1
        if finding:
            findings.append(dict(finding, id=i))
    shutil.rmtree(folder, ignore_errors=True)
    # Written whole and last: a part that died has none, and `join` says so.
    with open(folder + ".new", "w") as f:
        json.dump(dict(index=index, count=count, did=did, findings=findings), f)
    os.rename(folder + ".new", folder + ".json")
    print("part %d of %d: %d programs" % (index, count, sum(did.values())))


def show(files):
    for name, text in files.items():
        print("    ---- " + name)
        for l in text.rstrip("\n").split("\n"):
            print(("    " + l).rstrip())


def listed(title, findings, key):
    """One line a kind, the most frequent first, its ids, and the shortest of
    its programs whole."""
    kinds = collections.defaultdict(list)
    for f in findings:
        kinds[key(f)].append(f)
    print("\n%s: %d programs of %d kinds" % (title, len(findings), len(kinds)))
    for k, fs in sorted(kinds.items(), key=lambda x: (-len(x[1]), x[0])):
        fs.sort(key=lambda f: (sum(map(len, f["files"].values())), f["id"]))
        print("\n  %d %s" % (len(fs), k))
        show(fs[0]["files"])
        for f in fs:
            print("    id: " + f["id"])


def join(out, new, base, floor):
    parts = [json.load(open(p)) for p in glob.glob(out + "/part-*.json")]
    red, did = [], collections.Counter()
    counts = {p["count"] for p in parts}
    if len(counts) != 1 or {p["index"] for p in parts} != set(range(1, max(counts) + 1)):
        red.append("%d parts ended of %s" % (len(parts), max(counts, default="none")))
    findings = [f for p in parts for f in p["findings"]]
    for p in parts:
        did.update(p["did"])

    # A check that did not end may have met a busy machine: once more, alone.
    again, stuck = [f for f in findings if "does not end" in (f["does"], f["was"])], 0
    for f in again:
        if stuck == 5:
            break  # that many are a finding by themselves, and each costs a minute
        does, now = judge(f["files"], new, base, out + "/again")
        did[f["does"]] -= 1
        did[does] += 1
        findings.remove(f)
        if now:
            findings.append(dict(now, id=f["id"]))
            stuck += now["does"] == "does not end"
    shutil.rmtree(out + "/again", ignore_errors=True)
    if again:
        print("run once more, alone, for not ending: %d programs" % len(again))

    faults = [f for f in findings if f["does"] not in ("accepts", "refuses")]
    worse = [f for f in faults if RANK.index(f["does"]) > RANK.index(f["was"])]
    accepted, refused = ([f for f in findings if f["does"] == d] for d in ("accepts", "refuses"))
    listed("newly accepted, for an independent reviewer to read", accepted, lambda f: "%s: %s" % (f["was"], f["was_why"]))
    listed("newly refused, for an independent reviewer to read", refused, lambda f: f["why"])
    listed("faults that the base has too", [f for f in faults if f not in worse], lambda f: "%s: %s" % (f["does"], f["why"]))
    listed("FAULTS", worse, lambda f: "%s: %s" % (f["does"], f["why"]))
    if worse:
        red.append("%d programs with a fault%s" % (len(worse), " that the base does not have" if base else ""))
    checked = sum(did[d] for d in RANK)
    if checked < floor:
        red.append("%d programs checked, fewer than %d" % (checked, floor))
    print("\n" + ", ".join("%s %d" % (k, n) for k, n in sorted(did.items()) if n))
    print("wrong programs checked: %d" % checked)
    print("wrong-programs RED: " + "; ".join(red) if red else "wrong-programs GREEN")
    return 1 if red else 0


def main():
    args = sys.argv[1:]
    tree, base = option(args, "--rig", None), option(args, "--base", None)
    per, one_in = option(args, "--per", 3, int), option(args, "--one-in", 1, int)
    seconds, floor = option(args, "--seconds", 60, float), option(args, "--floor", 1, int)
    root = option(args, "--root", os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    if len(args) != (3 if args[:1] == ["show"] else 2) or args[0] not in ("seeds", "check", "join", "show"):
        sys.exit(__doc__)
    command, out = args[0], os.path.abspath(args[1])
    if command == "seeds":
        os.makedirs(out)  # a new one: an old run's parts are never this one's
        found = seeds(root)
        with open(out + "/seeds.json", "w") as f:
            json.dump(found, f)
        return print("seeds: %d" % len(found))
    new = Compiler(os.path.abspath(tree), seconds) if tree else None
    if command == "show":
        name = args[2].rpartition(" #")[0]
        files = broken(args[2], json.load(open(out + "/seeds.json"))[name])
        show(files)
        return new and print("%s: %s" % new.check(files, out + "/show"))
    if not new:
        sys.exit("wrong-programs: --rig is missing")
    base = Compiler(os.path.abspath(base), seconds) if base else None
    if command == "check":
        return check(out, new, base, per, one_in)
    return join(out, new, base, floor)


if __name__ == "__main__":
    sys.exit(main())
