# Usage: python3 scripts/demo/build.py public/demo   (needs network access to api.scryfall.com; caches answers in scripts/demo/cache)
# Builds ManaLedger's example collection (public/demo/) from real Scryfall data.
import csv, io, json, os, random, sys, datetime
sys.path.insert(0, os.path.dirname(__file__))
from sf import collection, search, printing
from krenko import KRENKO
OUT = sys.argv[1]
rnd = random.Random(7)
os.makedirs(os.path.join(OUT, 'decks'), exist_ok=True)

def eur(c):
    p = c.get('prices', {})
    return float(p.get('eur') or p.get('eur_foil') or 0)

# ---------- decks
COMMANDER = 'Krenko, Mob Boss'
found, missing = collection([COMMANDER] + KRENKO)
assert not missing, missing
assert all(set(found[n]['color_identity']) <= {'R'} for n in KRENKO), 'colour identity'
mountains = 99 - len(KRENKO)
MAYBE = ['Goblin Guide', 'Legion Loyalist', 'Krenko, Tin Street Kingpin'][:2] + ['Tuktuk Scrapper']
krenko_txt = '// COMMANDER\n1 ' + COMMANDER + '\n\n' + '\n'.join('1 ' + n for n in KRENKO) + f'\n{mountains} Mountain\n\n// MAYBEBOARD\n' + '\n'.join('1 ' + n for n in MAYBE) + '\n'

# Budget variant: the priciest spells swapped for cheap ones.
SWAPS = {'Deflecting Swat': 'Abrade', "Jeska's Will": 'Seething Song', 'Purphoros, God of the Forge': 'Goblin Bushwhacker', 'Goblin Sharpshooter': 'Goblin Arsonist', 'Ruby Medallion': 'Guardian Idol', 'Muxus, Goblin Grandee': 'Goblin Gathering'}
alts, miss2 = collection([v for v in SWAPS.values()])
SWAPS = {k: v for k, v in SWAPS.items() if v in alts and set(alts[v]['color_identity']) <= {'R'} and v not in KRENKO}
budget = [SWAPS.get(n, n) for n in KRENKO]
budget_txt = '// COMMANDER\n1 ' + COMMANDER + '\n\n' + '\n'.join('1 ' + n for n in budget) + f'\n{mountains + (len(KRENKO) - len(budget))} Mountain\n'

# Aurelia pool: the red/white cards EDHREC ranks highest (real candidates), ~170.
POOL_CMD = 'Aurelia, the Warleader'
pool_cards = [c for c in search('id<=rw f:commander -t:basic usd<25 order:edhrec', pages=2) if c['name'] != POOL_CMD and c.get('layout') not in ('token', 'emblem')]
front = lambda n: n.split(' // ')[0]  # how people type double-faced cards
pool = [front(c['name']) for c in pool_cards][:170]
# Red staples the Krenko deck plays too (in use there while it's being played).
for n in ['Sol Ring', 'Arcane Signet', 'Lightning Greaves', 'Swiftfoot Boots', 'Chaos Warp', 'Blasphemous Act', 'Skullclamp', 'Thought Vessel', 'Mind Stone', 'Coat of Arms']:
    if n not in pool: pool.append(n)
pool_txt = '// COMMANDER\n1 ' + POOL_CMD + '\n\n' + '\n'.join('1 ' + n for n in pool) + '\n'
high = pool[:24]  # EDHREC's most played: important
low = pool[-48:]  # the least played of the pool: cut candidates

burn_txt = open(os.path.join(OUT, 'deck.txt')).read().rstrip() + '\n\nSideboard\n2 Smash to Smithereens\n3 Kor Firewalker\n2 Path to Exile\n2 Rest in Peace\n2 Deflecting Palm\n2 Searing Blood\n2 Skullcrack\n'

for name, txt in [('krenko', krenko_txt), ('krenko-budget', budget_txt), ('aurelia-pool', pool_txt), ('burn', burn_txt)]:
    open(os.path.join(OUT, 'decks', name + '.txt'), 'w').write(txt)

# ---------- binders (a real-looking collection: owns most of Krenko, half the pool)
MISSING_KRENKO = {'Wheel of Fortune', "Jeska's Will", 'Goblin Lackey', 'Shared Animosity', 'Goblin Recruiter', 'Deflecting Swat'}
allnames = sorted(set(KRENKO + pool + [COMMANDER, POOL_CMD] + list(SWAPS.values())))
cards, miss3 = collection(allnames)
cards.update({front(k): v for k, v in list(cards.items())})
owned = []
for n in KRENKO + [COMMANDER]:
    if n not in MISSING_KRENKO: owned.append(n)
for i, n in enumerate(pool):
    if n not in owned and i % 2 == 0: owned.append(n)
owned.append(POOL_CMD)

def binder_of(c):
    tl = c['type_line']
    if 'Land' in tl or not c['color_identity'] or 'Artifact' in tl and not c.get('colors'): return 'Artefakte & Länder'
    ci = set(c['color_identity'])
    if ci == {'R'}: return 'Rote Karten'
    if ci == {'W'}: return 'Weiße Karten'
    return 'Boros (Rot-Weiß)'

CONDS = ['near_mint'] * 7 + ['excellent'] * 3 + ['good', 'light_played', 'played', 'poor']
today = datetime.date(2026, 10, 22)
def added():
    # More recent months are busier (like a growing collection).
    days = int(abs(rnd.gauss(0, 120))) % 360
    return (today - datetime.timedelta(days=days)).isoformat()

rows = []
german_budget = 26
for n in owned:
    c = cards.get(n)
    if not c: continue
    set_, num, sid, lang = c['set'], c['collector_number'], c['id'], 'en'
    if german_budget and rnd.random() < 0.35:
        de = printing(set_, num, 'de')
        if de:
            sid, lang = de['id'], 'de'
            german_budget -= 1
    finishes = c.get('finishes', ['nonfoil'])
    foil = 'foil' if 'foil' in finishes and (rnd.random() < 0.12 or 'nonfoil' not in finishes) else 'normal'
    if foil == 'normal' and 'nonfoil' not in finishes: continue
    qty = 2 if n in ('Arcane Signet', 'Lightning Greaves', 'Mind Stone') else 1
    bought = f'{max(0.1, round(eur(c) * rnd.uniform(0.6, 1.3), 2)):.2f}' if rnd.random() < 0.3 and eur(c) else ''
    rows.append({'Binder Name': binder_of(c), 'Binder Type': 'binder', 'Name': c['name'], 'Set code': set_.upper(), 'Set name': c['set_name'],
                 'Collector number': num, 'Foil': foil, 'Rarity': c['rarity'], 'Quantity': qty, 'Scryfall ID': sid,
                 'Purchase price': bought, 'Purchase price currency': 'EUR' if bought else '', 'Misprint': 'false', 'Altered': 'false',
                 'Signed': 'false', 'Proxy': 'false', 'Condition': rnd.choice(CONDS), 'Language': lang, 'Added': added()})

# A few special copies.
def mark(name, **kv):
    for r in rows:
        if r['Name'] == name:
            r.update({k: v for k, v in kv.items()}); return
mark('Krenko, Mob Boss', Signed='true', Condition='near_mint', Foil='normal')
mark('Purphoros, God of the Forge', Altered='true')
mark('Goblin Sharpshooter', Proxy='true')
mark('Skullclamp', Proxy='true')

# The existing example rows (Burn cards, German, conditions) and the trade binder.
old = list(csv.DictReader(open(os.path.join(os.path.dirname(__file__), 'base-rows.csv'))))
for r in old:
    r.setdefault('Added', added())
    rows.append({**{k: '' for k in rows[0]}, **r, 'Added': r.get('Added') or added()})
trade, miss4 = collection(['Llanowar Elves', 'Counterspell', 'Dark Ritual', 'Brainstorm', 'Swords to Plowshares', 'Lightning Bolt'])
for n, q in [('Llanowar Elves', 7), ('Counterspell', 6), ('Dark Ritual', 5), ('Brainstorm', 8), ('Swords to Plowshares', 5), ('Lightning Bolt', 6)]:
    c = trade.get(n)
    if c: rows.append({**{k: '' for k in rows[0]}, 'Binder Name': 'Tauschordner', 'Binder Type': 'binder', 'Name': c['name'], 'Set code': c['set'].upper(), 'Set name': c['set_name'], 'Collector number': c['collector_number'], 'Foil': 'normal', 'Rarity': c['rarity'], 'Quantity': q, 'Scryfall ID': c['id'], 'Condition': 'excellent', 'Language': 'en', 'Added': added(), 'Misprint': 'false', 'Altered': 'false', 'Signed': 'false', 'Proxy': 'false'})
# A wishlist (ManaBox calls them lists).
for n in ['Wheel of Fortune', 'Goblin Lackey', "Jeska's Will"]:
    c = cards.get(n)
    if c: rows.append({**{k: '' for k in rows[0]}, 'Binder Name': 'Wunschliste', 'Binder Type': 'list', 'Name': c['name'], 'Set code': c['set'].upper(), 'Set name': c['set_name'], 'Collector number': c['collector_number'], 'Foil': 'normal', 'Rarity': c['rarity'], 'Quantity': 1, 'Scryfall ID': c['id'], 'Condition': 'near_mint', 'Language': 'en', 'Added': added(), 'Misprint': 'false', 'Altered': 'false', 'Signed': 'false', 'Proxy': 'false'})

buf = io.StringIO()
w = csv.DictWriter(buf, fieldnames=list(rows[0].keys()), extrasaction='ignore', lineterminator='\n')
w.writeheader(); w.writerows(rows)
open(os.path.join(OUT, 'collection.csv'), 'w').write(buf.getvalue())

meta = {
    'decks': [
        {'file': 'krenko.txt', 'name': 'Krenko – Goblin-Armee', 'format': 'commander', 'playing': True,
         'notes': 'Ziel: viele Goblins, dann mit Krenko verdoppeln. Wincons: Impact Tremors, Goblin Bombardment, Coat of Arms.\nAusprobieren: mehr Kartenziehen, Wheel of Fortune besorgen.'},
        {'file': 'krenko-budget.txt', 'name': 'Krenko – günstiger', 'format': 'commander',
         'notes': 'Die teuren Karten getauscht. Mit „Mit anderem Deck vergleichen“ gegen das Original halten.'},
        {'file': 'aurelia-pool.txt', 'name': 'Entwurf: Aurelia (Pool)', 'format': 'commander', 'high': high, 'low': low,
         'notes': 'Pool aus den beliebtesten Rot-Weiß-Karten. ★ = sicher drin, ✗ = fliegt wohl raus. Runterkürzen auf 100.'},
        {'file': 'burn.txt', 'name': 'Mono-Rot Burn', 'format': 'modern'},
    ]
}
json.dump(meta, open(os.path.join(OUT, 'demo.json'), 'w'), ensure_ascii=False, indent=1)
print('rows', len(rows), 'owned names', len(owned), 'german', 26 - german_budget, 'pool', len(pool), 'missing', miss2 + miss3 + miss4, 'swaps', SWAPS)
print('krenko total', len(KRENKO) + mountains + 1, 'budget', len(budget) + mountains + 1)
