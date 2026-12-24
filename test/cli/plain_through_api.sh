# timeout: 300
# A method that asks `$plain` of a type parameter of its own, called
# through an API whose method does not ask it (or the other way round):
# the call cannot pass the answer. `rig check` accepts the program, since
# it does not know which calls a program reaches, and the build stops at
# such a call, naming the method and what to write instead. A program
# that never compiles the call builds and runs.
# builds: shared
source "$ROOT/test/cli/_lib.sh"

api='api Go
  fun go[I](?@, u: ?I) -> Int
'
asks='    if $plain(I)
      return 1
    2
'
by='fun by[X: Go](x: ?X) -> Int
  x.go(?3)
'
own="obj P: Go
  n: Int = 0

  fun go[I](?@, u: ?I) -> Int
$asks"
added="add Int: Go
  fun go[I](?@, u: ?I) -> Int
$asks"
no_answer='`go` asks `$plain(I)`, itself or in what it calls, and a call through `Go` does not pass the answer, since `Go.go` does not ask; '
by_name="${no_answer}"'call it by name, `x.go(...)`, or ask it in a generic function of its own'
no_name="${no_answer}"'ask it in a generic function of its own, not in this method'

# stops <name> <text> <program>...: accepted by the check, and its build
# stops with <text>.
stops() {
    local name=$1 text=$2 out rc
    shift 2
    printf '%s\n' "$@" >"$name.rig"
    rig check "$name.rig" >/dev/null || fail $? "$name: rig check rejects it"
    out=$(rig run "$name.rig" 2>&1); rc=$?
    [[ $rc -ne 0 ]] || fail "$name: built and ran"
    expect_has "$out" "error: $name.rig:$text" "$name"
}

# runs <name> <output> <program>...
runs() {
    local name=$1 want=$2 out
    shift 2
    printf '%s\n' "$@" >"$name.rig"
    out=$(rig run "$name.rig" 2>&1) || fail $? "$name: $out"
    expect_eq "$out" "$want" "$name"
}

stops bound "7:7: $by_name" "$api" "$own" "$by" 'sub main()
  print(by(?P()))'
stops api_name "7:7: $by_name" "$api" "$own" 'sub main()
  p = P()
  print(Go.go(p, ?1))'
stops added "5:7: $no_name" "$api" "$added" "$by" 'sub main()
  print(by(?1))'
stops added_name "5:7: $no_name" "$api" "$added" 'sub main()
  n = 1
  print(n.go(?1))'
stops assoc '16:7: `go` asks `$plain(I.Item)`, itself or in what it calls' 'api Src
  type Item

  fun one(?@) -> Item from @

obj N: Src
  fun one(?@) -> Int
    4

api Go
  fun go[I: Src](?@, u: ?I) -> Int

obj P: Go
  n: Int = 0

  fun go[I: Src](?@, u: ?I) -> Int
    if $plain(I.Item)
      return 1
    2

fun by[X: Go](x: ?X) -> Int
  x.go(?N())

sub main()
  print(by(?P()))'
# A second API of the addition, whose method asks it too, still reaches
# the method.
two="$api
api Hi
  fun go[I](?@, u: ?I) -> Int
$asks
add Int: Go + Hi
  fun go[I](?@, u: ?I) -> Int
$asks
$by
fun hy[X: Hi](x: ?X) -> Int
  x.go(?3)
"
stops two "11:7: $no_name" "$two" 'sub main()
  print(by(?1))'
runs two_hi 1 "$two" 'sub main()
  print(hy(?1))'
# The API's default asks, and the type's own method does not.
default="$api$asks
obj P: Go
  n: Int = 0

  fun go[I](?@, u: ?I) -> Int"
stops default '10:7: `Go.go` asks `$plain(I)`, and this `go` does not, so a call through `Go` passes an answer it does not take; ask it here too, `_ = $plain(I)`' "$default
    9
" "$by" 'sub main()
  print(by(?P()))'

# What each error says to write.
runs way_name '1 2' "$api" "$own" 'sub main()
  p = P()
  s = String("x")
  print(p.go(?1), p.go(?s))'
runs way_fun '5 1 2' "$api" 'add Int: Go
  fun go[I](?@, u: ?I) -> Int
    5
' 'fun ask[I](p: ?Int, u: ?I) -> Int
  if $plain(I)
    return p
  p + 1
' "$by" 'sub main()
  n = 1
  s = String("x")
  print(by(?n), ask(?n, ?1), ask(?n, ?s))'
runs way_ask 9 "$default
    _ = \$plain(I)
    9
" "$by" 'sub main()
  print(by(?P()))'

# A call the program never compiles stops nothing.
runs uncalled 1 "$api" "$own" "$by" 'fun never() -> Int
  by(?P())

sub main()
  if false
    print(by(?P()))
  print(P().go(?1))'
