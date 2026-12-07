// Offline test of the question agent's data helper: node scripts/feedback-data.test.mjs
// Made-up cards in the shape gameData() (src/lib/feedback.ts) sends.
import assert from 'node:assert'
import { find, folder, lines, missing, owned, summary, top } from './feedback-data.mjs'

const head = ['folder', 'name', 'printed', 'set', 'nr', 'lang', 'qty', 'foil', 'board', 'priority', 'condition', 'price', 'type', 'mv', 'colors', 'rarity', 'proxy', 'note']
const data = {
  v: 1,
  made: '2026-11-02T10:00:00Z',
  currency: 'eur',
  folders: [
    { i: 0, name: 'Binder 1', kind: 'binder' },
    { i: 1, name: 'Elfen', kind: 'deck', format: 'commander', playing: true },
    { i: 2, name: 'Wunschliste', kind: 'wish' },
  ],
  cards: [
    head,
    [0, 'Llanowar Elves', 'Llanowarelfen', 'dmu', '168', 'de', 3, 0, '', '', 'NM', 0.25, 'Creature — Elf Druid', 1, 'G', 'common', 0, ''],
    [0, 'Sol Ring', '', 'cmm', '410', 'en', 1, 1, '', '', 'NM', 4.1, 'Artifact', 1, '', 'uncommon', 0, ''],
    [0, 'Forest', 'Wald', 'dmu', '277', 'de', 20, 0, '', '', 'NM', 0.05, 'Basic Land — Forest', 0, '', 'common', 0, ''],
    [1, 'Lathril, Blade of the Elves', '', 'khc', '2', 'en', 1, 0, 'commander', '', 'NM', 1.5, 'Legendary Creature — Elf Noble', 4, 'BG', 'mythic', 0, ''],
    [1, 'Llanowar Elves', 'Llanowarelfen', 'dmu', '168', 'de', 1, 0, 'main', '', 'NM', 0.25, 'Creature — Elf Druid', 1, 'G', 'common', 0, ''],
    [1, 'Elvish Archdruid', '', 'm19', '176', 'en', 1, 0, 'main', '★', 'NM', 0.4, 'Creature — Elf Druid', 3, 'G', 'rare', 0, 'mana'],
    [1, 'Forest', 'Wald', 'dmu', '277', 'de', 30, 0, 'main', '', 'NM', 0.05, 'Basic Land — Forest', 0, '', 'common', 0, ''],
    [2, 'Craterhoof Behemoth', '', 'avr', '172', 'en', 1, 0, '', '', 'NM', 55, 'Creature — Beast', 8, 'G', 'mythic', 0, ''],
  ],
}

assert.strictEqual(lines(data).length, 8)
assert.deepStrictEqual(lines(data)[3].folder, 'Elfen')
const s = summary(data)
assert.match(s, /Elfen \(commander\) \[playing\] – Lathril, Blade of the Elves: 33 cards/)
assert.match(s, /In binders: 24 cards \(3 different\), 5\.85 €/)
assert.match(find(data, 'llanowarelfen'), /Binder 1: 3× Llanowar Elves \(Llanowarelfen\)/)
assert.match(find(data, 'druid'), /Elvish Archdruid/)
assert.match(folder(data, 'elf'), /commander \(1\):[\s\S]*main \(32\):[\s\S]*Mana curve \(spells\): 1: 1, 3: 1, 4: 1[\s\S]*Lands: 30/)
assert.match(owned(data, 'Llanowar Elves'), /In binders: 3/)
assert.match(owned(data, 'Craterhoof'), /Wunschliste \(wish\)/)
assert.match(missing(data, 'elfen'), /Elfen: 2 cards not \(or not often enough\) in their binders[\s\S]*Lathril[\s\S]*Elvish Archdruid/)
assert.doesNotMatch(missing(data, 'elfen'), /Forest/)
assert.match(top(data, 1), /^4\.10 €  Binder 1: 1× Sol Ring/)
assert.match(folder(data, 'nope'), /No folder or deck "nope"/)
console.log('question data helper: as expected')
