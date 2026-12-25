#!/usr/bin/env python3
"""test/hints.py RIG FILE [--case NAME] [--allow FILE] [--run EXPECT]
[--list] [--show], or RIG --count TREE[,TREE] [--allow FILE]: a hint
never suggests code that is rejected or that behaves differently. Every
fix an error's message offers compiles, and a binding that compiles
runs and ends.

A message offers a fix as backticked code after a word that offers it
(`write`, `use`, `declare the place`, `bind`, ...), after a clause that
says what to do and a colon, or after another fix in its list
(`offered`).
Each fix is read by the first row of ROWS whose pattern finds it, else
as an expression, and applied alone to FILE: the expression at the
error's column replaced, a binding put before the statement, the
subject of the enclosing `match` or header changed, a declaration's
type or a generic's bound changed, the function's header extended, a
`use` added, a sigil removed, or a join's leaves rewritten. The program
is checked again. A fix is wrong when what it rewrote, the error's own
place, or the error's line where it rewrote none of it, draws an error
the program did not draw there, or the line still draws the error it
fixes (and when that new error offers a fix of its own, the report says
whether the two compile together). So is one whose new header leaves
out a bound that the program's header has and the message does not take
away, where the program then has any error. A fix that only uncovers a
second, real conflict elsewhere is not wrong: it is `exposed`.

Offered code that is no fix of the program (a template with `...`, a
lone sigil, or a placeholder it does not have: `?T`, `!c.set(v)`), a
row's code no one edit applies (`none`), and a fix whose place cannot
be found (`unplaced`) are listed with --list, and counted by --count
against the record in test/hints-allow, which no count may pass. If rig
crashes on a fixed program, the fix is wrong. A wrong fix fails unless
test/hints-allow lists it: a line of `CASE<TAB>FIX<TAB>CLASS: REASON`,
CASE as --case names it (`AREA: name`), CLASS `hint` (the hint is bad)
or `tool` (this tool cannot apply it). A line out of that form, listed
twice, whose fix is no longer wrong, or (under --count) whose case is
gone or no longer offers its fix fails too. The exact fixes of
the fix-it table are applied by test/rig.rip's `checkFixesApply`, and
only counted here.

With --run, each fix that compiles must also run sanitizer-clean, in
debug and with --release, and print EXPECT (test/rig.rip passes the
output of a case's fixed twin, `test "NAME fixed"`); a binding that
compiles must end within RUN_LIMIT seconds, or it is wrong; --show prints each fix's
rewritten lines. `test/rig.rip` runs this on every `fail` case whose
message offers a fix; with RIG_HINTS_LOG set, each run appends its
counts and items to that file as a JSON line. Exits 1, listing each
wrong fix, if any is.
"""
import collections, concurrent.futures, difflib, json, os, re, shutil, subprocess, sys, tempfile

# A fix a message offers: code in backticks after a word that offers it
# (`write `+a``), after a clause that says what to do and a colon (`put
# the sigil on each branch: `!a if c else !b``), after `with` when it is
# a sigil's or a header's (`copy it with `+r``), or after another fix in
# its list (`write `<a` to move it, `+a` to clone it, or `?a` to view
# it`); never in parentheses. The code ends a clause, or a word that
# says what it does follows it: `write `+a` to clone it`, not `` `match
# w` reads ``.
VERB = re.compile(r'(?:\b(?:(?<!not )write|Write|(?<!cannot )use|declare the place|it is written|did you mean|name it|remove the|bind)'
                  r'|(?:^|[;:,.] )(?:put|view|say so|exchange|bind|name|add|take|move|hold|capture|unwrap|join)\b[^;:`]*:) ?$')
WITH = re.compile(r'\bwith $')
WITH_CODE = re.compile(r'[?!<+~*^>]|(?:match|if|while|for) ')
FOLLOW = re.compile(r'$|[;,.:)?]|\s\(|\s(?:to|for|if|and|or|then|as|in|there|instead|on|with|where|which|when|so|after|before|that|at)\b')
LIST = re.compile(r'[^;:.`(]*(?:, (?:or )?| or )')


def offered(msg):
    """The spans of the backticked code `msg` offers as fixes."""
    out, last, depth, at = [], None, 0, 0
    for b in re.finditer(r'`[^`]*`', msg):
        prose = msg[at:b.start()]
        depth += prose.count('(') - prose.count(')')
        at = b.end()
        head, code = msg[:b.start()], b.group()[1:-1]
        offers = VERB.search(head) or (WITH.search(head) and WITH_CODE.match(code)) or (last is not None and LIST.fullmatch(msg[last:b.start()]))
        if code and depth <= 0 and FOLLOW.match(msg, b.end()) and offers:
            out.append(b.span())
            last = b.end()
        else:
            last = None
    return out


# Code that is no fix of its own: a template (`...`), a lone sigil or
# keyword; or code that names a placeholder the program does not have
# (`?T`, `!c.set(v)`, `Type.x`, `value`, a name of a letter or two).
# How long a fixed program may run (--run, and each binding): one that
# runs longer never ends, as a `while` whose header's value is bound
# before it may not.
RUN_LIMIT = 60

TEMPLATE = re.compile(r'\.\.\.|…|^[?!*^~<+>&%-]+$|^(catch|not|and|or|raw|pub|else)$')
PLACEHOLDER = re.compile(r'[A-Z]|[a-z]{1,2}|Type|value|key')
KEYWORDS = set('if else for in as match matches and or not fun sub obj enum error api type use pub return break '
               'loop while catch keeps from raw true false none self add extern then'.split())


def template(code, src, at):
    """Is `code`, offered at line `at` of the program `src` (its lines), no
    fix of it? It is when it is a template, or names a placeholder the fix
    does not bind and the program does not have: a capital letter that
    names no type it declares, a short name the declaration around line
    `at` does not use by then. Never when it is a sigil on a name, which
    names a place (`+h`, as the message wrote it)."""
    if TEMPLATE.search(code):
        return True
    if re.fullmatch(r'[?!*^~<+>&]*[a-z_]\w*', code):
        return False
    top = [i for i, l in enumerate(src[:at]) if l[:1].strip() and not l.startswith('#')]
    around = '\n'.join(re.sub(r'"[^"]*"|#.*', '', l) for l in src[top[-1] if top else 0:at])
    word = lambda w, text: re.search(rf'(?<![\w.]){w}\b', text)
    # The names the fix binds: before its `=`, after `as` or `for`, in a
    # closure's bars, and a parameter's or field's name before its `:`.
    binds = re.findall(r'(?:^|, then )([\w, ]+?) *=(?!=)|\bas (\w+(?:, \w+)*)|\bfor (\w+(?:, \w+)*) in\b|\|([\w, ]+)\||\b(\w+): ', code)
    bound = {w for g in binds for part in g for w in re.findall(r'\w+', part)}
    return any(PLACEHOLDER.fullmatch(w) and w not in bound and w not in KEYWORDS
               and not (re.search(rf'^(?:pub )?(?:obj|enum|type|api|error) {w}\b', '\n'.join(src), re.M) if w[0].isupper() else word(w, around))
               for w in re.findall(r'(?<![\w.])[A-Za-z_]\w*', re.sub(r'"[^"]*"', '""', code)))


# Each row: the phrasing (a pattern over the message, its code in named
# groups) and the way it is applied. The first row that finds a fix reads
# it; a row's match is one fix, and may make several edits. An offered
# fix no row reads replaces the expression at the error's column, or the
# statement (`expr`); a row whose way is `none` reads code that is
# offered but that no one edit applies.
ROWS = [
    # A join's fixes (CORE §3): the whole join, or each leaf, viewed or cloned.
    (r'^`(?P<shown>[^`]+)` may give .*?: write (?P<fixes>.*)$', 'join'),
    # A block join under a sigil: its leaves rewritten and its `?` taken
    # away, or the sigil before it changed.
    (r'write (?P<fixes>`[^`]+`(?: and `[^`]+`)*) in (?:its arm|their arms), and no `\?` before `(?P<shown>[^`]+)`', 'bare'),
    (r'write `(?P<over>\?(?:match|if|loop|\$\w+: )[^`]*)` to view each', 'over'),
    # A temporary bound first, the binding given (each one inside it
    # bound before it; a template's between double backticks), before
    # the rows that would read its statement alone.
    (r'(?:bind `[^`]+` )?to a name first: (?P<bind>(?:(?:`` .+? ``|`\w+(?:: [^`=]+)? = [^`]+`), )+)then (?P<fix>`` .+? ``|`[^`]+`)', 'bind'),
    # Code that takes more than one edit: a statement moved or split, a
    # value the writer gives.
    (r'write `(?P<code>[^`]+)` (?:as a statement|on its own line)', 'none'),
    (r'exchange it(?: instead)?: `(?P<code>[^`]+)`', 'none'),
    (r'(?:unwrap it|take (?:the value|the handle|it) out) first, `(?P<code>[^`]+)`(?:,? (?:and|then) (?:use|match) `(?P<then>[^`]+)`)?', 'none'),
    (r'write a loop that [^`]*`(?P<code>[^`]+)`', 'none'),
    (r'`(?P<code>if [?!]?[\w.]+ as \w+)`$', 'none'),  # the block moves under it
    # A temporary the message names, bound first.
    (r'bind `(?P<temp>[^`]+)` to a name first(?!:)', 'bind'),
    (r'temporary `(?P<temp>[^`]+)`[^;`]*; bind (?:the value|it) to a name first(?!:)', 'bind'),
    # A declaration's type; a generic's bound; the function's header.
    (r'declare the place `(?P<type>[^`]+)`', 'decl'),
    (r'write `\[(?P<param>\w+): (?P<bound>[^`\]]+)\]`', 'bound'),
    (r'say so: `(?P<tail>keeps [^`]+)`', 'header'),
    # A type's header, and the start of the method's written outside it.
    (r'`(?P<type>(?:obj|enum) [^`]+)`, and declare it as `(?P<method>[^`]+)`', 'outside'),
    # What an error gives up, on a line of its own after the declaration, or
    # first in what the name heads.
    (r'write `(?P<line>errdefer <\w+)` on the line after `\w+` is declared, line (?P<row>\d+)', 'after'),
    (r'write `(?P<line>errdefer <\w+)` as the first line of the (?:block that `\w+`, on line (?P<row>\d+), heads|(?P<body>function|closure))', 'after'),
    # A method moved out of its type's body, under the header given.
    (r'declare the method outside it, `(?P<method>(?:pub )?(?:fun|sub) [^`]+)`', 'away'),
    # An API taken off a type's header, and the method that meets it
    # declared in an addition.
    (r'take `(?P<api>[^`]+)` off the header and write `(?P<add>add [^`]+)`', 'addition'),
    # A method's header up to its parameters, its type's named in order.
    (r"^write `(?P<method>(?:fun|sub) [^`]+)`: a method names its type's parameters", 'renamed'),
    # A module named first, then its name used.
    (r'write `use (?P<use>[\w.]+)`(?:, then `(?P<fix>[^`]+)`)?', 'use'),
    (r'write `(?P<fix>[^`]+)`, with `use (?P<use>[\w.]+)`', 'use'),
    # The subject of the enclosing header (and a leaf moved out of it).
    (r'take the subject with `(?P<subject>[^`]+)` and move it with `(?P<fix>[^`]+)`', 'subject'),
    (r'(?:or|with|write|, ) ?`(?P<subject>(?:match|if|while|for) [^`]+|[^`]+ as \w+)`', 'subject'),
    (r'(?:\b[Ww]rite|: |, ) ?`(?P<subject>(?:pub )?(?:fun|sub|obj|enum|add|use) [^`]+)`', 'subject'),
    # A call that names both its meanings, rewritten whole.
    (r"^`(?P<old>[^`]+)` could be an? \S+'s own [^;]*; write `(?P<fix>[^`]+)`(?: or `(?P<other>[^`]+)`$)?", 'call'),
    # A name dropped where its scope ends, in the method the message names.
    (r'^`(?P<of>\w+)\[.*\]\.(?P<in>\w+)` breaks a rule in the generic body.*throw it away with `(?P<discard><\w+)` where that scope ends', 'discard'),
    # A sigil taken away; a name replaced.
    (r'remove the `(?P<sigil>[^`]+)`(?P<block> before the block)?', 'remove'),
    (r'^`(?P<old>\w+)` is (?:bound|assigned)[^;]*; name it `(?P<fix>_)`', 'rename'),
    (r'unbound (?:name|type) `(?P<old>[^`]+)`; did you mean `(?P<fix>[^`]+)`', 'rename'),
]
ROWS = [(re.compile(p), how) for p, how in ROWS]


def fixes(msg):
    """The fixes `msg` offers, as (how, groups); and each offered code
    that is not mechanical, as (why, code)."""
    out, skipped, taken = [], [], set()
    ticks = [b.span() for b in re.finditer(r'`[^`]*`', msg)]
    for pat, how in ROWS:
        for m in pat.finditer(msg):
            spans = [t for t in ticks if m.start() <= t[0] and t[1] <= m.end()]
            if any(t in taken for t in spans):
                continue
            taken.update(spans)
            g = {k: v for k, v in m.groupdict().items() if v is not None}
            if how == 'bind' and 'bind' in g:
                g['bind'] = ', then '.join(unquote(c) for c in re.findall(r'`` .+? ``|`[^`]+`', g['bind']))
                g['fix'] = unquote(g['fix'])
            code = shown(how, g)
            if how == 'none':
                skipped.append(('none', code))
            else:
                out.append((how, g))
    for s, e in offered(msg):
        if (s, e) in taken:
            continue
        out.append(('expr', {'code': msg[s + 1:e - 1]}))
    return out, skipped


def unquote(quoted):
    """The code between a message's backticks, single or double."""
    return quoted[3:-3] if quoted.startswith('`` ') else quoted[1:-1]


def shown(how, g):
    if how == 'join':
        return ' and '.join(g['tokens']) if 'tokens' in g else g['fixes']
    if how == 'bare':
        return f"{g['fixes']}, no ? before {g['shown']}"
    if how == 'bound':
        return f"[{g['param']}: {g['bound']}]"
    return ', then '.join('use ' + g[k] if k == 'use' else g[k] for k in ('bind', 'temp', 'type', 'method', 'add', 'tail', 'use', 'subject', 'sigil', 'over', 'fix', 'other', 'discard', 'line', 'code') if k in g)


# A token of a line: text, a name, a number, an operator, or a character.
TOKEN = re.compile(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|[@$]?\w+|\.\.=?|->|=>|[=!<>]=|\?\?|\S')
OPEN, CLOSE = '([{', ')]}'


def spans(text):
    """The balanced spans of tokens of `text`, as (start, end); a prefix
    sigil stays with what it touches."""
    toks = [m.span() for m in TOKEN.finditer(text)]
    out = []
    for i, (s, _) in enumerate(toks):
        p = toks[i - 1] if i else None
        # A sigil, or an enum literal's `.`, touching the token after it,
        # where no operand ends before it.
        if p and p[1] == s and text[p[0]:p[1]] in set('?!<+~*^>&.') and not re.match(r'[\w)\]"]', text[p[0] - 1:p[0]] or ' '):
            continue
        depth = 0
        for j in range(i, len(toks)):
            t = text[toks[j][0]:toks[j][1]]
            depth += (t in OPEN) - (t in CLOSE)
            if depth < 0:
                break
            if depth == 0:
                out.append((s, toks[j][1]))
    return out


def assigns(text):
    return len(re.findall(r'(?<![=!<>:])=(?![=>])', text))


def names(text):
    return collections.Counter(re.findall(r'[@$]?\w+', text))


def replace(line, col, fix, anywhere=False):
    """`line` with the expression at 0-based `col` (or, `anywhere`, any
    one) replaced by `fix`, and the columns it took. Of the balanced
    spans holding the column with as many `=` as `fix`, whose text gives
    at least half of `fix`, or whose operand `fix` holds (`<r` as
    `String(r)`, `.no` as `return Bad.no`), the one that leaves no name
    twice (`(<c).push(1)` as `!c.push(1)`, not `(<c)!c.push(1)`), then
    one that starts at the column, then the one `fix` keeps most of and
    changes least, then the shortest. A fix that starts as the statement
    does replaces all of it. None if no span is like it."""
    body = len(line) - len(line.lstrip())
    first = TOKEN.match(line, body)
    if anywhere and first and fix.split()[0] == first.group() and line.strip() != fix:
        return line[:body] + fix, (body, len(line[:body] + fix))
    best, was, adds = None, names(line), names(fix)
    for s, e in spans(line):
        old = line[s:e]
        if s < body or old == fix or assigns(old) != assigns(fix) or (not anywhere and not s <= col < e):
            continue
        kept = sum(b.size for b in difflib.SequenceMatcher(None, old, fix, autojunk=False).get_matching_blocks())
        core = old.lstrip('?!<+~*^>&')
        held = re.match(r'[A-Za-z_@(]', core) is not None and re.search(r'(?<![\w.])' + re.escape(core) + r'(?!\w)', fix) is not None
        # A bare member, `.no`, whose set `fix` names (`return Bad.no`).
        bare = old[0] == '.' and not re.match(r'[\w)\]"]', line[s - 1:s])
        held = held or bare and re.search(r'\w' + re.escape(old) + '$', fix) is not None
        if 2 * kept < len(fix) and not held:
            continue
        # A name the line holds no more of than before, or than `fix` does.
        now = names(line[:s] + fix + line[e:])
        twice = sum(max(0, k - max(was[n], adds[n])) for n, k in now.items())
        key = (-twice, s == col, 2 * kept - len(old), s - e)
        if best is None or key > best[0]:
            best = (key, s, e)
    if best is None:
        return None
    _, s, e = best
    return line[:s] + fix + line[e:], (s, s + len(fix))


def indent(text):
    return len(text) - len(text.lstrip())


def lead_of(text):
    return text[:indent(text)]


def headers(lines, at):
    """Line `at` (1-based) and the lines that hold it in their blocks,
    innermost first."""
    out, depth = [at], indent(lines[at - 1])
    for r in range(at - 1, 0, -1):
        t = lines[r - 1]
        if t.strip() and indent(t) < depth:
            out.append(r)
            depth = indent(t)
    return out


def quoted(line, col, msg, fix):
    """`line` with the code a message opens by quoting (`a -1`: ...),
    where it stands at the error's column, rewritten as `fix` (as `a - 1`,
    the column at its `-`); None if it does not stand there or `fix` is no
    rewrite of it."""
    q = re.match(r'`([^`]+)`: ', msg)
    if not q or q.group(1) == fix:
        return None
    q = q.group(1)
    if names(fix) - names(q):
        return None  # it quotes a part, and the fix is the whole (`bump(!arr[0])`)
    for m in re.finditer(re.escape(q), line):
        kept = sum(b.size for b in difflib.SequenceMatcher(None, q, fix, autojunk=False).get_matching_blocks())
        if m.start() <= col < m.end() and 2 * kept >= len(fix):
            return line[:m.start()] + fix + line[m.end():], (m.start(), m.start() + len(fix))
    return None


def apply(lines, at, col, how, g, msg=''):
    """`lines` with one fix applied, and the columns it rewrote, as
    {row: (start, end)} (a whole new line is (0, its length)); None if
    its place cannot be found."""
    lines = list(lines)
    text = lines[at - 1]
    lead = text[:indent(text)]
    def put(row, done):
        if done is None:
            return False
        lines[row - 1], edit[row] = done
        return True
    edit = {}
    if how == 'expr':
        if not put(at, quoted(text, col, msg, g['code']) or replace(text, col, g['code']) or replace(text, col, g['code'], anywhere=True)):
            return None
        # The value written for a view of a temporary takes the place of
        # the view: a `?` left over it would view a temporary again.
        if msg.startswith('a view of the temporary') and msg.endswith('for a value of its own'):
            t, (s, e) = lines[at - 1], edit[at]
            if t[max(s - 2, 0):s] == '?(' and t[e:e + 1] == ')':
                put(at, (t[:s - 2] + t[s:e] + t[e + 1:], (s - 2, e - 2)))
            elif t[max(s - 1, 0):s] == '?':
                put(at, (t[:s - 1] + t[s:], (s - 1, e - 1)))
    elif how == 'bind':
        if g.get('temp', '').startswith('.'):
            return None  # a bare variant bound takes the type the writer names
        if 'bind' in g:
            # The line the temporary is on, where the error may be on one
            # after it (an arm's): the one at or above it that holds the
            # first value bound.
            first = g['bind'].split(', then ')[0].split(' = ', 1)[1]
            at = next((r for r in range(at, max(at - 20, 0), -1) if first in lines[r - 1]), None)
            if at is None:
                return None
            text = lines[at - 1]
            lead = text[:indent(text)]
        if 'bind' not in g and (re.match(r'\s*(else|elif)\b', text) or '=>' in text):
            return None  # a branch or an arm, which nothing goes before
        # A binding the message wrote goes before the line as written,
        # an `else` or an arm's too, where the check finds it wrong.
        # Each binding on a line of its own, the innermost first.
        binds = g['bind'].split(', then ') if 'bind' in g else ['hint_tmp = ' + g['temp']]
        for k, b in enumerate(binds):
            lines.insert(at - 1 + k, lead + b)
            edit[at + k] = (0, len(lead + b))
        row = at + len(binds)
        if 'bind' in g:
            # The statement written again, the temporary's name in it:
            # what it rewrote is what differs from the line.
            new = lead + g['fix']
            i = len(os.path.commonprefix([text, new]))
            j = len(os.path.commonprefix([text[i:][::-1], new[i:][::-1]]))
            ok = put(row, (new, (i, max(len(new) - j, i + 1))))
        else:
            i = text.find(g['temp'])
            ok = put(row, (text[:i] + 'hint_tmp' + text[i + len(g['temp']):], (i, i + 8)) if i >= 0 else None)
        if not ok:
            return None
    elif how == 'after':
        # Past the statement on line `row`, whose own lines are deeper or
        # close a bracket; or first in the block line `row` heads.
        first = 'the first line of' in msg
        if 'row' in g:
            r = int(g['row'])
        else:
            # A generic's body, whose function or method the message opens with.
            of = re.match(r'`(?:.*\]\.)?(\w+)(?:\[.*?\])?` breaks a rule in the generic body', msg)
            header = r'\s*(pub\s+)?(inline\s+)?(fun|sub)\b' if g['body'] == 'function' else r'.*\|[^|]*\|\s*(#.*)?$'
            r = next((r for r in (range(1, len(lines) + 1) if of else headers(lines, at)) if re.match(header + (rf'.*\b{of[1]}\b' if of else ''), lines[r - 1])), None)
            if r is None:
                return None
        deep = indent(lines[r - 1]) + (2 if first else 0)
        while not first and r < len(lines) and lines[r].strip() and (indent(lines[r]) > deep or lines[r].strip()[0] in ')]'):
            r += 1
        lines.insert(r, ' ' * deep + g['line'])
        edit[r + 1] = (0, len(lines[r]))
    elif how == 'decl':
        m = re.match(r'^(\s*\w+: )(.+?) =', text)
        if not m or not put(at, (m.group(1) + g['type'] + text[m.end(2):], (m.start(2), m.start(2) + len(g['type'])))):
            return None
    elif how == 'bound':
        # The parameter in a header's `[...]`, its bound replaced.
        for r in headers(lines, at):
            t = lines[r - 1]
            m = re.search(r'(?<=[\[ ])' + re.escape(g['param']) + r'(?::[^,\]]*)?(?=[,\]])', t)
            if m and put(r, (t[:m.start()] + f"{g['param']}: {g['bound']}" + t[m.end():], (m.start(), m.start() + len(g['param']) + 2 + len(g['bound'])))):
                break
        else:
            return None
    elif how == 'header':
        r = next((r for r in headers(lines, at) if re.match(r'\s*(pub\s+)?(fun|sub)\b', lines[r - 1])), None)
        if r is None:
            return None
        t = re.sub(r' keeps .*$', '', lines[r - 1].rstrip())
        put(r, (t + ' ' + g['tail'], (len(t) + 1, len(t) + 1 + len(g['tail']))))
    elif how == 'call':
        s = next((m.start() for m in re.finditer(re.escape(g['old']), text) if m.start() <= col < m.end()), None)
        if s is None:
            return None
        put(at, (text[:s] + g['fix'] + text[s + len(g['old']):], (s, s + len(g['fix']))))
    elif how == 'outside':
        # The type's header wherever it is, and at the error `Name[...].m`.
        kind, name = re.match(r'(\w+) (\w+)', g['type']).groups()
        r = next((r for r, t in enumerate(lines, 1) if re.match(rf'(pub )?{kind} {name}\b', t)), None)
        m = re.search(rf"\b{name}\[.*?\]\.{g['method'].rsplit('.', 1)[1]}(?=\()", text)
        if r is None or m is None:
            return None
        s = 4 if lines[r - 1].startswith('pub ') else 0
        put(r, (lines[r - 1][:s] + g['type'], (s, s + len(g['type']))))
        put(at, (text[:m.start()] + g['method'] + text[m.end():], (m.start(), m.start() + len(g['method']))))
    elif how in ('away', 'addition', 'renamed'):
        # The method at the error: its header, from its `(` or its own
        # `[` on, and its body.
        r = next((r for r in headers(lines, at) if re.match(r'\s*(pub\s+)?(fun|sub)\b', lines[r - 1])), None)
        if r is None:
            return None
        t = lines[r - 1]
        m = re.match(r'(\s*)((?:pub\s+)?(?:fun|sub)) (\w+)(\[)?', t)
        if m.group(4):
            # `Name[...].m` outside the body; `m[...]` in it, whose
            # brackets named the type's parameters.
            depth, k = 0, m.end(3)
            while True:
                depth += (t[k] == '[') - (t[k] == ']')
                k += 1
                if depth == 0:
                    break
        else:
            k = m.end(3)
        rest = re.sub(r'^\.\w+', '', t[k:])
        if how == 'renamed':
            put(r, (g['method'] + rest, (0, len(g['method']))))
            return lines, edit
        end = r
        while end < len(lines) and (not lines[end].strip() or indent(lines[end]) > indent(t)):
            end += 1
        body = [x[indent(t):] for x in lines[r:end]]
        while body and not body[-1].strip():
            body.pop()
        # Its lines stay, empty, so that every other keeps its number.
        lines[r - 1:end] = [''] * (end - r + 1)
        if how == 'away':
            new = [g['method'] + rest] + body
        else:
            name = re.match(r'\.(\w+)', t[k:])
            h = next((i for i, x in enumerate(lines) if re.match(r'(pub )?(obj|enum) ' + m.group(3) + r'\b', x)), None)
            if name is None or h is None:
                return None
            head, apis = lines[h].rsplit(']: ', 1) if ']: ' in lines[h] else (lines[h], '')
            left = [a for a in apis.split(' + ') if a != g['api']]
            if len(left) == len(apis.split(' + ')):
                return None
            put(h + 1, (head + ']' + (': ' + ' + '.join(left) if left else ''), (len(head), len(lines[h]))))
            new = [g['add'], '  ' + m.group(2) + ' ' + name.group(1) + rest] + ['  ' + x if x else x for x in body]
        lines.append('')
        for x in new:
            lines.append(x)
            edit[len(lines)] = (0, len(x))
    elif how == 'discard':
        # The last line of the block that declares the name, in method `in`
        # of type `of`; before a function's value, where that is the block.
        name = g['discard'][1:]
        top = next((r for r, t in enumerate(lines, 1) if re.match(rf"(pub )?(obj|enum) {g['of']}\b", t)), None)
        def end(r):
            k = r + 1
            while k <= len(lines) and (not lines[k - 1].strip() or indent(lines[k - 1]) > indent(lines[r - 1])):
                k += 1
            while not lines[k - 2].strip():
                k -= 1
            return k
        fun = top and next((r for r in range(top + 1, end(top)) if re.match(rf"\s+(pub )?(fun|sub) {g['in']}\b", lines[r - 1])), None)
        rows = fun and [r for r in range(fun, end(fun)) if re.search(rf'\bas {name}\b|\bfor {name} in\b|^\s*{name} = |\b{name}: ', lines[r - 1])]
        if not rows or len(rows) > 1:
            return None
        r = rows[0]
        if re.match(rf'\s*{name} = ', lines[r - 1]):
            head = next(h for h in headers(lines, r)[1:])
            lead = lead_of(lines[r - 1])
        else:
            head, lead = r, lead_of(lines[r])
        k = end(head)
        if head == fun and '->' in lines[fun - 1]:
            k -= 1
        lines.insert(k - 1, lead + g['discard'])
        edit[k] = (0, len(lead + g['discard']))
    elif how == 'use':
        top = max([i + 1 for i, t in enumerate(lines) if t.startswith('use ')], default=0)
        lines.insert(top, 'use ' + g['use'])
        edit[top + 1] = (0, len(lines[top]))
        row = at + 1 if top < at else at
        if 'fix' in g and not put(row, replace(text, col, g['fix']) or replace(text, col, g['fix'], anywhere=True)):
            return None
    elif how == 'subject':
        # The header that starts as the fix does (`fun` and `sub` alike),
        # written again; else the one most like it above the error's line.
        word = lambda t: re.sub(r'^(pub )?(fun|sub)\b', 'fun', t.strip()).split(' ')[0]
        rows = headers(lines, at)
        same = [r for r in rows if word(lines[r - 1]) == word(g['subject'])]
        if same:
            r = same[0]
            put(r, (lead_of(lines[r - 1]) + g['subject'], (indent(lines[r - 1]), indent(lines[r - 1]) + len(g['subject']))))
        elif not any(put(r, replace(lines[r - 1], 0, g['subject'], anywhere=True)) for r in rows[1:]):
            return None
        if 'fix' in g and not put(at, replace(lines[at - 1], col, g['fix'])):
            return None
    elif how == 'remove' and g.get('block'):
        # The sigil before the block the error's line is in.
        form = re.compile(re.escape(g['sigil']) + r'(?=(?:if|match|loop)\b|\$\w+: )')
        r = next((r for r in headers(lines, at) if form.search(lines[r - 1])), None)
        if r is None:
            return None
        i = form.search(lines[r - 1]).start()
        put(r, (lines[r - 1][:i] + lines[r - 1][i + len(g['sigil']):], (i, i)))
    elif how == 'remove':
        i = text.rfind(g['sigil'], 0, col + 1)
        if i < 0:
            return None
        put(at, (text[:i] + text[i + len(g['sigil']):], (i, i)))
    elif how == 'rename':
        i = text.find(g['old'], col)
        if i < 0:
            return None
        put(at, (text[:i] + g['fix'] + text[i + len(g['old']):], (i, i + len(g['fix']))))
    elif how in ('join', 'bare'):
        if how == 'bare':
            g = {'shown': g['shown'], 'tokens': re.findall(r'`([^`]+)`', g['fixes'])}
            # The block is the one the `?` stands before.
            at = next((k for k in range(at, 0, -1) if '?' + g['shown'] in lines[k - 1]), 0)
            if not at:
                return None
        done = apply_join(lines, at, g)
        if done is None:
            return None
        lines, rows = done
        if how == 'bare':
            lines[rows[0] - 1] = lines[rows[0] - 1].replace('?' + g['shown'], g['shown'], 1)
        edit = {r: (0, len(lines[r - 1])) for r in rows}
    elif how == 'over':
        # The sigil before the block the error's line is in.
        r = next((r for r in headers(lines, at) if '+' + g['over'][1:] in lines[r - 1]), None)
        if r is None:
            return None
        i = lines[r - 1].index('+' + g['over'][1:])
        put(r, (lines[r - 1][:i] + g['over'] + lines[r - 1][i + len(g['over']):], (i, i + len(g['over']))))
    return lines, edit


# A join's alternatives: each names the whole join, or the leaves it rewrites.
ALT = re.compile(r'((?:`[^`]+`(?: and )?)+)(?: in (?:its|their) arms?)? (?:to view it|to clone it|to move it|for a value of its own)')
LEAF_AT = r'(^|= |else |=> |(?<![\w.])\(|\?\? |catch )'
LEAF_END = r'(?=$| if |\)|\s+else|\s+\?\?|\s+catch)'


def alternatives(how, g):
    """A join message's alternatives, or a call's two meanings, each a fix
    of its own."""
    if how == 'call' and 'other' in g:
        return [(how, {'old': g['old'], 'fix': g[k]}) for k in ('fix', 'other')]
    if how != 'join':
        return [(how, g)]
    return [('join', {'shown': g['shown'], 'tokens': re.findall(r'`([^`]+)`', a.group(1))}) for a in ALT.finditer(g['fixes'])]


def apply_join(lines, at, g):
    """A join message's alternative applied: the whole join prefixed, or
    each leaf the alternative names rewritten where it stands as a leaf,
    on the statement's lines (the one that holds the join, found up from
    the error's line, and those indented below it)."""
    shown, tokens = g['shown'], g['tokens']
    head = shown.rstrip(' :')
    # A bare join is quoted in parentheses it was not written with.
    bare = shown[1:-1] if shown.startswith('(') and shown.endswith(')') else None
    def holds(line):
        return head in line or (bare is not None and bare in line)
    start = at
    while start > 1 and not holds(lines[start - 1]):
        start -= 1
    if not holds(lines[start - 1]):
        return None
    depth = indent(lines[start - 1])
    def inside(line):
        # An `else` at the statement's own indent goes on with it.
        return not line.strip() or indent(line) > depth or (indent(line) == depth and line.lstrip().startswith('else'))
    end = start
    while end < len(lines) and inside(lines[end]):
        end += 1
    rows = list(range(start, end + 1))
    # The sigil over the whole join takes the place of a `?` written on a
    # leaf: `(?a if c else b)` as `?(a if c else b)`.
    unmarked = re.sub(r'(?<![\w)\]?])\?(?=[\w@(])', '', shown)
    if len(tokens) == 1 and tokens[0][1:] in (shown, unmarked) and tokens[0][0] in '?+':
        text = lines[start - 1]
        if shown in text:
            lines[start - 1] = text.replace(shown, tokens[0], 1)
        elif bare is not None and bare in text:
            lines[start - 1] = text.replace(bare, tokens[0], 1)
        else:
            return None
        return lines, [start]
    for tok in tokens:
        m = re.match(r'^((?:\?\? |catch )?)([?+<!])(.+)$', tok)
        if not m:
            return None
        pre, sigil, leaf = m.groups()
        # A leaf that is `e catch h` or `o ?? d` is quoted in parentheses
        # it may not be written with.
        text = re.escape(leaf) + ('|' + re.escape(leaf[1:-1]) if leaf.startswith('(') and leaf.endswith(')') else '')
        # A `?` written on the leaf already goes.
        pat = re.compile(('()' + re.escape(pre) if pre else LEAF_AT) + r'\??(?:' + text + ')' + LEAF_END)
        hit = False
        for r in rows:
            body = lines[r - 1]
            new = pat.sub(lambda x: x.group(1) + pre + sigil + leaf, body.lstrip())
            if new != body.lstrip():
                lines[r - 1] = body[:indent(body)] + new
                hit = True
        if not hit:
            return None
    return lines, rows


class Crash(Exception):
    """rig check ended outside 0 and 1 (a signal, a panic) or gave no verdict."""


def check(rig, path):
    """The errors of `path`'s check in its own file, as (line, col, text),
    and those that carry an exact fix of the fix-it table."""
    r = subprocess.run([rig, 'check', '--fixes=json', path], capture_output=True, text=True, stdin=subprocess.DEVNULL)
    last = (r.stderr.strip().splitlines() or ['?'])[-1]
    if r.returncode not in (0, 1):
        raise Crash(f'exit {r.returncode}: {last}')
    try:
        d = json.loads(r.stdout)
    except ValueError:
        raise Crash(f'no verdict: {last}')
    mine = lambda e: os.path.basename(e['file']) == os.path.basename(path) and 'never read' not in e['message']
    errors = [(e['line'], e['col'], e['message']) for e in d['errors'] + d['fixes'] if mine(e)]
    exact = {(f['line'], f['col'], f['message']) for f in d['fixes'] if f['edits'] and mine(f)}
    return sorted(errors), exact


def column_map(old, new):
    """Each 1-based column of `old` mapped to where it went in `new`."""
    out = {}
    for op, i1, i2, j1, j2 in difflib.SequenceMatcher(None, old, new, autojunk=False).get_opcodes():
        for i in range(i1, max(i2, i1 + 1)):
            out[i + 1] = (j1 + (i - i1) if op == 'equal' else j1) + 1
    return out


# A binding fix at the end of an error: `: `t = mk()`, then `keep(?t)``.
BOUND = re.compile(r': (?:(?:`` .+? ``|`\w+(?:: [^`=]+)? = [^`]+`), )+then (?:`` .+? ``|`[^`]+`)$')


HEADER = re.compile(r'\s*(?:pub )?(?:fun|sub|obj|enum|api|add)\b')
BOUNDS = re.compile(r'(?<=[\[ ])([A-Z][\w.]*): ([A-Z][^,\]:]*)(?=[,\]])')


def dropped(src, lines, msg):
    """The first bound a header of the program gives a parameter that the
    header a fix writes in its place gives it no more, as (the header's
    line, `P: B`), or None. A message that takes the bound away names it:
    `` bounds `P` by `B` ``, `` repeats `P: B` ``. A parameter the new
    header does not have has another name there."""
    def bounds(rows):
        return [(r, p, b) for r, text in rows if HEADER.match(text) for p, of in BOUNDS.findall(text) for b in of.split(' + ')]
    old, new = [], []
    for op, i1, i2, j1, j2 in difflib.SequenceMatcher(None, src, lines, autojunk=False).get_opcodes():
        if op != 'equal':
            old += enumerate(src[i1:i2], i1 + 1)
            new += enumerate(lines[j1:j2], j1 + 1)
    kept = {(p, b) for _, p, b in bounds(new)}
    said = {(p, b) for p, of in re.findall(r'bounds `([\w.]+)` by `([^`]+)`', msg) + re.findall(r'repeats `([\w.]+): ([^`]+)`', msg) for b in of.split(' + ')}
    has = {n for _, text in new if HEADER.match(text) for n in re.findall(r'\b[A-Z]\w*', text)}
    return next(((r, f'{p}: {b}') for r, p, b in bounds(old) if (p, b) not in kept | said and p.split('.')[0] in has), None)


def judge(src, lines, edit, at, col, msg, before, after, named=(), takes=(), views=()):
    """('wrong', the error) for a fix that draws an error where it wrote,
    at the error's own place, or on the error's line where it rewrote none
    of it, or that names a name the fix binds (`named`), or that uses or
    drops after its move a name the fix moves (`takes`: `<b`, then `b`
    used again), or whose own view a later use of the name it views
    conflicts with (`views`: `?w[..]`, then `w[0] = 5`), or that leaves
    the error it fixes, or that draws an error elsewhere and leaves a bound
    out of the header it writes (`dropped`); ('exposed', one) for an error
    only elsewhere;
    else ('ok', ''). An error's binding fix, which quotes its line, is
    left out when errors are compared."""
    msg = BOUND.sub('', msg)
    before = [(l, c, BOUND.sub('', t)) for l, c, t in before]
    after = [(l, c, BOUND.sub('', t)) for l, c, t in after]
    moved = {}
    for op, i1, i2, j1, j2 in difflib.SequenceMatcher(None, src, lines, autojunk=False).get_opcodes():
        for k in range(i2 - i1):
            moved[i1 + k + 1] = j1 + (k if op == 'equal' else min(k, max(j2 - j1 - 1, 0))) + 1
    own = moved.get(at, at)
    was = set()
    for l, c, t in before:
        n = moved.get(l, l)
        was.add((n, column_map(src[l - 1], lines[n - 1]).get(c, c) if n in edit else c, t))
    # The error's own place, its column mapped through any rewrite there.
    spot = column_map(src[at - 1], lines[own - 1]).get(col, col) if own in edit else col
    # The lines a rewritten statement runs on to, its brackets still open.
    rest = set()
    for l in edit:
        depth, k = 0, l
        while k <= len(lines):
            depth += sum(lines[k - 1].count(o) - lines[k - 1].count(c) for o, c in ('()', '[]', '{}'))
            if depth <= 0 or k > l + 20:
                break
            k += 1
            rest.add(k)
    def here(l, c):
        if l in rest and l not in edit:
            return True
        if l in edit:
            s, e = edit[l]
            return s - 4 <= c - 1 <= e + 3 or (l == own and abs(c - spot) <= 2)
        return l == own
    if sum(t == msg and (l == own or l in edit) for l, _, t in after) >= sum(t == msg and moved.get(l, l) == own for l, _, t in before):
        return 'wrong', f'{own}: leaves its error'
    fresh = [e for e in after if e not in was]
    after_move = lambda t: re.match(r'(?:use of|cannot drop) `(\w+)` after (?:move|it was moved)', t)
    in_view = lambda t: re.search(r'while a (?:read |write )?view of `(\w+)` is still in use', t)
    mine = [e for e in fresh if here(e[0], e[1]) or any(re.search(f'`[^`]*\\b{n}\\b', e[2]) for n in named)
            or after_move(e[2]) and after_move(e[2]).group(1) in takes
            or in_view(e[2]) and in_view(e[2]).group(1) in views]
    if mine:
        return 'wrong', '%d:%d: %s' % mine[0]
    if fresh:
        lost = dropped(src, lines, msg)
        if lost:
            return 'wrong', '%d:1: the header it writes leaves out the bound `%s`, and draws %d:%d: %s' % (*lost, *fresh[0])
        return 'exposed', '%d:%d: %s' % fresh[0]
    return 'ok', ''


def offers(before, exact, src):
    """Each fix the errors offer, once: (line, col, msg, how, g), or with
    `how` 'none' or 'template' and `g` the code, for one that is no edit
    or no fix of the program `src` (its lines)."""
    seen = set()
    for at, col, msg in before:
        if (at, col, msg) in exact:
            continue
        found, skipped = fixes(msg)
        for why, code in skipped:
            yield at, col, msg, why, code
        for how, g in (a for f in found for a in alternatives(*f)):
            key = (at, how, shown(how, g))
            if key not in seen:
                seen.add(key)
                # A binding's statement is the program's own line, written
                # again: only the code bound is new.
                new = g['bind'] if how == 'bind' and 'fix' in g else shown(how, g)
                if how not in ('join', 'bare', 'over', 'remove', 'away', 'addition', 'renamed', 'after') and template(new, src, at):
                    yield at, col, msg, 'template', shown(how, g)
                else:
                    yield at, col, msg, how, g


RECORD = re.compile(r'^# record: unplaced (\d+), none (\d+), template (\d+)$', re.M)
ALLOW = re.compile(r'([^\t]+)\t([^\t]+)\t(?:hint|tool): [^\t]*\S[^\t]*')


def allow_lines(path, case=None):
    """The allowlist's lines (of `case`, else all), as {(case, fix): line},
    and its faults: a line out of its form, with no class (`hint:` or
    `tool:`) or reason, or a case and fix listed twice."""
    out, bad = {}, []
    for n, line in enumerate(open(path) if os.path.exists(path) else [], 1):
        line = line.rstrip('\n')
        if not line.strip() or line.startswith('#') or case is not None and line.split('\t')[0] != case:
            continue
        m = ALLOW.fullmatch(line)
        if not m:
            bad.append(f'{path}:{n}: not CASE<TAB>FIX<TAB>hint:|tool: REASON')
        elif m.groups() in out:
            bad.append(f'{path}:{n}: lists {m[1]!r} and `{m[2]}` again (line {out[m.groups()]})')
        else:
            out[m.groups()] = n
    return out, bad


def count(rig, tree, allow):
    """The ratchet on the fixes no one checks: over every rejected program
    of the trees (`tree`, comma-separated: the mirror's, the docs'), the fixes the tool cannot place and those that are no one
    edit and those no fix of the program (templates), against the record
    `allow` holds. A count off its record fails (one below it is lowered in
    the same change), as does a line of `allow` out of its form, or whose
    case is gone or no longer offers its fix."""
    paths = []  # an area's programs: `name.rig`, or `name/main.rig` of several modules
    for area in sorted(e.path for t in tree.split(',') if os.path.isdir(t) for e in os.scandir(t) if e.is_dir()):
        for e in sorted(os.scandir(area), key=lambda e: e.name):
            main = os.path.join(e.path, 'main.rig')
            paths += [e.path] if e.name.endswith('.rig') else [main] if os.path.exists(main) else []
    def one(path):
        src = open(path).read().split('\n')
        n, offered = collections.Counter(), set()
        for at, col, msg, how, g in offers(*check(rig, path), src):
            offered.add(g if how in ('none', 'template') else shown(how, g))
            if how in ('none', 'template'):
                n[how] += 1
            elif apply(src, at, col - 1, how, g, msg) is None:
                n['unplaced'] += 1
        return n, offered
    with concurrent.futures.ThreadPoolExecutor(int(os.environ.get('HINTS_JOBS', '4'))) as pool:
        done = dict(zip(paths, pool.map(one, paths)))
    got = sum((n for n, _ in done.values()), collections.Counter())
    kinds = ('unplaced', 'none', 'template')
    print(f'{len(paths)} programs: ' + ', '.join(f'{k} {got[k]}' for k in kinds))
    lines, bad = allow_lines(allow)
    # Each line's case is a program of the trees (their `cases.tsv`, which
    # the mirror writes), and still offers the line's fix.
    index = {}
    for t in tree.split(','):
        if os.path.exists(os.path.join(t, 'cases.tsv')):
            for line in open(os.path.join(t, 'cases.tsv')):
                case, _, rel = line.rstrip('\n').partition('\t')
                index[case] = os.path.normpath(os.path.join(t, rel))
    norm = {os.path.normpath(p): v for p, v in done.items()}
    for (case, fix), n in sorted(lines.items(), key=lambda x: x[1]):
        if case not in index or index[case] not in norm:
            bad.append(f'{allow}:{n}: no case {case!r}: remove this line')
        elif fix not in norm[index[case]][1]:
            bad.append(f'{allow}:{n}: {case!r} no longer offers `{fix}`: remove this line')
    for b in bad:
        print('FAIL ' + b)
    rec = RECORD.search(open(allow).read()) if os.path.exists(allow) else None
    if not rec:
        print(f'FAIL no `# record: unplaced N, none N, template N` line in {allow}')
        sys.exit(1)
    want = dict(zip(kinds, map(int, rec.groups())))
    off = [k for k in kinds if got[k] != want[k]]
    for k in off:
        print(f'FAIL {k}: {got[k]}, ' + (f'above the record, {want[k]}' if got[k] > want[k] else f'below the record, {want[k]}: lower it in {allow}'))
    sys.exit(1 if bad or off else 0)


def main():
    args = sys.argv[1:]
    opt = lambda k: args[args.index(k) + 1] if k in args else None
    allow_path = opt('--allow') or os.path.join(os.path.dirname(os.path.abspath(__file__)), 'hints-allow')
    if '--count' in args:
        count(args[0], opt('--count'), allow_path)
    rig, path = args[0], args[1]
    expect = opt('--run')
    expect = expect.encode().decode('unicode_escape') if expect is not None else None
    case, listing, showing = opt('--case'), '--list' in args, '--show' in args
    listed, bad = allow_lines(allow_path, case) if case else ({}, [])
    allow = {fix: n for (_, fix), n in listed.items()}
    text = open(path).read()
    src = text.split('\n')
    before, exact = check(rig, path)
    counts = dict.fromkeys(('applied', 'ok', 'wrong', 'allowed', 'exposed', 'unplaced', 'none', 'template', 'exact'), 0)
    counts['exact'] = len(exact)
    items, used = [], set()
    work = tempfile.mkdtemp(prefix='rig-hints-')
    try:
        # A multi-module test's directory comes along, for the modules it
        # uses; any other test stands alone.
        home = os.path.join(work, 'p')
        if os.path.basename(path) == 'main.rig':
            shutil.copytree(os.path.dirname(os.path.abspath(path)), home, ignore=shutil.ignore_patterns('.zig-cache'))
        else:
            os.makedirs(home)
        target = os.path.join(home, os.path.basename(path))

        def attempt(base, errs, at, col, how, g, msg):
            done = apply(base, at, col - 1, how, g, msg)
            if done is None:
                return None
            lines, edit = done
            with open(target, 'w') as out:
                out.write('\n'.join(lines))
            if showing:
                print(f'# {at}:{col} {shown(how, g)}\n' + '\n'.join(f'  {r}: {lines[r - 1]}' for r in sorted(edit)))
            try:
                after, _ = check(rig, target)
            except Crash as e:
                return lines, [], ('crash', str(e))
            named = ['hint_tmp'] if how == 'bind' and 'bind' not in g else re.findall(r'(?:^|, then )(\w+)(?:: [^=]+)? =', g.get('bind', ''))
            takes = re.findall(r'(?<![\w.])<(\w+)', shown(how, g))
            # A view the fix adds, not one the line already makes (a
            # binding of `get(!h)` keeps the view the program made).
            views = [n for v, n in re.findall(r'(?<![\w.])([?!](\w+))', shown(how, g))
                     if not re.search(r'(?<![\w.])' + re.escape(v) + r'\b', base[at - 1])]
            return lines, after, judge(base, lines, edit, at, col, msg, errs, after, named, takes, views)

        for at, col, msg, how, g in offers(before, exact, src):
            if how in ('none', 'template'):
                counts[how] += 1
                items.append((how, f'{at}:{col}', g, '', msg))
                continue
            done = attempt(src, before, at, col, how, g, msg)
            if done is None:
                counts['unplaced'] += 1
                items.append(('unplaced', f'{at}:{col}', shown(how, g), '', msg))
                continue
            counts['applied'] += 1
            lines, after, (verdict, why) = done
            if verdict == 'crash':
                # rig crashed on the fixed program: no list passes it.
                counts['wrong'] += 1
                items.append(('wrong', f'{at}:{col}', shown(how, g), why, msg))
                bad.append(f'{path}:{at}: the hint `{shown(how, g)}` crashes rig: {why}')
                continue
            # A new error where the fix wrote that offers a fix of its
            # own: say whether the two together compile.
            if verdict == 'wrong' and not why.endswith('leaves its error'):
                l, c, t = why.split(':', 2)
                nxt = next(iter(fixes(t.strip())[0]), None)
                if nxt is not None:
                    then = attempt(lines, after, int(l), int(c), *nxt, t.strip())
                    if then is not None and then[2][0] == 'ok':
                        why += f' (it compiles with `{shown(*nxt)}` too)'
            # A fix that compiles runs as the program would: where the case
            # says what that prints (--run), it prints it; a binding, which
            # moves where a value is made, at least ends.
            if verdict == 'ok' and (expect is not None or (how == 'bind' and not after)):
                env = dict(os.environ, RIG_SANITIZE='1', RIG_OUT_DIR=os.path.join(work, 'out'))
                with open(target, 'w') as out:
                    out.write('\n'.join(lines))
                for mode in ([], ['--release']) if expect is not None else ([],):
                    try:
                        r = subprocess.run([rig, 'run'] + mode + [target], capture_output=True, text=True, env=env, stdin=subprocess.DEVNULL, timeout=RUN_LIMIT)
                    except subprocess.TimeoutExpired:
                        verdict, why = 'wrong', f'runs {mode or "debug"}: still running after {RUN_LIMIT} s'
                        break
                    if expect is not None and (r.returncode != 0 or r.stdout != expect):
                        verdict, why = 'wrong', f'runs {mode or "debug"}: status {r.returncode}, {r.stdout!r}, want {expect!r}: {r.stderr[-300:]}'
                        break
            if verdict == 'wrong' and shown(how, g) in allow:
                verdict = 'allowed'
                used.add(shown(how, g))
            counts[verdict] += 1
            items.append((verdict, f'{at}:{col}', shown(how, g), why, msg))
            if verdict == 'wrong':
                bad.append(f'{path}:{at}: the hint `{shown(how, g)}` draws: {why}')
        # A line for a fix that is no longer wrong (it compiles, or is no
        # longer offered) goes.
        for fix, n in sorted(allow.items(), key=lambda x: x[1]):
            if fix not in used:
                bad.append(f'{allow_path}:{n}: `{fix}` is not wrong now: remove this line')
    finally:
        shutil.rmtree(work, ignore_errors=True)
    if os.environ.get('RIG_HINTS_LOG'):
        with open(os.environ['RIG_HINTS_LOG'], 'a') as log:
            log.write(json.dumps({'case': case or path, 'counts': counts, 'items': items}) + '\n')
    for b in bad:
        print(b)
    if listing:
        for why, where, code, drew, msg in items:
            if why != 'ok':
                print(f'{why}\t{where}\t{code}\t{drew or msg}')
        print(' '.join(f'{k} {v}' for k, v in counts.items()))
    if counts['applied'] == 0 and expect is not None:
        print(f'{path}: no hint to apply')
        sys.exit(1)
    sys.exit(1 if bad else 0)


main()
