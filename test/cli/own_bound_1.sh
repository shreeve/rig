# timeout: 300
# A method under a bound of its own that asks `$plain` of what the bound names
# gives the same verdict and the same answer in every order of the program's
# declarations, part 1 of 5 (_own_bound_lib.sh).
source "$ROOT/test/cli/_own_bound_lib.sh"

python3 "$ROOT/test/cli/_own_bound.py" --self-test || fail $? "own-bound takes different Zig for the same (above)"
own_bound 1
