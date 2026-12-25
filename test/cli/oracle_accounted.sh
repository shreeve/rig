# Each valid program of test/oracle/accounted, which the reference checker does
# not accept or once did not, decides as its entry says and for that reason,
# and no function in them is undecided or refused without an entry. (The file's
# head has its form.)
source "$ROOT/test/cli/_lib.sh"
ORACLE="$ROOT/bin/rig-oracle"
[[ -x $ORACLE ]] || fail $? "bin/rig-oracle is not built"

python3 -I - "$ORACLE" "$ROOT/test/oracle/accounted" <<'PY' || fail "test/oracle/accounted does not hold"
import re, subprocess, sys
oracle, path = sys.argv[1:]
heads, said, why, text, at, bad = {}, {}, {}, {}, None, []
for n, line in enumerate(open(path), 1):
    if at is None and line.startswith("#"):
        continue
    if m := re.match(r"--- (\S+)$", line):
        at = ("head", m[1])
        heads[m[1]] = ""
    elif m := re.match(r"=== (\S+) (\S+)$", line):
        if m[1] in text:
            bad.append("%s: two entries" % m[1])
        at = ("program", m[1])
        text[m[1]], said[m[1]], why[m[1]] = heads[m[2]], {}, ""
    elif at[0] == "head":
        heads[at[1]] += line
    elif m := re.match(r"ref (\S+) (incomplete .+|unknown .+|reject \S+|accept)$", line):
        said[at[1]][m[1]] = m[2]
    elif line.startswith("why "):
        why[at[1]] = line[4:].strip()
    else:
        text[at[1]] += line
for p in text:
    if not said[p] or not why[p]:
        bad.append("%s: an entry says a verdict and why" % p)
    open(p + ".rig", "w").write(text[p])
run = subprocess.run([oracle, "-v", *(p + ".rig" for p in text)], capture_output=True, text=True)
out = run.stdout + run.stderr
found = {p: {} for p in text}
judged = set()
for m in re.finditer(r"^(?:[A-Z]+ )?(\S+)\.rig (\S+) prod=\S+ ref=(\w+)(.*)$", out, re.M):
    p, function, verdict, rest = m.groups()
    judged.add((p, function))
    rest = rest.strip()
    if verdict == "reject":
        found[p][function] = "reject " + rest.split()[0]
    elif verdict != "accept":
        rest = rest.removeprefix("(").removesuffix(")").removeprefix("accepted by the older rules, with an instance undecided: ")
        found[p][function] = verdict + " " + rest
if "not judged: 0 functions of modules with type errors" not in out:
    bad.append("a program has an error of types: " + out[-300:])
for p in text:
    for function in sorted(said[p].keys() | found[p].keys()):
        a, b = said[p].get(function, "accept, as nothing is said"), found[p].get(function)
        if b is None:
            b = "accept" if (p, function) in judged else "no verdict"
        if a != b:
            bad.append("%s %s: the entry says [%s], the reference says [%s]" % (p, function, a, b))
undecided = sum(v.startswith(("incomplete", "unknown")) for f in said.values() for v in f.values())
refused = sum(v.startswith("reject") for f in said.values() for v in f.values())
accepted = sum(v == "accept" for f in said.values() for v in f.values())
print("%d programs: %d undecided, %d refused, %d accepted; %d wrong" % (len(text), undecided, refused, accepted, len(bad)))
print("\n".join(bad[:20]))
sys.exit(1 if bad or not text else 0)
PY
exit 0
