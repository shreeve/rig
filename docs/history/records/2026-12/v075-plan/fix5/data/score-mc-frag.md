## Absolute medians (wall ms / peak RSS MiB)

| project | c | n | base | base (A/A) | fix4 | fix5 | half | outputs |
|---|---|---|---|---|---|---|---|---|
| Compiler | c4 | 15 | 91 / 94.0 | 92 / 94.4 | 92 / 90.7 | 93 / 91.7 | 89 / 92.7 | same |
| Compiler | c8 | 15 | 118 / 109.1 | 114 / 108.2 | 114 / 104.6 | 112 / 104.3 | 114 / 107.3 | same |
| date-fns | c4 | 15 | 149 / 204.5 | 146 / 204.6 | 150 / 204.1 | 152 / 203.5 | 155 / 204.1 | same |
| date-fns | c8 | 15 | 162 / 219.6 | 165 / 219.3 | 165 / 222.4 | 171 / 219.5 | 164 / 222.0 | same |

## Wall time: ratio of medians, 95% bootstrap CI (paired by round), in % of the reference

| project | c | base (A/A) vs base | fix4 vs base | fix5 vs base | half vs base | fix5 vs fix4 | half vs fix4 |
|---|---|---|---|---|---|---|---|
| Compiler | c4 | 1.0% slower [-10.1, 6.6] | 1.1% slower [-10.7, 6.6] | 2.1% slower [-8.5, 7.7] | 2.2% faster [-9.7, 8.7] | 1.0% slower [-4.8, 3.0] | 3.3% faster [-9.1, 5.2] |
| Compiler | c8 | 3.7% faster [-6.7, 3.8] | 2.9% faster [-7.4, 3.2] | 5.3% faster [-6.6, 3.8] | 2.9% faster [-7.9, 6.6] | 2.5% faster [-5.2, 5.5] | level [-5.9, 6.1] |
| date-fns | c4 | 1.9% faster [-4.3, 1.0] | 0.6% slower [-3.8, 5.9] | 2.0% slower [-3.9, 7.0] | 4.0% slower [-3.5, 10.0] | 1.3% slower [-4.0, 5.7] | 3.4% slower [-3.7, 9.8] |
| date-fns | c8 | 2.1% slower [-3.8, 8.6] | 2.1% slower [-5.1, 8.4] | 5.4% slower [-5.1, 11.9] | 1.5% slower [-4.8, 7.5] | 3.3% slower [-2.9, 8.6] | 0.6% faster [-4.2, 4.5] |

## Peak RSS: ratio of medians, 95% bootstrap CI (paired by round), in % of the reference

| project | c | base (A/A) vs base | fix4 vs base | fix5 vs base | half vs base | fix5 vs fix4 | half vs fix4 |
|---|---|---|---|---|---|---|---|
| Compiler | c4 | 0.4% more [-4.7, 3.6] | 3.5% less [-7.4, -1.3] | 2.5% less [-7.1, -1.3] | 1.5% less [-5.4, 0.2] | 1.0% more [-1.8, 2.1] | 2.2% more [0.3, 3.9] |
| Compiler | c8 | 0.8% less [-2.1, 2.0] | 4.1% less [-5.0, -3.2] | 4.4% less [-6.2, -3.7] | 1.7% less [-2.5, -0.5] | 0.3% less [-2.4, 0.3] | 2.6% more [1.7, 3.6] |
| date-fns | c4 | level [-1.0, 1.0] | 0.2% less [-1.4, 0.8] | 0.5% less [-1.5, 0.6] | 0.2% less [-1.4, 0.9] | 0.3% less [-1.2, 0.8] | level [-1.1, 1.1] |
| date-fns | c8 | 0.2% less [-1.1, 1.9] | 1.3% more [-0.0, 3.5] | level [-1.3, 1.8] | 1.1% more [-1.6, 2.5] | 1.3% less [-3.0, 0.6] | 0.2% less [-3.0, 1.5] |

## Bar: no median more than 1.5% slower, and the CI excludes a 2% loss (upper bound < +2.0%)

- base (A/A) vs base: worst median 2.1% slower (date-fns c8), highest upper bound +8.6% (date-fns c8); FAILS: Compiler c4 1.0% slower [-10.9, 6.3]; Compiler c8 3.7% faster [-6.7, 3.8]; date-fns c8 2.1% slower [-3.8, 8.6]
- fix4 vs base: worst median 2.1% slower (date-fns c8), highest upper bound +8.4% (date-fns c8); FAILS: Compiler c4 1.1% slower [-10.9, 6.6]; Compiler c8 2.9% faster [-7.4, 3.2]; date-fns c4 0.6% slower [-3.8, 5.9]; date-fns c8 2.1% slower [-5.1, 8.4]
- fix5 vs base: worst median 5.4% slower (date-fns c8), highest upper bound +11.9% (date-fns c8); FAILS: Compiler c4 2.1% slower [-8.5, 7.7]; Compiler c8 5.3% faster [-6.6, 4.6]; date-fns c4 2.0% slower [-3.9, 7.0]; date-fns c8 5.4% slower [-5.1, 11.9]
- half vs base: worst median 4.0% slower (date-fns c4), highest upper bound +10.0% (date-fns c4); FAILS: Compiler c4 2.2% faster [-9.7, 8.7]; Compiler c8 2.9% faster [-6.0, 6.6]; date-fns c4 4.0% slower [-3.5, 10.0]; date-fns c8 1.5% slower [-4.8, 7.5]
- fix5 vs fix4: worst median 3.3% slower (date-fns c8), highest upper bound +7.1% (date-fns c8); FAILS: Compiler c4 1.0% slower [-4.8, 4.4]; Compiler c8 2.5% faster [-5.2, 5.5]; date-fns c4 1.3% slower [-4.0, 5.7]; date-fns c8 3.3% slower [-1.9, 7.1]
- half vs fix4: worst median 3.4% slower (date-fns c4), highest upper bound +9.8% (date-fns c4); FAILS: Compiler c4 3.3% faster [-9.1, 5.2]; Compiler c8 level [-6.3, 6.1]; date-fns c4 3.4% slower [-3.7, 9.8]; date-fns c8 0.6% faster [-4.2, 4.5]
