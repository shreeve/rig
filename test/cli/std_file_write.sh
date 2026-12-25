# std.file.write: a whole file written, replaced, and read back, each
# missing directory on the way made with `parents: true` and a missing
# one an error without, and each failure a file.Error; in
# debug (sanitized) and --release, and from tasks.
# timeout: 300
# builds: shared
source "$ROOT/test/cli/_lib.sh"

cat >write.rig <<'EOF2'
use std.file

sub put(path: ?String, data: ?String)!
  file.write(path, data) catch |e|
    print(path, e)
    return
  if file.read(path)! as s
    print(path, s.len, s == data)
  else
    print(path, "none")

sub main()!
  put("a.txt", "one two")!
  put("a.txt", "x")!
  put("empty.txt", "")!
  put("deep/er/est/b.txt", "made")!
  file.write("deep/er/est/b.txt", "made", parents: true)!
  put("deep/er/est/b.txt", "made")!
  put("deep/c.txt", "beside")!
  put("a.txt/c.txt", "under a file")!
  put("deep", "a directory")!
  put("", "no name")!
EOF2

# The same, from tasks waited for with `>`, and bytes that are not text.
cat >tasks.rig <<'EOF2'
use std.file

fun put(path: String, n: Int) -> Bool!
  raw
    data = String()
    for i in 0..n
      !data.push(U8(i % 256))
    file.write(?path, ?data, parents: true) catch return false
    (file.read(?path)! ?? String()) == data

sub main()!
  a = put(String("t/1/a.bin"), 1000)&
  b = put(String("t/2/b.bin"), 300000)&
  errdefer <b
  c = put(String("t/1/c.bin"), 7)&
  errdefer <c
  print(>a!, >b!, >c!)
EOF2

# Bytes that are no text, and every form of text, written and read back.
printf '\xff\xfe\x00A' >x.bin
cat >bytes.rig <<'EOF2'
use std.file
use std.io

# Whether the file at `p` holds exactly `want`.
fun holds(p: ?String, want: []U8) -> Bool!
  got = file.read(p)! ?? return false
  s = ?got[..]
  return false if s.len != want.len
  for i in 0..s.len
    return false if s[i] != want[i]
  true

fun made() -> String
  String("made")

sub main()!
  bytes: List[U8] = List()
  for i in 0..1000
    !bytes.push(U8(255 - i % 256))
  file.write("b/all.bin", ?bytes, parents: true)!
  a = holds("b/all.bin", ?bytes)!
  four: [4]U8 = [0xff, 0x80, 0, 0xc3]
  file.write("b/four.bin", four)!
  file.append("b/four.bin", bytes[0..2])!
  !bytes.clear()
  !bytes.extend([0xff, 0x80, 0, 0xc3, 0xff, 0xfe])
  b = holds("b/four.bin", ?bytes)!
  file.write("b/x.bin", $embed("x.bin"))!
  c = holds("b/x.bin", $embed("x.bin"))!
  f = file.create("b/f.bin")!
  !f.write(?bytes)!
  !f.write(four)!
  !f.write("end")!
  !bytes.extend([0xff, 0x80, 0, 0xc3, 0x65, 0x6e, 0x64])
  print(a, b, c, holds("b/f.bin", ?bytes)!)

  t = String(" own ")
  v: ?String = ?t
  k = 1
  p = "b/t.txt"
  file.write(p, "lit,")!
  file.append(p, `tpl {k},`)!
  file.append(p, t)!
  file.append(p, ?t)!
  file.append(p, v)!
  file.append(p, t[1..4])!
  file.append(p, ?t[1..])!
  file.append(p, t.trim())!
  file.append(p, made())!
  file.append(p, String("new", k))!
  file.append(p, "yes" if k == 1 else `no{k}`)!
  file.append(p, data: `kw{k}`, parents: false)!
  file.append(p, t.replace(" ", "_"))!
  file.append(p, "")!
  print(file.read(p)! ?? "none")
  out = io.stdout()
  !out.write(`out {k}\n`)!
  !out.write([0x41, 0x0a])!
EOF2

# Where the program may not write; root may, so it is left out then.
cat >denied.rig <<'EOF2'
use std.file

sub main()
  for p in ["ro/a.txt", "ro/sub/a.txt"]
    file.write(p, "no", parents: true) catch |e|
      print(p, e)
EOF2

want='a.txt 7 true
a.txt 1 true
empty.txt 0 true
deep/er/est/b.txt file.Error.not_found(path: "deep/er/est/b.txt")
deep/er/est/b.txt 4 true
deep/c.txt 6 true
a.txt/c.txt file.Error.not_directory(path: "a.txt/c.txt")
deep file.Error.is_directory(path: "deep")
 file.Error.not_found(path: "")'
for mode in debug release; do
    flag=; [[ $mode == release ]] && flag=--release
    rm -rf a.txt empty.txt deep t
    out=$(RIG_SANITIZE=1 rig run $flag write.rig 2>&1); expect_rc $? 0 "$mode write: $out"
    expect_eq "$out" "$want" "$mode: written, replaced, empty, parents made, failures"
    expect_eq "$(cat deep/er/est/b.txt)" "made" "$mode: the bytes on disk"
    out=$(RIG_SANITIZE=1 rig run $flag tasks.rig 2>&1); expect_rc $? 0 "$mode tasks: $out"
    expect_eq "$out" "true true true" "$mode: from tasks"
    expect_eq "$(wc -c <t/2/b.bin | tr -d ' ')" 300000 "$mode: a 300 KB file's size"
    rm -rf b
    out=$(RIG_SANITIZE=1 rig run $flag bytes.rig 2>&1); expect_rc $? 0 "$mode bytes: $out"
    expect_eq "$out" $'true true true true\nlit,tpl 1, own  own  own ownown ownmadenew1yeskw1_own_\nout 1\nA' "$mode: bytes and text"
    expect_eq "$(od -An -tx1 b/four.bin | tr -d ' \n')" "ff8000c3fffe" "$mode: the bytes on disk"
    if [[ $(id -u) -ne 0 ]]; then
        rm -rf ro; mkdir ro; chmod 500 ro
        out=$(RIG_SANITIZE=1 rig run $flag denied.rig 2>&1); rc=$?
        chmod 700 ro
        expect_rc $rc 0 "$mode denied: $out"
        expect_eq "$out" $'ro/a.txt file.Error.denied(path: "ro/a.txt")\nro/sub/a.txt file.Error.denied(path: "ro/sub/a.txt")' "$mode: denied"
    fi
done
exit 0
