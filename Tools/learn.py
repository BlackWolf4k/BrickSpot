#!/usr/bin/env python3
"""Learns how much everything counts that a picture shows at a place, from all tables on which it is known what lies where:

  - the labelled samples in Samples (…_pieces.txt),
  - what the user has said about single lights and bricks ("reports" on the storage),
  - the tables that the user has gone through and saved ("gold" on the storage). They count GOLD times as much, and they decide whether the
    result is worth having.

    Tools/learn.py             learns, and shows how good the result is on tables that it has not learned from
    Tools/learn.py --write     also writes it into Weights.swift, but only if the saved tables come out better than with the present weights, or
                               as well; build the app anew after that, and run the tests

    --keep <folder>            keeps what is read from the pictures there, so that the next run is faster. These are only numbers, no pictures.
    --gold <n>,<n>,…           tries other weights for saved tables

Needs Python 3 with numpy. Nearly all of the time goes into reading the pictures: about a quarter of an hour for 28 of them on an M2 that is used for
other things as well. Learning and comparing takes a minute or two after that.
"""
import argparse, concurrent.futures, datetime, math, multiprocessing, os, pathlib, re, subprocess, sys

os.environ.setdefault('VECLIB_MAXIMUM_THREADS', '1')
import numpy as np

# ---- Numbers to change ----

# How much more a mark on a saved table counts than anything else.
GOLD = 3
# Places where nothing right was found are far more numerous, so each of them counts less.
NOTHING = 0.5
# How strongly weights are held back, those of all pieces and what is different for clear ones. More makes them follow the examples less closely.
HOLD, HOLD_CLEAR = 0.0003, 0.0003
STEPS = 1500
# Tables with the same bricks in the same places must not judge each other. That is so if pictures were taken within this many minutes, or if at least
# this many pieces and this share of them lie the same way, even if everything has moved a little.
MINUTES, ALIKE, ALIKE_SHARE = 5, 4, 0.15

# As in Rules.swift and in Finder.swift
SURE = dict(room=0.9, flash=0.75)
DOUBTFUL_MATCH, DOUBTFUL_ALONE, DOUBTFUL_BESIDE, LAST_RESORT = 0.9, 0.2, 0.4, 0.8
CONTRARY, CONTRARY_CLEAR = dict(room=0.66, flash=0.5), 0.15

ROOT = pathlib.Path(__file__).resolve().parent.parent
PACKAGE = ROOT / 'Packages/PieceFinder'
WEIGHTS = PACKAGE / 'Sources/PieceFinder/Weights.swift'
NAMES = dict(room=('room', 'clearRoom'), flash=('flash', 'clearFlash'))

# ---- Reading the tables ----

class Table:
    """What the search finds on a table in one light, and what is known about it."""
    def __init__(self, text):
        self.pieces, rows, start, self.number, self.mark = [], [], [], [], []
        for line in text.splitlines():
            w = line.split()
            if w[0] == 'TABLE': (self.name, self.light), self.isGold = w[1].rsplit(':', 1), w[1].startswith('gold/')
            elif w[0] == 'PIECE': self.pieces.append((float(w[3]), float(w[4]), set(w[5].split(','))))
            elif w[0] in ('FOUND', 'RIVAL'):
                start.append(w[0] == 'FOUND'); self.mark.append(w[1]); self.number.append(w[3]); rows.append([float(x) for x in w[4:]])
        self.name = self.name.split('/')[-1]
        self.first = np.array(start, bool); self.group = np.cumsum(self.first) - 1; self.count = int(self.first.sum())
        self.right = np.array([m[0] == '+' for m in self.mark], bool); self.open = np.array([m == '?' for m in self.mark], bool)
        rows = np.array(rows, float).reshape(len(self.mark), 7 + 59) if self.mark else np.zeros((0, 66))
        self.clear = rows[:, 0] > 0; self.X, self.free = numbers(rows); h = rows[:, 7:]
        # The search drops what the lines in the picture contradict too much, whatever else speaks for it.
        self.bad = h[:, [38, 39, 44, 45]].sum(1) / np.maximum(1, h[:, 38:50].sum(1)) > CONTRARY[self.light] + CONTRARY_CLEAR * self.clear


def numbers(rows):
    """What the weights are learned for. Better traits may never count less than worse ones, so steps are learned, and only the first of each kind is free."""
    quantity, tilt, rise, chance, h = rows[:, 1], rows[:, 4], rows[:, 5], rows[:, 6], rows[:, 7:]
    size = np.maximum(20, h[:, :15].sum(1)); f = (60 / size) ** 0.25; out, free = [], []
    def steps(a, b, scale):
        for j in range(a, b): out.append(h[:, j:b].sum(1) * f / scale); free.append(j == a)
    for k in range(7): steps(5 * k, 5 * k + 5, 40)
    for j in range(35, 38): out.append(-h[:, j:38].sum(1) * f / 40); free.append(False)
    for k in range(2): steps(38 + 6 * k, 44 + 6 * k, 250)
    for j, scale in ((50, 60), (51, 15), (52, 1), (53, 1)): out.append(-h[:, j] * f / scale); free.append(False)
    steps(54, 59, 40)
    leans = ((tilt > 0.05) | (abs(rise) > 0.05)).astype(float)
    out += [-leans, -leans * tilt / 10, -leans * abs(rise) / 10, np.log(np.maximum(0.02, chance)) / 2, np.log(np.maximum(1, quantity)) / 2, np.log(size / 60), np.ones(len(rows))]
    return np.array(out).T.reshape(len(rows), 66), np.array(free + [False] * 5 + [True] * 2)


def swift(w):
    """Learned steps as the search uses them: one number per trait, and the extra ones."""
    t = np.zeros(59)
    for a, b, scale in [(5 * k, 5 * k + 5, 40) for k in range(7)] + [(35, 38, -40), (38, 44, 250), (44, 50, 250), (54, 59, 40)]:
        t[a:b] = np.cumsum(w[a:b]) / scale
    t[50:54] = -w[50:54] / (60, 15, 1, 1)
    return t, w[59:]


def learned(t, e):
    """The other way round."""
    w = np.zeros(66)
    for a, b, scale in [(5 * k, 5 * k + 5, 40) for k in range(7)] + [(35, 38, -40), (38, 44, 250), (44, 50, 250), (54, 59, 40)]:
        w[a:b] = np.diff(t[a:b], prepend=0) * scale
    w[50:54] = -t[50:54] * (60, 15, 1, 1); w[59:] = e
    return w


def tables(keep):
    """Asks `findtool` about every table, three at a time."""
    subprocess.run(['swift', 'build', '-c', 'release', '--product', 'findtool'], cwd=PACKAGE, check=True, stdout=subprocess.DEVNULL)
    tool = [str(PACKAGE / '.build/release/findtool'), str(ROOT / 'Library'), 'lessons']
    names = subprocess.run(tool, check=True, capture_output=True, text=True).stdout.split()
    def read(name):
        file = keep and keep / (name.replace(str(ROOT), '').strip('/').replace('/', '_').replace(':', '_') + '.txt')
        if file and file.exists(): return file.read_text()
        text = subprocess.run(['nice', *tool, name], check=True, capture_output=True, text=True).stdout
        if file: file.parent.mkdir(parents=True, exist_ok=True); file.write_text(text)
        return text
    with concurrent.futures.ThreadPoolExecutor(3) as pool: return [t for t in map(Table, pool.map(read, names)) if t.count]

# ---- Learning ----

def chances(group, count, bad, s):
    """How likely every candidate of a place is, and that none of them is right."""
    e = np.exp(np.clip(np.where(bad, -9, s), -30, 30)); z = 1 + np.bincount(group, e, count)
    return e / z[group], 1 / z


def learn(ts, gold):
    """Weights for solid pieces and for clear ones, which share what they have in common."""
    X = np.concatenate([t.X for t in ts]); clear = np.concatenate([t.clear for t in ts]); bad = np.concatenate([t.bad for t in ts]); right = np.concatenate([t.right for t in ts]).astype(float)
    offsets = np.cumsum([0] + [t.count for t in ts]); group = np.concatenate([t.group + o for t, o in zip(ts, offsets)]); count = offsets[-1]; fixed = ~ts[0].free
    hit = np.bincount(group, right, count) > 0
    # If it is known what lies there, that is right. Otherwise it is none of them, or one that nobody has said anything about.
    may = np.where(hit[group], right, np.concatenate([t.open for t in ts]))
    # Everything on a saved table counts more, also where nothing is marked. If only the marks did, the search would learn that there always is something.
    much = np.where(hit, 1, NOTHING) * np.concatenate([np.full(t.count, gold if t.isGold else 1) for t in ts]); much /= much.sum()
    n = X.shape[1]; Xc = X * clear[:, None]; w, u = np.zeros(n), np.zeros(n); w[-1] = -1
    state = [np.zeros((2, n)), np.zeros((2, n))]
    for step in range(1, STEPS + 1):
        p, none = chances(group, count, bad, X @ w + Xc @ u)
        target = p * may / np.maximum(1e-9, np.bincount(group, p * may, count) + none * ~hit)[group]
        e = much[group] * (p - target) * ~bad
        G = X.T @ e + HOLD * w; G[-1] -= HOLD * w[-1]; H = Xc.T @ e + HOLD_CLEAR * u
        for v, g, (m, q) in ((w, G, state[0]), (u, H, state[1])):
            m += 0.1 * (g - m); q += 0.001 * (g * g - q)
            v -= 0.03 * (m / (1 - 0.9 ** step)) / (np.sqrt(q / (1 - 0.999 ** step)) + 1e-8)
        w[fixed] = np.maximum(0, w[fixed]); u[fixed] = np.maximum(-w[fixed], u[fixed])
    return w, w + u

# ---- Judging ----

def lights(t, w):
    """What a picture alone would light up: for every part, its places with match and chance, the best first."""
    s = np.where(t.clear, t.X @ w[1], t.X @ w[0]); p, _ = chances(t.group, t.count, t.bad, s); s = np.where(t.bad, -9, s); out = {}
    for i in np.where(t.first)[0]: out.setdefault(t.number[i], []).append((p[i], 1 / (1 + math.exp(-max(-30, min(30, s[i])))), t.mark[i]))
    return out


def shown(found, light):
    sure = [f for f in found if f[0] > SURE[light]]; low = DOUBTFUL_BESIDE if sure else DOUBTFUL_ALONE
    rest = [f for f in found if f not in sure]; doubtful = [f for f in rest if f[0] > low and f[1] >= DOUBTFUL_MATCH]
    return sure, doubtful or ([] if sure else [f for f in rest if f[0] > DOUBTFUL_ALONE and f[1] > LAST_RESORT])


def judge(room, flash, weights):
    """As the app does it: the flash is only used for parts that are not sure in room light. Returns how many pieces have a solid light, a dashed one or
    none, and how many solid and dashed lights are wrong, for solid and for clear pieces."""
    r, f = lights(room, weights['room']), lights(flash, weights['flash']) if flash else {}
    clear = {n for t in (room, flash) if t for n, c in zip(t.number, t.clear) if c}; out = np.zeros((2, 5), int); lit = {}
    for n in set(r) | set(f):
        a = shown(r.get(n, []), 'room')
        if not a[0] and flash: a = shown(f.get(n, []), 'flash')
        for k, group in enumerate(a):
            for _, _, mark in group:
                if mark[0] == '+': lit[int(mark[1:])] = min(k, lit.get(int(mark[1:]), 2))
                elif mark == '-': out[int(n in clear)][3 + k] += 1
    for k, (_, _, elements) in enumerate(room.pieces): out[int(any(e in clear for e in elements))][lit.get(k, 2)] += 1
    return out


def alike(a, b):
    """Whether two tables show the same arrangement."""
    def time(t):
        m = re.fullmatch(r'\d{4}-\d\d-\d\d_\d{6}', t.name); return datetime.datetime.strptime(m[0], '%Y-%m-%d_%H%M%S') if m else None
    if time(a) and time(b) and abs(time(a) - time(b)) <= datetime.timedelta(minutes=MINUTES): return True
    most = 0
    # Every pair of equal pieces says how far everything may have moved.
    for x, y, e in a.pieces:
        for X, Y, E in b.pieces:
            if e & E and max(abs(X - x), abs(Y - y)) < 250:
                most = max(most, sum(any(p[2] & q[2] and math.hypot(q[0] - p[0] - X + x, q[1] - p[1] - Y + y) < 14 for q in b.pieces) for p in a.pieces))
    return most >= max(ALIKE, ALIKE_SHARE * min(len(a.pieces), len(b.pieces)))


def together(ts):
    """The names of tables that must not judge each other."""
    groups = []
    for t in ts:
        near = [g for g in groups if any(alike(t, o) for o in g)]
        groups = [g for g in groups if g not in near] + [sum(near, []) + [t]]
    return [[t.name for t in g] for g in groups]


def present():
    text = WEIGHTS.read_text(); out = {}
    for light, names in NAMES.items():
        def values(name, key): return np.array([float(x) for x in re.search(name + r' = Weights\(\s*traits: \[(.*?)\],\s*extra: \[(.*?)\]', text)[key].split(',')])
        out[light] = [learned(np.pad(values(n, 1), (0, 59 - len(values(n, 1)))), values(n, 2)) for n in NAMES[light]]
    return out


def write(weights, file=WEIGHTS):
    text = file.read_text()
    for light, names in NAMES.items():
        for name, w in zip(names, weights[light]):
            t, e = swift(w); t = t[:54] if name in ('flash', 'room') and not np.abs(t[54:]).max() > 0 else t
            new = 'traits: [%s],\n        extra: [%s]' % tuple(', '.join('%.4f' % x for x in v) for v in (t, e))
            text, n = re.subn(r'(let ' + name + r' = Weights\(\s*)traits: \[.*?\],\s*extra: \[.*?\]', lambda m: m[1] + new, text); assert n == 1
    file.write_text(text)


def isWorthIt(new, old):
    """Whether at least as many pieces have a solid light, and any light, and no more lights are wrong. Takes what `judge` returns."""
    n, o = new.sum(0), old.sum(0); return bool(n[0] >= o[0] and n[0] + n[1] >= o[0] + o[1] and n[3] + n[4] <= o[3] + o[4])


def job(a): light, left, gold = a; return a, learn([t for t in TABLES if t.light == light and t.name not in left], gold)


def main():
    global TABLES
    q = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    q.add_argument('--write', action='store_true'); q.add_argument('--keep', type=pathlib.Path); q.add_argument('--gold', default=str(GOLD)); a = q.parse_args()
    TABLES = tables(a.keep); by = {(t.name, t.light): t for t in TABLES}; names = [t.name for t in TABLES if t.light == 'room']; groups = together([by[(n, 'room')] for n in names]); tries = [float(x) for x in a.gold.split(',')]
    print(len(names), 'tables:', ' | '.join(' '.join(g) for g in groups))
    jobs = [(l, tuple(g), x) for x in tries for g in groups for l in NAMES] + [(l, (), x) for x in tries[:1] for l in NAMES]
    with multiprocessing.get_context('fork').Pool(max(1, os.cpu_count() - 3)) as pool: W = dict(pool.map(job, jobs, chunksize=1))
    old = present(); total = {}
    print('\nPieces with a solid light, a dashed one and none, then wrong lights, solid and dashed. Every table is judged with what was learned on the others,')
    print('except in "present", where the weights in use may have been learned from the same table.')
    for g in groups:
        print(' '.join(g))
        for title, weights in [('present', old)] + [('gold × %g' % x, {l: W[(l, tuple(g), x)] for l in NAMES}) for x in tries]:
            z = sum(judge(by[(n, 'room')], by.get((n, 'flash')), weights) for n in g); is_gold = any(by[(n, 'room')].isGold for n in g)
            print('  %-12s solid pieces %3d %3d %3d wrong %2d %2d | clear pieces %3d %3d %3d wrong %2d %2d' % (title, *z[0], *z[1]))
            for k in ('all', 'saved') if is_gold else ('all',): total[(k, title)] = total.get((k, title), 0) + z
    for k in ('all', 'saved'):
        print(k, 'tables')
        for (kind, title), z in total.items():
            if kind == k: print('  %-12s solid pieces %3d %3d %3d wrong %2d %2d | clear pieces %3d %3d %3d wrong %2d %2d' % (title, *z[0], *z[1]))
    if a.write:
        # The present weights may have learned from the other tables, so only the saved ones are a fair comparison.
        new, now = (total.get(('saved', t)) for t in ('gold × %g' % tries[0], 'present'))
        if new is None: print('\nNot written: there is no saved table to compare with.')
        elif isWorthIt(new, now): write({l: W[(l, (), tries[0])] for l in NAMES}); print('\nWritten to', WEIGHTS.relative_to(ROOT))
        else: print('\nNot written: the present weights are better on the saved tables.')


if __name__ == '__main__': main()
