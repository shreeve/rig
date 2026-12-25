# timeout: 900
# builds: shared
# The failure path of the docs' channel and echo examples. Each program is
# the example as the doc has it now, with a failure put into one of its
# tasks, so an edit of a doc that loses the cure is red here: `defer
# !ch.close()` as the producer's first line, and a reader that stops where
# the connection ends.
#
# 1. As the doc has it, each ends at once with the task's error.
# 2. In the form the docs had until 24 December 2026, the channel closed on
#    the producer's last line, the four that stood still do: under seeds each
#    panics as a deadlock; built, each waits, using no CPU, and says nothing
#    more. So does the guide's line of two tasks where the first is waited
#    for before the last, though both close with the `defer`. The two echo
#    examples, which left out how much a read gave, read an ended connection
#    over and over, using a whole core: on macOS for a minute, until the
#    system resets it, and then the task's own error is not the one shown.
# 3. No other example of the docs closes a channel or leaves out what a read
#    gave: a new one comes here too.
source "$ROOT/test/cli/_lib.sh"

# How many seconds a program's first line, or its end, may take on a loaded
# machine.
SOON=120
# How many seconds a wait is watched: no CPU used and nothing said.
WATCH=5

python3 - "$ROOT" >made.txt <<'PY' || fail $? "the docs' examples: $(cat made.txt)"
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
SAY = '''use std.io

error Bad
  no

# Says at once that the task fails: other output is kept to the end.
sub fails()!
  out = io.stdout()
  (!out).write("before\\n")!
  (!out).flush()!
  return Bad.no

'''

def die(what):
    print(what)
    sys.exit(1)

def once(text, old, new, what):
    if text.count(old) != 1:
        die(f'{what}: the example has {text.count(old)} times [{old}]: bring this test up to the doc')
    return text.replace(old, new)

# For each doc, its examples that close a channel: the producers, and the
# failures to put in: the name, after which line, and when.
WANT = {
    'SPEC.md': [
        (['produce'], [('select', '    !ch.send(i)!\n', 'i == 2')]),
        (['produce'], [('poll', '    !ch.send(i)!\n', 'i == 2')]),
    ],
    'docs/CONCURRENCY.md': [(['numbers'], [('late', '    !out.send(i)!\n', 'i == 2')])],
    'docs/learn/04-concurrency.md': [
        (['numbers', 'squares'], [('first', '    !out.send(i)!\n', 'i == 2'), ('last', '    !out.send(v * v)!\n', 'v == 2')]),
    ],
}

# 3. Every runnable example that closes a channel, or leaves out what a read
# gave.
found, echo, lost = {}, {}, []
for path in sorted([*root.glob('*.md'), *root.glob('docs/*.md'), *root.glob('examples/**/*.md')]
                   + [p for d in ('learn', 'launch', 'design', 'internals') for p in root.glob(f'docs/{d}/*.md')]):
    blocks = re.findall(r'^```rig *\n(.*?)^```$', path.read_text(), re.S | re.M)
    name = str(path.relative_to(root))
    lost += [f'{name}: an example leaves out what a read gave, and 0 is the end' for b in blocks if re.search(r'_ = !\w+\.read\(', b)]
    echo.update({name: b for b in blocks if 'fun echo(' in b and 'got.len <' in b})
    here = [b for b in blocks if 'Chan[' in b and '.close()' in b]
    if here:
        found[name] = here
if {k: len(v) for k, v in found.items()} != {k: len(v) for k, v in WANT.items()}:
    die(f'the examples that close a channel are {({k: len(v) for k, v in found.items()})}: put a failure into each here')

def last_line(text, sub):
    """The form before: the channel closed on the producer's last line."""
    m = re.search(rf'^sub {sub}\(.*\n((?:  .*\n)+)', text, re.M)
    m or die(f'no sub {sub}')
    body = m[1]
    shut = re.match(r'  defer (!\w+\.close\(\))\n', body)
    if not shut:
        return text  # the doc has lost the `defer`: part 1 says so
    return text[:m.start(1)] + body[shut.end():] + f'  {shut[1]}\n' + text[m.end(1):]

def write(name, text, line, when):
    indent = re.match(' *', line)[0]
    text = once(text, line, f'{line}{indent}fails()! if {when}\n', name)
    uses = re.match(r'(?:use .*\n)*\n?', text)
    use = uses[0].strip()
    pathlib.Path(name + '.rig').write_text((use + '\n' if use else '') + SAY + text[uses.end():])

for doc, examples in WANT.items():
    for (subs, failures), text in zip(examples, found[doc]):
        for name, line, when in failures:
            write('new_' + name, text, line, when)
        for sub in subs:
            if last_line(text, sub) == text:
                lost.append(f'{doc}: `{sub}` does not close its channel with a `defer` as its first line')
OLD = [('select', 'SPEC.md', 0), ('poll', 'SPEC.md', 1),
       ('first', 'docs/learn/04-concurrency.md', 0), ('last', 'docs/learn/04-concurrency.md', 0)]
for name, doc, at in OLD:
    subs, failures = WANT[doc][at]
    text = found[doc][at]
    for sub in subs:
        text = last_line(text, sub)
    for n, line, when in failures:
        if n == name:
            write('old_' + name, text, line, when)
guide = found['docs/learn/04-concurrency.md'][0]
write('old_order', re.sub(r'^  >q!.*\n  >p!\n', '  >p!\n  >q!\n', guide, flags=re.M), '    !out.send(v * v)!\n', 'v == 2')
ECHO = {'docs/CONCURRENCY.md': ('echo', '  n = !c.read(!buf, 4096)!\n'), 'docs/STD.md': ('loop', '    n = !c.read(!buf, 4096)!\n')}
if echo.keys() != ECHO.keys():
    die(f'the echo examples are in {sorted(echo)}: put a failure into each here')
for doc, (name, line) in ECHO.items():
    write('new_' + name, echo[doc], line, 'n > 0')
    write('old_' + name, re.sub(r'break if (!c\.read\(!got, 100\)!) == 0', r'_ = \1', echo[doc]), line, 'n > 0')
pathlib.Path('lost.txt').write_text('\n'.join(lost))
PY

NEW="new_select new_poll new_late new_first new_last new_echo new_loop"
OLD="old_select old_poll old_first old_last old_order"
SPIN="old_echo old_loop"
for p in $NEW $OLD $SPIN; do
    rig build -o "$p" "$p.rig" >"$p.log" 2>&1 || fail $? "build $p: $(cat "$p.log")"
done

PIDS=()
trap '((${#PIDS[@]})) && kill -9 "${PIDS[@]}" 2>/dev/null' EXIT

# cpu <pid>: the CPU time process <pid> has used, in hundredths of a second.
cpu() {
    if [[ -r /proc/$1/stat ]]; then
        awk '{ sub(/.*\) /, ""); print $12 + $13 }' "/proc/$1/stat"
    else
        ps -o time= -p "$1" | awk -F'[:.]' '{ print ($1 * 60 + $2) * 100 + $3 }'
    fi
}

alive() { kill -0 "$1" 2>/dev/null; }

# 1. The doc's own form: 20 runs on all workers, and three seeds.
for p in $NEW; do
    for run in {1..23}; do
        seed=(env); ((run > 20)) && seed=(env RIG_SEED=$((run - 20)))
        "${seed[@]}" "$TIMEOUT_CMD" $SOON "./$p" >"$p.out" 2>"$p.err"; rc=$?
        ((rc != 124)) || fail 1 "$p, run $run: the doc's example does not end when its task fails"
        expect_rc $rc 1 "$p, run $run: $(cat "$p.err")"
        expect_has "$(cat "$p.out")" "before" "$p, run $run"
        expect_has "$(cat "$p.err")" "error: Bad.no" "$p, run $run"
    done
done

# The forms that end all the same, but have lost what makes the others end.
[[ ! -s lost.txt ]] || fail 1 "$(cat lost.txt)"

# 2. The forms that do not end.
for p in $OLD; do
    for seed in 1 2 3; do
        out=$(RIG_SEED=$seed quiet "$TIMEOUT_CMD" $SOON "./$p" 2>&1); rc=$?
        expect_rc $rc 134 "$p, seed $seed"
        expect_has "$out" "every task is waiting on another, and none can run: a deadlock" "$p, seed $seed"
    done
done
i=0
for p in $OLD $SPIN; do "./$p" >"$p.out" 2>"$p.err" & PIDS[i++]=$!; done
i=0
for p in $OLD $SPIN; do
    pid=${PIDS[i++]} till=$((SECONDS + SOON))
    until grep -qx before "$p.out"; do
        alive "$pid" || grep -qx before "$p.out" || fail 1 "$p ended before its first line: $(cat "$p.out" "$p.err")"
        ((SECONDS < till)) || fail 1 "$p gave no line in $SOON s"
        sleep 0.1
    done
done
sleep 1
used=() said=()
i=0
for p in $OLD $SPIN; do used[i]=$(cpu "${PIDS[i]}"); said[i]=$(cat "$p.out"); ((++i)); done
sleep $WATCH
i=0
for p in $OLD $SPIN; do
    pid=${PIDS[i]}
    alive "$pid" || fail 1 "$p ended, which waited for ever: $(cat "$p.out" "$p.err")"
    more=$(($(cpu "$pid") - used[i]))
    if [[ " $SPIN " == *" $p "* ]]; then
        # It reads, however little it is given.
        ((more > 0)) || fail 1 "$p is to read on, and used no CPU in $WATCH s"
    else
        # A waiting program's workers look around now and then.
        ((more <= 5)) || fail 1 "$p is to wait, and used $more hundredths of a second of CPU in $WATCH s"
    fi
    expect_eq "$(cat "$p.out")" "${said[i]}" "$p's output"
    expect_eq "$(cat "$p.err")" "" "$p's errors"
    ((++i))
done
kill -9 "${PIDS[@]}"; wait "${PIDS[@]}" 2>/dev/null
PIDS=()
exit 0
