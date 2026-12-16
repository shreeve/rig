# Rig's documentation

Each question has one home, and every other page links to it. The
journeys of [learn/](learn/README.md) teach each big idea once;
[the welcome page](learn/00-welcome.md) translates from the language
you know; [QUICK](QUICK.md) is the card to recall from; [FAQ](FAQ.md)
and [DESIGN](DESIGN.md) say why; [SYNTAX](SYNTAX.md),
[SPEC](../SPEC.md), [CORE](CORE.md), and [STD](STD.md) specify.

## Which document answers which question

| Question | Document |
|---|---|
| What is Rig, and how do I install it? | [README.md](../README.md) |
| I know Rust, Zig, Go, or Python: what is different? | [learn/00-welcome.md](learn/00-welcome.md), then [BEYOND-RUST.md](BEYOND-RUST.md) for Rust |
| What does each sigil mean? | [learn/01-sigils.md](learn/01-sigils.md) to learn, [QUICK.md](QUICK.md) to recall |
| How is memory freed with no collector? | [learn/02-ownership.md](learn/02-ownership.md), then [CORE.md](CORE.md) |
| How do errors and optionals work? | [learn/03-errors.md](learn/03-errors.md), then [SPEC §12 and §13](../SPEC.md#12-optionals) |
| How do I run things concurrently? | [learn/04-concurrency.md](learn/04-concurrency.md), then [SPEC §18](../SPEC.md#18-tasks) |
| How does concurrency work behind `f()&` and `>t`? | [CONCURRENCY.md](CONCURRENCY.md), then [design/concurrency.md](design/concurrency.md) and [internals/scheduler.md](internals/scheduler.md) |
| How do I handle text? | [learn/05-text.md](learn/05-text.md), then [design/text.md](design/text.md) and the text modules of [STD.md](STD.md) |
| What is in the standard library? | [learn/06-stdlib.md](learn/06-stdlib.md) for a tour, [STD.md](STD.md) for each module |
| How do I write a form? | [SYNTAX.md](SYNTAX.md) |
| What exactly does a form mean? | [SPEC.md](../SPEC.md) |
| Why was it designed this way? | [FAQ.md](FAQ.md), then [DESIGN.md](DESIGN.md) and [design/](design/) |
| How do `matches`, `x matches P`, and pattern alternatives work? | [design/matches.md](design/matches.md), then [SPEC](../SPEC.md) |
| How will `xs.map(f).filter(g).sum()` chains work? | [design/iterators.md](design/iterators.md) |
| Does Rig have traits or interfaces? | [design/apis.md](design/apis.md): APIs, `api Shape`, and API objects, `?{Shape}`, built in five stages |
| How fast is it, and how was that measured? | [launch/benchmarks.md](launch/benchmarks.md), and each benchmark's README under [bench/](../bench/) |
| What changed since the last release? | [CHANGELOG.md](../CHANGELOG.md) |
| What did a release bring, in brief? | [releases/](releases/), one page a release |
| How do I move code from 0.2 to 0.3? | [MIGRATING-0.3.md](MIGRATING-0.3.md) |
| What is planned? | [ROADMAP.md](ROADMAP.md), and the engineering detail in [internals/backlog.md](internals/backlog.md) |
| What does Rig guarantee, and how is it checked? | [learn/10-safety.md](learn/10-safety.md), then [formal/README.md](../formal/README.md) |
| What does a program become, and what does it cost? | [learn/11-performance.md](learn/11-performance.md), then [DESIGN's cost model](DESIGN.md#cost-model) |
| How do I work with dates, times, and zones? | [learn/12-dates.md](learn/12-dates.md), then [STD.md, std.datetime](STD.md#stddatetime) and [design/datetime.md](design/datetime.md) |
| Where do things stand right now? | [HANDOFF.md](../HANDOFF.md) |
| How do I work on the compiler? | [AGENTS.md](../AGENTS.md), then [internals/](internals/) and its [weak spots](internals/weak-spots.md) |
| How is work on Rig done: gates, machines, releases, the owner's rules? | [internals/process/](internals/process/README.md) |
| What made Rig faster or lighter? | [internals/tweaks.md](internals/tweaks.md): every speed and memory change, its gain, and its code |
| How do I write code once for many types? | [learn/07-generics.md](learn/07-generics.md), then [SPEC, Generic bodies](../SPEC.md#generic-bodies) and [design/apis.md](design/apis.md) |
| How do types share a contract, and one list hold many kinds? | [learn/08-apis.md](learn/08-apis.md), then [SPEC, APIs](../SPEC.md#apis) and [API objects](../SPEC.md#api-objects) |
| How do I test Rig code? | [learn/09-tests.md](learn/09-tests.md), then [SPEC, Tests](../SPEC.md#tests) |
| How does Rig's own test suite work? | [test/README.md](../test/README.md) and [internals/tests.md](internals/tests.md) |
| What was tried before, and what was measured? | [history/records/INDEX.md](history/records/INDEX.md) |

## Reading orders

**A newcomer**, deciding whether to care and then writing a first
program: [README](../README.md), then [the welcome page](learn/00-welcome.md)
for your language, then the journeys in order: [sigils](learn/01-sigils.md),
[ownership](learn/02-ownership.md), [errors](learn/03-errors.md),
[concurrency](learn/04-concurrency.md), [text](learn/05-text.md),
[the standard library](learn/06-stdlib.md), [generics](learn/07-generics.md),
[APIs](learn/08-apis.md), [tests](learn/09-tests.md),
[safety](learn/10-safety.md), [performance](learn/11-performance.md),
[dates and times](learn/12-dates.md). Then the
[examples](../examples/README.md), and the [FAQ](FAQ.md) when a
"why" comes up.

**A user**, writing Rig: [QUICK](QUICK.md) beside the editor,
[SYNTAX](SYNTAX.md) and [STD](STD.md) while writing, and
[SPEC](../SPEC.md) for an exact rule.

**A contributor**, changing the compiler or library:
[AGENTS](../AGENTS.md), [HANDOFF](../HANDOFF.md), [CORE](CORE.md),
[SPEC](../SPEC.md), [internals/INTERNALS](internals/INTERNALS.md),
[test/README](../test/README.md) and [internals/tests](internals/tests.md),
[ZIG-0.17](../ZIG-0.17.md),
[formal/README](../formal/README.md), the record behind a feature in
[design/](design/), and the [ROADMAP](ROADMAP.md).

## The folders

| Folder | Holds |
|---|---|
| [learn/](learn/README.md) | the journeys: one chapter for each of Rig's big ideas |
| [design/](design/) | the records of decisions that hold today: concurrency, APIs, `matches`, iterator chains, the formal plan, the mantras, JSON, text, the terminal |
| [internals/](internals/) | for contributors: the compiler and where it meets Zig, the scheduler, the tests, the weak spots, and the backlog |
| [launch/](launch/) | the launch post on concurrency, its FAQ, its benchmarks, and one server in three languages |
| [history/records/](history/records/INDEX.md) | dated designs, reviews, and measurements, indexed by question |
