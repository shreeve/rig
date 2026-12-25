# timeout: 300
# cpus: 4
# The programs of bench/, tools/ and examples/ check. Nothing else compiles
# most of them, so a change of the language left one behind unseen
# (bench/net/net.rig, 0.7.13). Each .rig file there is checked, by itself,
# unless NOT_ALONE names it and says why it cannot be: a new file is checked.
# A line of NOT_ALONE goes when its file does, or checks after all.
source "$ROOT/test/cli/_lib.sh"

# <path> <why it cannot be checked by itself>, a line each.
NOT_ALONE='
'

cat >loose.py <<'PY'
import concurrent.futures, os, subprocess, sys
rig, root, out, listed = sys.argv[1:5]
bad, why = [], {}
for line in filter(None, (l.strip() for l in listed.split('\n'))):
    path, _, reason = line.partition(' ')
    if not reason.strip():
        bad.append(f'NOT_ALONE does not say why {path} cannot be checked by itself')
    why[path] = reason
files = []
for top in ('bench', 'tools', 'examples'):
    found = []
    for folder, below, names in os.walk(os.path.join(root, top)):
        # What a run or a build left (.zig-cache, zig-out) is no source.
        below[:] = [d for d in below if not d.startswith('.') and d != 'zig-out']
        found += [os.path.relpath(os.path.join(folder, n), root) for n in names if n.endswith('.rig')]
    if not found:
        bad.append(f'{top}/ holds no .rig file: nothing was checked there')
    files += sorted(found)

def check(at):
    env = dict(os.environ, RIG_OUT_DIR=os.path.join(out, str(at)))
    r = subprocess.run([rig, 'check', files[at]], cwd=root, env=env, capture_output=True, text=True, errors='replace')
    return files[at], r.returncode, r.stdout + r.stderr

with concurrent.futures.ThreadPoolExecutor(4) as pool:
    for path, status, said in pool.map(check, range(len(files))):
        if path not in why:
            if status != 0:
                first = next((l for l in said.split('\n') if 'error' in l), said.strip()[-300:])
                bad.append(f'{path} does not check (exit {status}): {first}')
        elif status == 0:
            bad.append(f'{path} checks by itself: remove its line of NOT_ALONE')
bad += [f'{path} is no .rig file of bench/, tools/ or examples/: remove its line of NOT_ALONE' for path in why if path not in files]
print('\n'.join(bad) if bad else f'{len(files)} programs check, {len(why)} cannot by themselves')
sys.exit(1 if bad else 0)
PY

# The list's own rules, on a tree that breaks each.
mkdir -p tree/bench/deep tree/tools tree/examples tree/bench/.zig-cache
printf 'sub main()\n  print(1)\n' | tee tree/bench/right.rig tree/tools/listed_right.rig >tree/examples/right.rig
printf 'sub main()\n  print(gone)\n' | tee tree/bench/deep/wrong.rig tree/bench/listed_wrong.rig tree/bench/no_reason.rig >tree/bench/.zig-cache/left.rig
told=$(python3 loose.py "$RIG" "$PWD/tree" "$PWD/o" 'bench/listed_wrong.rig a part of another
tools/listed_right.rig a part of another
bench/no_reason.rig
bench/removed.rig a part of another') && fail "a tree that breaks every rule passes: $told"
expect_eq "$(sed 's/ (exit.*//' <<<"$told")" "NOT_ALONE does not say why bench/no_reason.rig cannot be checked by itself
bench/deep/wrong.rig does not check
tools/listed_right.rig checks by itself: remove its line of NOT_ALONE
bench/removed.rig is no .rig file of bench/, tools/ or examples/: remove its line of NOT_ALONE" "the rules of the list"
rm -r tree/examples/right.rig
told=$(python3 loose.py "$RIG" "$PWD/tree" "$PWD/o" '') && fail "a folder with no program passes: $told"
expect_has "$told" "examples/ holds no .rig file" "a folder with no program"

said=$(python3 loose.py "$RIG" "$ROOT" "$PWD/o" "$NOT_ALONE") || fail "$(tr '\n' ';' <<<"$said")"
echo "$said"
