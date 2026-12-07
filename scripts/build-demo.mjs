// Builds public/demo/collection.csv (ManaBox format) from a list of real cards,
// looking up exact printings on Scryfall so every row resolves. German rows use
// a German printing that has a real German scan.
//   node scripts/build-demo.mjs        (needs internet; output is committed)
import { writeFileSync } from 'node:fs'

const sleep = (ms) => new Promise((r) => setTimeout(r, ms))
const H = { 'User-Agent': 'Manaledger-demo-builder/0.1', Accept: 'application/json' }
async function search(q) {
  for (let i = 0; i < 4; i++) {
    const r = await fetch('https://api.scryfall.com/cards/search?' + new URLSearchParams({ q, unique: 'prints', order: 'released', dir: 'desc' }), { headers: H })
    await sleep(250)
    if (r.status === 429) { await sleep(5000); continue }
    if (!r.ok) console.warn('search', r.status, q)
    return r.ok ? (await r.json()).data : []
  }
  return []
}

// binder, name, qty, lang, foil, condition (ManaBox values)
const L = [
  ['Rote Karten', 'Lightning Bolt', 3, 'de', false, 'near_mint'],
  ['Rote Karten', 'Monastery Swiftspear', 4, 'de', false, 'near_mint'],
  ['Rote Karten', 'Shivan Dragon', 1, 'en', true, 'excellent'],
  ['Rote Karten', 'Smash to Smithereens', 2, 'de', false, 'good'],
  ['Rote Karten', 'Goblin Guide', 2, 'en', false, 'near_mint'],
  ['Rote Karten', 'Chain Lightning', 1, 'en', false, 'light_played'],
  ['Rote Karten', 'Fireblast', 1, 'de', false, 'near_mint'],
  ['Rote Karten', 'Mountain', 20, 'de', false, 'near_mint'],
  ['Commander-Staples', 'Sol Ring', 3, 'de', false, 'near_mint'],
  ['Commander-Staples', 'Arcane Signet', 2, 'de', false, 'near_mint'],
  ['Commander-Staples', 'Command Tower', 2, 'en', false, 'near_mint'],
  ['Commander-Staples', 'Rhystic Study', 1, 'en', false, 'excellent'],
  ['Commander-Staples', 'Cultivate', 2, 'de', false, 'near_mint'],
  ['Commander-Staples', 'Swords to Plowshares', 2, 'de', false, 'near_mint'],
  ['Commander-Staples', 'Counterspell', 3, 'de', false, 'near_mint'],
  ['Commander-Staples', 'Brainstorm', 2, 'de', true, 'near_mint'],
  ['Commander-Staples', 'Path to Exile', 1, 'en', false, 'near_mint'],
  ['Commander-Staples', 'Llanowar Elves', 4, 'de', false, 'near_mint'],
  ['Commander-Staples', 'Birds of Paradise', 1, 'de', false, 'good'],
  ['Commander-Staples', 'Wrath of God', 1, 'de', false, 'near_mint'],
  ['Tauschordner', 'Tarmogoyf', 1, 'en', false, 'excellent'],
  ['Tauschordner', 'Jace, the Mind Sculptor', 1, 'de', false, 'near_mint'],
  ['Tauschordner', 'Thoughtseize', 1, 'en', true, 'near_mint'],
  ['Tauschordner', 'Delver of Secrets // Insectile Aberration', 2, 'de', false, 'near_mint'],
  ['Tauschordner', 'Serra Angel', 1, 'de', false, 'played'],
  ['Tauschordner', 'Giant Growth', 6, 'de', false, 'near_mint'],
  ['Tauschordner', 'Dark Ritual', 2, 'de', false, 'excellent'],
  ['Tauschordner', 'Opt', 4, 'en', false, 'near_mint'],
  ['Bulk', 'Grizzly Bears', 7, 'de', false, 'good'],
  ['Bulk', 'Hill Giant', 3, 'de', false, 'light_played'],
  ['Bulk', 'Gray Ogre', 2, 'en', false, 'played'],
  ['Bulk', 'Island', 15, 'de', false, 'near_mint'],
  ['Bulk', 'Forest', 12, 'en', false, 'near_mint'],
]

const head = ['Binder Name', 'Binder Type', 'Name', 'Set code', 'Set name', 'Collector number', 'Foil', 'Rarity', 'Quantity', 'Scryfall ID', 'Condition', 'Language']
const cell = (v) => (/[",\n]/.test(String(v)) ? `"${String(v).replace(/"/g, '""')}"` : String(v))
const rows = [head]
for (const [binder, name, qty, lang, foil, cond] of L) {
  const list = await search(`!"${name}" lang:${lang} -is:digital -is:promo game:paper${foil ? ' is:foil' : ''}`)
  const own = list.filter((c) => c.name === name && c.lang === lang && ['highres_scan', 'lowres'].includes(c.image_status))
  // Only printings Cardmarket has a price for (German ones: via the English twin).
  let card = null
  for (const c of own.slice(0, 40)) {
    let p = c.prices
    if (c.lang !== 'en') {
      let r
      for (let i = 0; i < 4; i++) {
        r = await fetch(`https://api.scryfall.com/cards/${c.set}/${encodeURIComponent(c.collector_number)}`, { headers: H })
        await sleep(250)
        if (r.status !== 429) break
        await sleep(5000)
      }
      p = r.ok ? (await r.json()).prices : {}
    }
    if (foil ? p.eur_foil : p.eur) { card = c; break }
  }
  if (!card) { console.warn('skip, no printing:', name, lang, 'candidates:', own.length); continue }
  rows.push([binder, 'binder', card.name, card.set.toUpperCase(), card.set_name, card.collector_number, foil ? 'foil' : 'normal', card.rarity, qty, card.id, cond, lang])
  console.log(binder.padEnd(18), (card.printed_name ?? card.name).padEnd(34), card.set, card.collector_number, card.lang, card.image_status)
}
writeFileSync('public/demo/collection.csv', rows.map((r) => r.map(cell).join(',')).join('\n') + '\n')
console.log(rows.length - 1, 'rows written')
