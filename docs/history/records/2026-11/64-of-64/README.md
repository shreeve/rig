# Trig beats tsrs in all 64 cells on pup (2026-11-28)

Trig on Rig `rig-64of64` (f13c8e582: worker placement #1386 and the table huge-page advice batching #1385, on main
e328e20f1), Trig `trig-64of64` (5c512b1c), raced against tsrs 0.23.0 in Trig's slots on pup (Core Ultra 9 185H, the six
P-cores and their siblings plus core 13 isolated by the race's drain; swap 0; memory unfragmented at every part's close).

| race | arms | result vs tsrs |
|---|---|---|
| slot 773 (milestone, Rig 55341aefc) | Trig fccbb650 | 59 win, 5 level, 0 loss; Mac 56 of 56 exact cells |
| slot 774 | void: every part closed fragmented, swap 2.2 GB | |
| slot 775 (clean, 12 rounds) | stack + worker placement + #1385 | 62 win, 2 level (nuxt c4 0.987, c8 0.922), 0 loss |
| slot 776 (declared before it ran: nuxt c4/c8 only, 60 rounds) | the same build | nuxt c4 0.979 [0.970, 0.989] win; nuxt c8 0.897 [0.880, 0.961] win |
| slot 777 (one full board, 24 rounds, all four parts; order-9 free blocks 495-564 at close) | Trig main 0a49f9a0 on Rig d9872e83e | 64 win, 0 level, 0 loss: nuxt c4 0.982 [0.974, 0.996], c8 0.881, c2 0.949, c1 0.916 |
| Mac board, 2026-11-28 about 14:45 MST (Mac PGO) | the same build | valid: exact cells 56 win, 0 tie, 0 loss; fast cells 7 of 7 win; tsrs within 0.4% of its standing median; A/A check 5 of 63 |

## The confirming boards

Slots 775 and 776 together showed the claim; slot 777 and the Mac board confirm it on one build, each as one board
rather than a patchwork. The claim stands on slot 777, one full pup board with all 64 cells won and memory in good
shape at the close of every part, and on the Mac board of the same build.

## What decided it

nuxt c4 was the last even cell. Trig's checkers were already faster than tsrs's when each had a core to itself; in about
one run in three Linux placed two checkers on one P-core's two hyperthreads, and that checker ran 15-45% longer. Worker
placement (src/sched.zig) restricts each worker to one thread of each physical core when the workers fit on the cores,
fast cores first; it leaves the mask alone otherwise. On plain builds, 37 rounds an arm: nuxt c4 median 8 ms faster
[-20, +2.5], p90 506 -> 484 ms, worst 516 -> 499; c8 unchanged; sibling sharing in 2 of 16 sampled runs before, none
after. The same theme fixed the Mac's fast cells: Trig ran five balanced checkers on four workers (Trig's dyn-workers fix).

## Measured and not kept

Lowering `task.workers(n)` after parsing (archive/workers-lower; with placement, the race arm lost a cell); holding memory
back while checkers run (archive/table-giveback-defer, archive/hold-giveback: flushes down, wall flat, RSS up);
donation re-use (#1364: a new loss); the Table heads (#1356: slower).

Sources: Trig's notes races/s775.txt, races/s777.txt and races/pup-776nuxt.runs; Rig's round log.
