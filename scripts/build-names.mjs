// Builds the card-name lists the scanner matches camera text against:
//   public/names-de.json  German printed name → English card name
//   public/names-en.json  English printed name (incl. each face) → card name
// Scryfall's name lookup only understands English names, and matching locally
// is far more tolerant of camera/OCR noise than a server lookup.
//
// Source: MTGJSON AtomicCards (free, updated daily). Runs before every build. If the download fails
// or the data looks wrong (MTGJSON changed its format), the previous file is kept; a fresh checkout
// (every Vercel build) has none, so it takes the lists the live app has now, the last good ones. Only
// if that fails too is an empty list written, so a build never breaks because of it.
import { existsSync, mkdirSync, writeFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'
import { gunzipSync } from 'node:zlib'
import { GERMAN_EXTRA } from './names-extra.mjs'

const URL = process.env.MTGJSON_ATOMIC_URL ?? 'https://mtgjson.com/api/v5/AtomicCards.json.gz'
const OUT = 'public/names-de.json'
const OUT_EN = 'public/names-en.json'
const LIVE = process.env.NAMES_FALLBACK_URL ?? 'https://your-app.vercel.app'

/**
 * The two lists from MTGJSON's AtomicCards data (`data`: English name → faces).
 * A German name that several cards carry goes to the card printed most often, the
 * one people are likely to hold: a German name can have been used for two cards
 * ("Wucherndes Wachstum" was Overgrowth in Stronghold, and Rampant Growth in some
 * 30 printings since), and the alphabetically first card used to win.
 * @param {Record<string, any[]>} data
 * @returns {{ de: Record<string, string>, en: Record<string, string> }}
 */
export function nameLists(data) {
  /** @type {Record<string, string>} */
  const map = {}
  /** @type {Record<string, string>} */
  const en = {}
  /** @type {Record<string, number>} how often the card a German name went to was printed */
  const printed = {}
  for (const [english, faces] of Object.entries(data)) {
    // Skip tokens/art cards etc. that never appear as real cards in a collection.
    if (faces.every((f) => f.isFunny || ['token', 'double_faced_token', 'emblem', 'art_series', 'vanguard', 'planar', 'scheme'].includes(f.layout))) continue
    en[english] = english
    for (const face of faces) if (face.faceName && !(face.faceName in en)) en[face.faceName] = english
    const printings = Math.max(0, ...faces.map((f) => f.printings?.length ?? 0))
    for (const face of faces) {
      for (const f of face.foreignData ?? []) {
        if (!/^german$/i.test(f.language)) continue
        // Double-faced and split cards: map each printed face name as well,
        // because the camera only sees the front title.
        for (const n of [f.faceName, f.name]) {
          const de = n?.trim()
          // Skip names that are really English (untranslated faces like "Fire").
          if (!de || english.split(' // ').includes(de) || de === english) continue
          if (de in map && (map[de] === english || printed[de] >= printings)) continue
          map[de] = english
          printed[de] = printings
        }
      }
    }
  }
  return { de: map, en }
}

/**
 * Adds the hand-kept German names the source lacks (scripts/names-extra.mjs) to the German list.
 * A name the source has stays as it is, and a name for a card the English list doesn't know is
 * left out (a typo in the extra list must not invent a card).
 * @param {Record<string, string>} de
 * @param {Record<string, string>} en
 * @param {Record<string, string>} [extra]
 * @returns {number} how many were added
 */
export function addExtras(de, en, extra = GERMAN_EXTRA) {
  let added = 0
  for (const [german, english] of Object.entries(extra)) {
    if (german in de || !(english in en)) continue
    de[german] = en[english]
    added++
  }
  return added
}

async function main() {
  if (process.env.SKIP_NAMES === '1') return console.log('names-de: skipped (SKIP_NAMES=1)')
  console.log('names-de: downloading', URL)
  const res = await fetch(URL, { signal: AbortSignal.timeout(180_000) })
  if (!res.ok) throw new Error(`HTTP ${res.status}`)
  const buf = Buffer.from(await res.arrayBuffer())
  const json = JSON.parse((URL.endsWith('.gz') ? gunzipSync(buf) : buf).toString('utf8'))
  const { de: map, en } = nameLists(json.data)
  if (Object.keys(map).length < 1000) throw new Error(`only ${Object.keys(map).length} German names found, format may have changed`)
  const extra = addExtras(map, en)
  const n = Object.keys(map).length
  mkdirSync('public', { recursive: true })
  writeFileSync(OUT, JSON.stringify(map))
  writeFileSync(OUT_EN, JSON.stringify(en))
  console.log(`names-de: wrote ${n} German names (${extra} from scripts/names-extra.mjs) to ${OUT} and ${Object.keys(en).length} English names to ${OUT_EN}`)
}

// Run as a script (not when a test imports nameLists).
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(async (e) => {
    console.warn(`names-de: could not build (${e.message}).`)
    if (!existsSync(OUT) && (await fromLive().catch((err) => (console.warn(`names-de: the live lists didn't come either (${err.message}).`), false)))) return
    if (!existsSync(OUT)) {
      mkdirSync('public', { recursive: true })
      writeFileSync(OUT, '{}')
      if (!existsSync(OUT_EN)) writeFileSync(OUT_EN, '{}')
      console.warn('names-de: wrote an empty list; German card titles will not be recognised until the next successful build.')
    } else console.warn('names-de: keeping the existing list.')
  })
}

/** The lists the live app serves now: the last good build's. */
async function fromLive() {
  const get = async (file) => {
    const res = await fetch(`${LIVE}/${file}`)
    if (!res.ok) throw new Error(`${file}: HTTP ${res.status}`)
    const list = await res.json()
    const n = Object.keys(list).length
    if (n < 1000) throw new Error(`${file}: only ${n} names`)
    return list
  }
  const [de, en] = [await get('names-de.json'), await get('names-en.json')]
  addExtras(de, en)
  mkdirSync('public', { recursive: true })
  writeFileSync(OUT, JSON.stringify(de))
  writeFileSync(OUT_EN, JSON.stringify(en))
  console.warn(`names-de: took the live app's lists instead (${Object.keys(de).length} German, ${Object.keys(en).length} English names).`)
  return true
}
