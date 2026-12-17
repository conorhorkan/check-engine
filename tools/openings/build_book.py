#!/usr/bin/env python3
"""Build an openings book for any Chess.com player.

    python3 build_book.py <chess.com username> [--speeds rapid,blitz] [--months 12] [--depth 8]

What it does:
  1. Reads the player's public games from Chess.com (all speeds by default).
  2. Builds a tree of what they actually play, as White and as Black.
  3. Walks that tree against the Lichess masters database and Lichess cloud
     evaluations. On the player's own moves it keeps their habit when it is
     sound (a master move within 0.35 pawns of the best), and otherwise
     picks the best master move. On the opponent's moves it covers the
     main master replies plus anything the player meets often.
  4. Names every position from the Lichess chess-openings list (CC0).

White starts from the player's own most-played sound first move, not a fixed
one. Black covers each first move the player faces often (1.e4, 1.d4, 1.c4...).

Output: <out>/<username>.book.json, the format the app reads:
  {"meta": {...}, "nodes": {"white d4 d5": {"f": board, "me": bool, "c": [candidates]}},
   "names": {board: "ECO name"}, "fixes": [habits the book replaces]}

Lichess and Chess.com responses are cached in --cache, shared by every player,
so later players reuse earlier lookups. Standard library only.
"""
import argparse, collections, glob, json, os, re, sys, time, urllib.error, urllib.parse, urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from minichess import Pos, movetext, nm, norm, san_of, sq  # noqa: E402

UA = 'CheckEngine/0.1 (+https://github.com/conorhorkan/check-engine)'
DRAWS = {'agreed', 'repetition', 'stalemate', 'insufficient', '50move', 'timevsinsufficient'}
ECO_URL = 'https://raw.githubusercontent.com/lichess-org/chess-openings/master/{}.tsv'
SOUND = 0.35        # pawns: a move this close to the best is fine to keep
HABIT_GAMES = 5     # a move counts as a habit after this many games...
HABIT_SCORE = 45    # ...if it scored at least this %


# ---------------- fetching with a cache ----------------
class Net:
    def __init__(self, cache):
        self.cache = cache; os.makedirs(cache, exist_ok=True)
        self.files = {}; self.calls = 0

    def _store(self, name):
        if name not in self.files:
            p = os.path.join(self.cache, name)
            self.files[name] = json.load(open(p)) if os.path.exists(p) else {}
        return self.files[name]

    def save(self):
        for name, d in self.files.items():
            json.dump(d, open(os.path.join(self.cache, name), 'w'))

    def get(self, url, pause=1.0):
        req = urllib.request.Request(url, headers={'User-Agent': UA, 'Accept': 'application/json'})
        for _ in range(4):
            try:
                with urllib.request.urlopen(req, timeout=30) as r:
                    self.calls += 1; time.sleep(pause); return json.load(r)
            except urllib.error.HTTPError as e:
                if e.code == 429: print('  rate limited, waiting a minute', file=sys.stderr); time.sleep(65); continue
                return {'err': e.code}
            except Exception:
                time.sleep(3)
        return {'err': 'net'}

    def cached(self, store, key, url):
        d = self._store(store)
        if key not in d:
            d[key] = self.get(url)
            if self.calls % 25 == 0: self.save()
        return d[key]

    def masters(self, epd):
        q = urllib.parse.urlencode({'fen': epd + ' 0 1', 'moves': 12, 'topGames': 0})
        return self.cached('masters.json', epd, 'https://explorer.lichess.ovh/masters?' + q)

    def ceval(self, epd):
        q = urllib.parse.urlencode({'fen': epd + ' 0 1', 'multiPv': 5})
        return self.cached('evals.json', epd, 'https://lichess.org/api/cloud-eval?' + q)


# ---------------- 1. the player's games ----------------
def load_games(net, user, speeds, months):
    arch = net.get(f'https://api.chess.com/pub/player/{user}/games/archives', pause=0.3)
    if 'err' in arch: sys.exit(f'Chess.com has no player "{user}" ({arch["err"]})')
    games = []
    for url in arch.get('archives', [])[-months:]:
        for g in net.get(url, pause=0.3).get('games', []):
            if g.get('rules') != 'chess' or g.get('time_class') not in speeds or not g.get('pgn'): continue
            side = 'white' if g['white']['username'].lower() == user else 'black'
            res = g[side]['result']
            games.append((side, 'w' if res == 'win' else 'd' if res in DRAWS else 'l', movetext(g['pgn'])))
    return games


def build_tree(games, plies):
    tree, bad = {}, 0
    def node(k, fen): return tree.setdefault(k, {'fen': fen, 'w': 0, 'l': 0, 'd': 0, 'ch': {}})
    for side, r, mv in games:
        pos, key = Pos(), side
        n = node(key, pos.fen()); n[r] += 1
        for m in mv[:plies]:
            try: fr, to, pr = pos.san(m)
            except Exception: bad += 1; break
            pos = pos.push(fr, to, pr); m = m.rstrip('+#')
            n['ch'].setdefault(m, {'u': nm(*fr) + nm(*to) + (pr.lower() if pr else '')})
            key += ' ' + m; n = node(key, pos.fen()); n[r] += 1
    return tree, bad


def tot(n): return n['w'] + n['l'] + n['d']
def score(n): return round(100 * (n['w'] + n['d'] / 2) / tot(n)) if tot(n) else None


# ---------------- 2. the book ----------------
class Book:
    def __init__(self, net, tree, depth):
        self.net, self.T, self.depth = net, tree, depth
        self.nodes, self.fixes = {}, []

    def habit(self, key, san):
        n = self.T.get(key + ' ' + san)
        return tot(n) if n and tot(n) >= HABIT_GAMES and score(n) >= HABIT_SCORE else 0

    def faced(self, key, san):
        n = self.T.get(key + ' ' + san)
        return tot(n) if n else 0

    def candidates(self, key, pos, mine):
        epd = pos.fen()
        m = self.net.masters(epd); mv = m.get('moves', []) if isinstance(m, dict) else []
        total = sum(x['white'] + x['draws'] + x['black'] for x in mv) or 1
        c = {}
        for x in mv:
            g = x['white'] + x['draws'] + x['black']
            u = norm(pos, x['uci']); s = san_of(pos, u).rstrip('+#')
            c[s] = {'san': s, 'u': u, 'ms': round(100 * g / total, 1),
                    'mscore': round(100 * ((x['white'] if pos.w else x['black']) + x['draws'] / 2) / g) if g else None,
                    'ev': None}
        if mine:
            e = self.net.ceval(epd); pvs = e.get('pvs', []) if isinstance(e, dict) else []
            for i, p in enumerate(pvs):
                u = norm(pos, p['moves'].split()[0]); s = san_of(pos, u).rstrip('+#')
                if 'mate' in p: v = 10000 if p['mate'] > 0 else -10000
                else: v = p.get('cp', 0)
                v = v if pos.w else -v
                x = c.setdefault(s, {'san': s, 'u': u, 'ms': 0, 'mscore': None, 'ev': None})
                x['ev'] = round(v / 100, 2); x['erank'] = i
        for s, info in self.T.get(key, {'ch': {}})['ch'].items():
            c.setdefault(s, {'san': s, 'u': info['u'], 'ms': 0, 'mscore': None, 'ev': None})
        for s, x in c.items():
            n = self.T.get(key + ' ' + s)
            if n: x['you'] = {'n': tot(n), 'score': score(n)}
        return c

    def eval_after(self, pos, x):
        """Eval of a move the top-5 engine lines left out: look up the position after it."""
        u = x['u']; child = pos.push(sq(u[:2]), sq(u[2:4]), u[4:5] or None)
        e = self.net.ceval(child.fen()); pvs = e.get('pvs', []) if isinstance(e, dict) else []
        if not pvs: return None
        p = pvs[0]
        v = (10000 if p['mate'] > 0 else -10000) if 'mate' in p else p.get('cp', 0)
        return round((v if pos.w else -v) / 100, 2)   # cloud-eval is from White's side

    def pick_mine(self, key, c, ply, pos):
        for x in c.values():   # the player's own habits always get an eval
            if x['ev'] is None and self.faced(key, x['san']) >= HABIT_GAMES:
                x['ev'] = self.eval_after(pos, x)
                if x['ev'] is not None: x['erank'] = 9
        evs = [x['ev'] for x in c.values() if x['ev'] is not None]
        best = max(evs) if evs else None
        pool = [x for x in c.values() if x['ms'] >= 3 or x.get('erank') == 0 or self.habit(key, x['san'])]
        def sound(x):
            if x['ev'] is not None and best is not None: return best - x['ev'] <= SOUND
            return x['ev'] is None and x['ms'] >= 15
        good = [x for x in pool if sound(x)]
        if not good:
            good = sorted(pool, key=lambda x: -(x['ev'] if x['ev'] is not None else -99))[:1] \
                or sorted(c.values(), key=lambda x: -x['ms'])[:1]
        good.sort(key=lambda x: (-self.habit(key, x['san']), -(x['ev'] if x['ev'] is not None else -9), -x['ms']))
        pick = [good[0]]
        # Early on, keep a second sound move the player uses a lot (two systems are normal).
        played = sum(self.faced(key, s) for s in c)
        if ply <= 1 and played:
            for x in good[1:]:
                if self.habit(key, x['san']) >= 0.25 * played: pick.append(x); break
        # Record the habit the book replaces, so the app can say "you play X, the book plays Y".
        usual = max(c.values(), key=lambda x: self.faced(key, x['san']))
        if self.faced(key, usual['san']) >= HABIT_GAMES and usual not in pick:
            self.fixes.append({'at': key, 'played': usual['san'], 'games': self.faced(key, usual['san']),
                               'score': score(self.T[key + ' ' + usual['san']]), 'book': pick[0]['san'],
                               'loss': round(best - usual['ev'], 2) if best is not None and usual['ev'] is not None else None})
        return pick

    def pick_theirs(self, key, c, ply, side_games):
        cap = 3 if ply <= 4 else 2
        pick = sorted([x for x in c.values() if x['ms'] >= 10], key=lambda x: -x['ms'])[:cap]
        need = max(3 if ply <= 4 else 4, round(side_games * (0.03 if ply <= 4 else 0.05)))
        for x in sorted(c.values(), key=lambda x: -self.faced(key, x['san'])):
            if self.faced(key, x['san']) >= need and x not in pick: pick.append(x)
        return pick[:(6 if ply <= 2 else 4 if ply <= 4 else cap + 1)]

    def expand(self, key, pos, ply, side, side_games):
        mine = pos.w == (side == 'white')
        c = self.candidates(key, pos, mine)
        pick = self.pick_mine(key, c, ply, pos) if mine else self.pick_theirs(key, c, ply, side_games)
        for x in pick: x['tag'] = 'book' if mine else 'main'
        self.nodes[key] = {'f': pos.fen().split()[0], 'me': mine, 'c': list(c.values())}
        if ply >= self.depth: return
        for x in pick:
            u = x['u']
            self.expand(key + ' ' + x['san'], pos.push(sq(u[:2]), sq(u[2:4]), u[4:5] or None), ply + 1, side, side_games)


def black_roots(tree):
    b = tree.get('black')
    if not b or tot(b) < 10: return ['e4', 'd4']
    faced = sorted(b['ch'], key=lambda s: -tot(tree['black ' + s]))
    roots = [s for s in faced if tot(tree['black ' + s]) >= max(5, 0.08 * tot(b))][:4]
    return roots or ['e4', 'd4']


# ---------------- 3. names ----------------
def opening_names(net, wanted):
    names = {}
    for letter in 'abcde':
        path = os.path.join(net.cache, f'eco-{letter}.tsv')
        if not os.path.exists(path):
            with urllib.request.urlopen(urllib.request.Request(ECO_URL.format(letter), headers={'User-Agent': UA}), timeout=30) as r:
                open(path, 'wb').write(r.read())
        for line in open(path, encoding='utf-8').read().splitlines()[1:]:
            eco, name, pgn = line.split('\t')
            p = Pos()
            try:
                for m in [t for t in pgn.split() if not re.match(r'^\d+\.$', t)]:
                    fr, to, pr = p.san(m); p = p.push(fr, to, pr)
            except Exception:
                continue
            board = p.fen().split()[0]
            if board in wanted and (board not in names or len(name) > len(names[board])): names[board] = name
    return names


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('username')
    ap.add_argument('--speeds', default='bullet,blitz,rapid,daily')
    ap.add_argument('--months', type=int, default=12)
    ap.add_argument('--depth', type=int, default=8, help='plies of book (8 = 4 moves each)')
    here = os.path.dirname(os.path.abspath(__file__))
    ap.add_argument('--cache', default=os.path.join(here, '.cache'))
    ap.add_argument('--out', default=os.path.join(here, 'out'))
    a = ap.parse_args()
    user = a.username.strip().lower()
    net = Net(a.cache)

    games = load_games(net, user, set(a.speeds.split(',')), a.months)
    if not games: sys.exit(f'No {a.speeds} games for {user} in the last {a.months} months')
    tree, bad = build_tree(games, a.depth + 4)
    side_n = collections.Counter(g[0] for g in games)
    print(f'{user}: {len(games)} games ({side_n["white"]} White, {side_n["black"]} Black), {bad} unreadable')

    book = Book(net, tree, a.depth)
    try:
        book.expand('white', Pos(), 0, 'white', side_n['white'])
        roots = black_roots(tree)
        book.nodes['black'] = {'f': Pos().fen().split()[0], 'me': False, 'c': []}
        for first in roots:
            p = Pos(); fr, to, pr = p.san(first)
            book.expand('black ' + first, p.push(fr, to, pr), 1, 'black', side_n['black'])
    finally:
        net.save()

    names = opening_names(net, {n['f'] for n in book.nodes.values()})
    white_first = [x['san'] for x in book.nodes['white']['c'] if x.get('tag') == 'book']
    os.makedirs(a.out, exist_ok=True)
    out = os.path.join(a.out, f'{user}.book.json')
    json.dump({'meta': {'username': user, 'speeds': a.speeds.split(','), 'months': a.months, 'depth': a.depth,
                        'games': len(games), 'white': white_first, 'blackVs': roots, 'built': int(time.time())},
               'nodes': book.nodes, 'names': names, 'fixes': book.fixes}, open(out, 'w'))
    print(f'Book: {len(book.nodes)} positions, {len(names)} named, {net.calls} web calls -> {out}')
    print(f'  White starts {" / ".join("1." + s for s in white_first)}; Black prepared against {", ".join("1." + s for s in roots)}')
    for f in sorted(book.fixes, key=lambda f: -f['games'])[:8]:
        loss = f' (−{f["loss"]})' if f['loss'] else ''
        print(f'  habit: after "{f["at"]}" plays {f["played"]} ×{f["games"]} at {f["score"]}%{loss} → book {f["book"]}')


if __name__ == '__main__':
    main()
