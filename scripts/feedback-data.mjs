// For the question agent (docs/agents/question-agent.md): looks things up in the game data a person
// sent with a question ("Mit meinen Daten"). `node scripts/question.mjs show <id> <key>` puts it in
// /tmp/question-<id>/data.json first. Real cards: keep it in /tmp, never in the repository.
//
//   node scripts/feedback-data.mjs <question id | path/to/data.json> <command> [args]
//
//   summary             folders, decks and wishlists; cards, value, colours, rarities
//   find <text>         lines whose name (English or German), type or note contains the text
//   folder <name>       one folder or deck line by line (decks by board, with mana curve)
//   owned <card>        how many copies of a card they have, and where
//   missing <deck>      the deck's cards they have in no binder (what they'd still need)
//   top [n]             the most valuable lines (default 15)
//   json                every line as an object, for your own query (node -e, jq)
import { existsSync, readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

export function load(arg) {
  const file = existsSync(arg) ? arg : [`/tmp/question-${arg}/data.json`, `/tmp/feedback-${arg}/data.json`].find(existsSync) ?? `/tmp/question-${arg}/data.json`
  if (!existsSync(file)) throw new Error(`no data: ${file} (run node scripts/question.mjs show <id> <key> first; was it sent "Mit meinen Daten"?)`)
  return JSON.parse(readFileSync(file, 'utf8'))
}

/** The lines as objects: { folder, kind, name, printed, set, nr, lang, qty, foil, board, priority, condition, price, type, mv, colors, rarity, proxy, note }. */
export function lines(data) {
  const [head, ...rows] = data.cards
  return rows.map((r) => {
    const o = Object.fromEntries(head.map((h, i) => [h, r[i]]))
    const f = data.folders[o.folder] ?? {}
    return { ...o, folder: f.name ?? '?', kind: f.kind ?? '?' }
  })
}

const fold = (s) => String(s ?? '').toLowerCase().normalize('NFKD').replace(/[̀-ͯ]/g, '').replace(/ß/g, 'ss')
const money = (n, cur) => `${(Math.round(n * 100) / 100).toFixed(2)} ${cur === 'usd' ? '$' : '€'}`
const line = (l, cur) =>
  `${l.qty}× ${l.name}${l.printed && l.printed !== l.name ? ` (${l.printed})` : ''} [${l.set} ${l.nr}${l.lang !== 'en' ? ` ${l.lang}` : ''}${l.foil ? ' foil' : ''}${l.proxy ? ' proxy' : ''}] ${l.price ? money(l.price, cur) : '–'}${l.note ? ` · ${l.note}` : ''}`

export function summary(data) {
  const ls = lines(data)
  const out = [`Data from ${data.made}${data.cut ? ' (cut: the collection was too big, the last lines are missing)' : ''}; prices in ${data.currency}.`]
  for (const kind of ['binder', 'deck', 'wish']) {
    const fs = data.folders.filter((f) => f.kind === kind)
    if (!fs.length) continue
    out.push(`\n${{ binder: 'Binders', deck: 'Decks', wish: 'Wishlists' }[kind]}:`)
    for (const f of fs) {
      const mine = ls.filter((l) => l.folder === f.name && l.board !== 'maybe')
      const n = mine.reduce((s, l) => s + l.qty, 0)
      const v = mine.reduce((s, l) => s + l.qty * (l.price || 0), 0)
      const cmd = kind === 'deck' ? mine.filter((l) => l.board === 'commander').map((l) => l.name).join(' + ') : ''
      out.push(`  ${f.name}${f.format ? ` (${f.format})` : ''}${f.playing ? ' [playing]' : ''}${cmd ? ` – ${cmd}` : ''}: ${n} cards, ${money(v, data.currency)}`)
    }
  }
  const owned = ls.filter((l) => l.kind === 'binder')
  const count = (key) => {
    const m = new Map()
    for (const l of owned) for (const k of key(l)) m.set(k, (m.get(k) ?? 0) + l.qty)
    return [...m].sort((a, b) => b[1] - a[1]).map(([k, n]) => `${k} ${n}`).join(', ')
  }
  out.push(`\nIn binders: ${owned.reduce((s, l) => s + l.qty, 0)} cards (${new Set(owned.map((l) => l.name)).size} different), ${money(owned.reduce((s, l) => s + l.qty * (l.price || 0), 0), data.currency)}`)
  out.push(`Colours: ${count((l) => (l.colors ? l.colors.split('') : ['colourless']))}`)
  out.push(`Rarities: ${count((l) => [l.rarity])}`)
  return out.join('\n')
}

export function find(data, text) {
  const q = fold(text)
  const hits = lines(data).filter((l) => [l.name, l.printed, l.type, l.note].some((x) => fold(x).includes(q)))
  return hits.length ? hits.map((l) => `${l.folder}: ${line(l, data.currency)}`).join('\n') : `Nothing matches "${text}".`
}

export function folder(data, name) {
  const f = data.folders.find((x) => fold(x.name) === fold(name)) ?? data.folders.find((x) => fold(x.name).includes(fold(name)))
  if (!f) return `No folder or deck "${name}". There are: ${data.folders.map((x) => x.name).join(', ')}`
  const ls = lines(data).filter((l) => l.folder === f.name)
  const out = [`${f.name} (${f.kind}${f.format ? `, ${f.format}` : ''})${f.notes ? `\nNotes: ${f.notes}` : ''}`]
  for (const board of f.kind === 'deck' ? ['commander', 'main', 'side', 'maybe'] : ['']) {
    const part = ls.filter((l) => (board ? (l.board || 'main') === board : true))
    if (!part.length) continue
    if (board) out.push(`\n${board} (${part.reduce((s, l) => s + l.qty, 0)}):`)
    out.push(...part.map((l) => `  ${line(l, data.currency)} · ${l.type}`))
  }
  if (f.kind === 'deck') {
    const spells = ls.filter((l) => l.board !== 'maybe' && l.board !== 'side' && !/\bLand\b/.test(l.type))
    const curve = new Map()
    for (const l of spells) curve.set(Math.min(7, l.mv), (curve.get(Math.min(7, l.mv)) ?? 0) + l.qty)
    out.push(`\nMana curve (spells): ${[...curve].sort((a, b) => a[0] - b[0]).map(([mv, n]) => `${mv === 7 ? '7+' : mv}: ${n}`).join(', ')}`)
    out.push(`Lands: ${ls.filter((l) => l.board !== 'maybe' && l.board !== 'side' && /\bLand\b/.test(l.type)).reduce((s, l) => s + l.qty, 0)}`)
  }
  return out.join('\n')
}

export function owned(data, name) {
  const q = fold(name)
  const hits = lines(data).filter((l) => fold(l.name) === q || fold(l.printed) === q)
  const loose = hits.length ? hits : lines(data).filter((l) => fold(l.name).includes(q) || fold(l.printed).includes(q))
  if (!loose.length) return `They have no "${name}".`
  const binders = loose.filter((l) => l.kind === 'binder')
  return [`In binders: ${binders.reduce((s, l) => s + l.qty, 0)}`, ...loose.map((l) => `  ${l.folder} (${l.kind}${l.board ? `, ${l.board}` : ''}): ${line(l, data.currency)}`)].join('\n')
}

export function missing(data, deck) {
  const f = data.folders.find((x) => x.kind === 'deck' && fold(x.name).includes(fold(deck)))
  if (!f) return `No deck "${deck}". Decks: ${data.folders.filter((x) => x.kind === 'deck').map((x) => x.name).join(', ')}`
  const ls = lines(data)
  const have = new Map()
  for (const l of ls.filter((x) => x.kind === 'binder')) have.set(l.name, (have.get(l.name) ?? 0) + l.qty)
  const need = ls
    .filter((l) => l.folder === f.name && l.board !== 'maybe' && !/^Basic Land/.test(l.type))
    .map((l) => ({ l, short: l.qty - (have.get(l.name) ?? 0) }))
    .filter((x) => x.short > 0)
  if (!need.length) return `${f.name}: they own every card (outside basic lands).`
  const v = need.reduce((s, x) => s + x.short * (x.l.price || 0), 0)
  return [`${f.name}: ${need.length} cards not (or not often enough) in their binders, about ${money(v, data.currency)}:`, ...need.map((x) => `  ${x.short}× ${x.l.name}${x.l.printed ? ` (${x.l.printed})` : ''} ${x.l.price ? money(x.l.price, data.currency) : ''}`)].join('\n')
}

export function top(data, n = 15) {
  return lines(data)
    .filter((l) => l.kind === 'binder' && l.price)
    .sort((a, b) => b.price * b.qty - a.price * a.qty)
    .slice(0, n)
    .map((l) => `${money(l.price * l.qty, data.currency)}  ${l.folder}: ${line(l, data.currency)}`)
    .join('\n')
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const [arg, cmd = 'summary', ...rest] = process.argv.slice(2)
  if (!arg) throw new Error('usage: node scripts/feedback-data.mjs <issue | data.json> <summary|find|folder|owned|missing|top|json> [args]')
  const data = load(arg)
  const text = rest.join(' ')
  const out = { summary: () => summary(data), find: () => find(data, text), folder: () => folder(data, text), owned: () => owned(data, text), missing: () => missing(data, text), top: () => top(data, Number(text) || 15), json: () => JSON.stringify(lines(data), null, 1) }[cmd]
  if (!out) throw new Error(`unknown command ${cmd}`)
  console.log(out())
}
