// Pictures and clickable sketches that show a user what a choice means, instead of describing it
// (docs/agents/feedback-agent.md, "Show, don't describe"). Two ways, both ending in the same things:
// a picture per step (phone size, caption under it), a board with all steps (for the issue), and a
// clickable version the app shows inside the reply ([[sketch:…]], see scripts/feedback-attach.mjs).
//
// 1. The real app with throwaway changes (small and medium things): a Playwright script of your own
//    in e2e/stories/ (git ignores it), run like a test:
//      npx playwright test e2e/stories/<issue>.spec.ts --project=phone
//    import { story, inject } from '../../scripts/storyboard.mjs'
//      const a = story(page, { dir: '/tmp/story-159', name: 'a', title: 'A · Alles im 💬-Fenster' })
//      await inject(page, { css: '.draft-bar{…}', html: '<div class="draft-bar" data-sketch>…</div>' })
//      await a.step('Der Entwurf bleibt unten stehen', { mark: '.draft-bar', tap: '.draft-bar .btn' })
//      … more steps …
//      await a.finish()   // a-1.jpg …, a-board.jpg, a.html (tap-through: tapping `tap` goes on)
//    Seed dummy data with e2e/seed.ts (never a user's cards). inject() puts mock UI into the page;
//    page.goto() reloads, so inject again after it.
//
// 2. Sketches (bigger things, or several approaches): screens in the app's look, written as HTML.
//      node scripts/storyboard.mjs sketch <screens.html> [--out /tmp/sketch-<name>] [--name a]
//    screens.html: <section class="screen" data-caption="Du tippst auf 💬"> … </section> per step,
//    in the app's own markup and classes (src/index.css is inlined, with its font; copy markup from
//    the real page). data-go="3" on an element makes a tap on it open screen 3; data-mark rings it
//    in the pictures and makes it pulse in the clickable sketch. An optional <title> names the
//    sketch, an optional <style> adds what the app's styles don't have. No scripts, nothing loaded
//    from the internet.
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { basename, dirname, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const ROOT = fileURLToPath(new URL('..', import.meta.url))
export const PHONE = { width: 412, height: 915 }
const RING = '#ffd34d'
/** The app keeps a picture or sketch up to ~650 KB (agent_reply_image). */
const MAX = 600_000

const escape = (s) => String(s).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c])
const asList = (x) => (x == null ? [] : [].concat(x))

/** Where the elements are on screen (Playwright selectors), as viewport boxes. */
async function boxes(page, selectors) {
  const out = []
  for (const sel of asList(selectors)) {
    const found = []
    for (const el of await page.locator(sel).all()) {
      const box = await el.boundingBox().catch(() => null)
      if (box && box.width > 0 && box.height > 0) found.push(box)
    }
    if (!found.length) throw new Error(`storyboard: nothing on screen for ${sel}`)
    out.push(...found)
  }
  return out
}

/** The page as it is now, as a picture (focus and caret hidden), with rings around `rings`. */
async function shoot(page, rings = []) {
  await page.evaluate(
    ({ rings, ring }) => {
      ;(document.activeElement instanceof HTMLElement ? document.activeElement : null)?.blur()
      const o = document.createElement('div')
      o.id = 'sb-overlay'
      o.style.cssText = 'position:fixed;inset:0;z-index:2147483647;pointer-events:none'
      for (const r of rings) {
        const d = document.createElement('div')
        const pad = 5
        d.style.cssText = `position:absolute;left:${r.x - pad}px;top:${r.y - pad}px;width:${r.width + 2 * pad}px;height:${r.height + 2 * pad}px;border:3px solid ${ring};border-radius:12px;box-shadow:0 0 0 3px rgba(0,0,0,.55),0 0 18px ${ring}`
        o.append(d)
      }
      document.body.append(o)
    },
    { rings, ring: RING },
  )
  try {
    return await page.screenshot({ type: 'png', scale: 'css' })
  } finally {
    await page.evaluate(() => document.getElementById('sb-overlay')?.remove())
  }
}

/** Renders html on a page of its own (same browser) and saves it as a JPEG under ~600 KB. */
async function snap(page, html, width, file, quality = 80) {
  const p = await page.context().newPage()
  try {
    await p.setViewportSize({ width, height: 400 })
    await p.setContent(html)
    await p.evaluate(() => Promise.all([document.fonts.ready, ...[...document.images].map((i) => i.decode())]))
    mkdirSync(dirname(file), { recursive: true })
    for (const q of [quality, 66, 54, 42]) {
      await p.screenshot({ path: file, type: 'jpeg', quality: q, fullPage: true, scale: 'css' })
      if (readFileSync(file).length < MAX) break
    }
  } finally {
    await p.close()
  }
  return file
}

const page0 = (width, css, body) =>
  `<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><style>${fontFaces()}
body{margin:0;width:${width}px;background:#080d11;color:#e6edf0;font-family:"Barlow Semi Condensed",system-ui,sans-serif}${css}</style>${body}`

/**
 * One picture of the page as it is: rings around the elements in `mark` (Playwright selectors), and
 * the step number and caption under it (not over it: the bottom of the page stays visible).
 */
export async function frame(page, file, { caption = '', mark = [], step = null, quality = 78 } = {}) {
  const shot = await shoot(page, await boxes(page, mark))
  return withCaption(page, shot, file, { caption, step, quality })
}

async function withCaption(page, png, file, { caption, step, quality }) {
  const width = page.viewportSize()?.width ?? PHONE.width
  const css = `img{display:block;width:${width}px}
.cap{display:flex;gap:12px;align-items:center;padding:14px 16px 16px;border-top:2px solid ${RING};color:#fff;font-size:19px;font-weight:600;line-height:1.25}
.n{flex:none;display:grid;place-items:center;width:34px;height:34px;border-radius:50%;background:${RING};color:#1b1505;font-weight:700}`
  const cap = caption || step ? `<div class="cap">${step ? `<span class="n">${escape(step)}</span>` : ''}<span>${escape(caption)}</span></div>` : ''
  return snap(page, page0(width, css, `<img src="data:image/png;base64,${png.toString('base64')}">${cap}`), width, file, quality)
}

/** All steps in one picture: numbered frames side by side under a title (for the issue, wide screens). */
export async function board(page, files, out, { title = '', cols = Math.min(files.length, 4), width = 330 } = {}) {
  const gap = 18
  const inner = cols * width + (cols - 1) * gap
  const css = `body{padding:22px;width:${inner}px}
h1{margin:0 0 16px;font-size:30px;font-weight:700} h1:empty{display:none}
.g{display:grid;grid-template-columns:repeat(${cols},${width}px);gap:${gap}px}
img{width:100%;display:block;border-radius:12px;border:1px solid #2f4655}`
  const imgs = files.map((f) => `<img src="data:image/jpeg;base64,${readFileSync(f).toString('base64')}">`).join('')
  return snap(page, page0(inner, css, `<h1>${escape(title)}</h1><div class="g">${imgs}</div>`), inner + 44, out)
}

/** Puts throwaway UI into the real app (for pictures only): html into `into`, css into the page. */
export async function inject(page, { html = '', css = '', into = 'body', where = 'beforeend' } = {}) {
  await page.evaluate(
    ({ html, css, into, where }) => {
      if (css) {
        const s = document.createElement('style')
        s.dataset.sketch = ''
        s.textContent = css
        document.head.append(s)
      }
      if (html) {
        const target = document.querySelector(into)
        if (!target) throw new Error(`inject: no ${into}`)
        target.insertAdjacentHTML(where, html)
      }
    },
    { html, css, into, where },
  )
}

/** Takes the throwaway UI out again (everything marked data-sketch, and the injected styles). */
export async function uninject(page) {
  await page.evaluate(() => document.querySelectorAll('[data-sketch]').forEach((e) => e.remove()))
}

/**
 * A flow through the real app, step by step. step() takes a picture (rings around `mark`); `tap` is
 * what the user taps to go on (default: the first of `mark`), which becomes the button to the next
 * screen in the clickable version. finish() writes the board and the clickable version.
 */
export function story(page, { dir, name, title = '' }) {
  const steps = []
  return {
    async step(caption, { mark = [], tap } = {}) {
      const rings = await boxes(page, mark)
      const hot = tap ? (await boxes(page, tap))[0] : rings[0]
      const png = await shoot(page, rings)
      const clean = await page.screenshot({ type: 'jpeg', quality: 70, scale: 'css' })
      const vp = page.viewportSize() ?? PHONE
      const file = resolve(dir, `${name}-${steps.length + 1}.jpg`)
      await withCaption(page, png, file, { caption, step: steps.length + 1, quality: 78 })
      steps.push({ file, caption, clean, hot, vp })
      return file
    },
    async finish() {
      if (!steps.length) throw new Error('story: no steps')
      const boardFile = await board(page, steps.map((s) => s.file), resolve(dir, `${name}-board.jpg`), { title })
      const html = tapThrough(title, steps)
      const file = resolve(dir, `${name}.html`)
      writeFileSync(file, html)
      warnSize(file, html)
      return { pictures: steps.map((s) => s.file), board: boardFile, sketch: file }
    },
  }
}

/** The clickable version of a story: each screen is its picture, the tapped spot goes on. */
function tapThrough(title, steps) {
  const pct = (v, of) => `${((v / of) * 100).toFixed(2)}%`
  const screens = steps
    .map((s, i) => {
      const last = i === steps.length - 1
      const h = s.hot
      const hot =
        h && !last
          ? `<button class="sk-hot" data-go="${i + 2}" data-mark aria-label="Weiter" style="left:${pct(h.x - 4, s.vp.width)};top:${pct(h.y - 4, s.vp.height)};width:${pct(h.width + 8, s.vp.width)};height:${pct(h.height + 8, s.vp.height)}"></button>`
          : ''
      return `<section class="screen" data-caption="${escape(s.caption)}"><div class="sk-shot"><img alt="" src="data:image/jpeg;base64,${s.clean.toString('base64')}">${hot}</div></section>`
    })
    .join('\n')
  const css = `:root{--mat:#14212a;--surface:#1e2f3a;--line:#2f4655;--text:#e6edf0}
body{font-family:system-ui,sans-serif;color:var(--text)}
body{padding-bottom:0}
.screen.on{display:grid;place-items:start center;height:calc(100vh - 88px);padding:6px 0 0;box-sizing:border-box}
.sk-shot{position:relative;width:fit-content;height:fit-content}
.sk-shot img{display:block;max-width:100vw;max-height:calc(100vh - 96px);border-radius:6px}
.sk-hot{position:absolute;padding:0;border:0;border-radius:12px;background:transparent}`
  return page1(title, '', screens, css)
}

/** The app's font (latin, 400/600/700) as inline @font-face rules: a sketch must not load anything. */
function fontFaces() {
  const dir = resolve(ROOT, 'node_modules/@fontsource/barlow-semi-condensed/files')
  return [400, 600, 700]
    .map((w) => [w, resolve(dir, `barlow-semi-condensed-latin-${w}-normal.woff2`)])
    .filter(([, f]) => existsSync(f))
    .map(([w, f]) => `@font-face{font-family:"Barlow Semi Condensed";font-weight:${w};font-style:normal;font-display:block;src:url(data:font/woff2;base64,${readFileSync(f).toString('base64')}) format("woff2")}`)
    .join('\n')
}

/** What every clickable version has: one screen at a time, a step bar with the caption, taps that go on. */
const SKETCH_CSS = `
html,body{min-height:100%} body{margin:0;background:var(--mat);padding-bottom:84px}
.screen{display:none;position:relative} .screen.on{display:block}
.sk-bar{position:fixed;left:0;right:0;bottom:0;z-index:50;display:flex;align-items:center;gap:10px;padding:10px 12px;background:rgba(8,13,17,.96);border-top:2px solid ${RING};color:#fff;font-weight:600;font-size:16px;line-height:1.2}
.sk-bar button{flex:none;width:40px;height:40px;border-radius:50%;border:1px solid var(--line);background:var(--surface);color:var(--text);font:inherit;font-size:20px}
.sk-bar button:disabled{opacity:.35}
.sk-step{flex:none;display:grid;place-items:center;min-width:30px;height:30px;padding:0 6px;border-radius:15px;background:${RING};color:#1b1505;font-weight:700}
.sk-cap{flex:1}
[data-go]{cursor:pointer}
.live [data-mark]{outline:3px solid ${RING};outline-offset:3px;border-radius:10px;animation:sk-pulse 1.6s ease-in-out infinite}
@keyframes sk-pulse{50%{outline-color:transparent}}
.shots .sk-bar{display:none} body.shots{padding-bottom:0} .shots .screen{min-height:100vh}
`

const SKETCH_JS = `
(() => {
  const screens = [...document.querySelectorAll('.screen')]
  const shots = location.search.includes('shots')
  document.body.classList.add(shots ? 'shots' : 'live')
  const bar = document.createElement('div')
  bar.className = 'sk-bar'
  bar.innerHTML = '<button type="button" aria-label="Zurück">‹</button><span class="sk-step"></span><span class="sk-cap"></span><button type="button" aria-label="Weiter">›</button>'
  const [back, step, cap, next] = bar.children
  document.body.append(bar)
  let i = 0
  const go = (n) => {
    i = Math.max(0, Math.min(screens.length - 1, n))
    screens.forEach((s, k) => s.classList.toggle('on', k === i))
    step.textContent = (i + 1) + '/' + screens.length
    cap.textContent = screens[i].dataset.caption || ''
    back.disabled = i === 0
    next.disabled = i === screens.length - 1
    window.scrollTo(0, 0)
  }
  back.onclick = () => go(i - 1)
  next.onclick = () => go(i + 1)
  document.addEventListener('click', (e) => {
    if (e.target.closest('a')) e.preventDefault()
    const t = e.target.closest('[data-go]')
    if (!t) return
    const to = t.dataset.go
    const n = /^\\d+$/.test(to) ? Number(to) - 1 : screens.findIndex((s) => s.id === to.replace(/^#/, ''))
    if (n >= 0) go(n)
  })
  document.addEventListener('submit', (e) => e.preventDefault())
  window.sketch = { go, count: screens.length }
  go(Math.max(0, Number(location.hash.slice(1) || 1) - 1))
})()
`

const page1 = (title, css, body, after = '') => `<!doctype html>
<html lang="de"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>${escape(title || 'Entwurf')}</title>
<style>${css}
${SKETCH_CSS}
${after}</style></head>
<body>
${body.trim()}
<script>${SKETCH_JS}</script>
</body></html>`

function warnSize(file, html) {
  const kb = Math.round(Buffer.byteLength(html) / 1000)
  if (kb > 640) console.warn(`⚠️ ${basename(file)} is ${kb} KB: the app keeps at most ~650 KB. Use fewer steps or smaller pictures.`)
}

/** A clickable sketch: the screens in one self-contained HTML file with the app's styles and font. */
export function buildSketch(source) {
  const title = /<title>([\s\S]*?)<\/title>/i.exec(source)?.[1]?.trim() ?? 'Entwurf'
  const own = [...source.matchAll(/<style>([\s\S]*?)<\/style>/gi)].map((m) => m[1]).join('\n')
  const body = source.replace(/<title>[\s\S]*?<\/title>/gi, '').replace(/<style>[\s\S]*?<\/style>/gi, '')
  if (/<script\b|\son[a-z]+\s*=/i.test(body)) throw new Error('sketch: no scripts of your own (data-go does the clicking)')
  if (/\b(?:src|href)\s*=\s*["']?(?:https?:)?\/\//i.test(body) || /url\(\s*["']?(?:https?:)?\/\//i.test(own)) throw new Error('sketch: nothing from the internet (inline pictures as data: URLs)')
  const count = (body.match(/class="[^"]*\bscreen\b/g) ?? []).length
  if (!count) throw new Error('sketch: no <section class="screen" …> found')
  const appCss = readFileSync(resolve(ROOT, 'src/index.css'), 'utf8').replace(/url\(\/[^)]*\)/g, 'none')
  return { html: page1(title, `${fontFaces()}\n${appCss}\n.screen{min-height:calc(100vh - 84px)}\n${own}`, body), title, count }
}

async function launch() {
  const { chromium } = await import('playwright')
  return chromium.launch({ executablePath: process.env.CHROMIUM_PATH || (existsSync('/opt/pw-browsers/chromium') ? '/opt/pw-browsers/chromium' : undefined) })
}

/** Builds the sketch file, a picture of each screen and the board. */
export async function sketch(input, { out, name } = {}) {
  name ??= basename(input).replace(/\.html?$/i, '')
  out ??= `/tmp/sketch-${name}`
  const { html, title, count } = buildSketch(readFileSync(input, 'utf8'))
  mkdirSync(out, { recursive: true })
  const file = resolve(out, `${name}.html`)
  writeFileSync(file, html)
  warnSize(file, html)
  const browser = await launch()
  const pictures = []
  try {
    const page = await (await browser.newContext({ viewport: PHONE, deviceScaleFactor: 2, locale: 'de-DE' })).newPage()
    // A sketch must work without the internet: anything but the file itself is refused.
    await page.route(/^https?:/, (r) => r.abort())
    await page.goto(pathToFileURL(file).href + '?shots')
    await page.evaluate(() => document.fonts.ready)
    for (let i = 0; i < count; i++) {
      await page.evaluate((n) => window.sketch.go(n), i)
      const caption = await page.evaluate(() => document.querySelector('.screen.on')?.dataset.caption ?? '')
      const marks = await page.locator('.screen.on [data-mark]').count()
      pictures.push(await frame(page, resolve(out, `${name}-${i + 1}.jpg`), { caption, step: i + 1, mark: marks ? '.screen.on [data-mark]' : [] }))
    }
    return { sketch: file, pictures, board: await board(page, pictures, resolve(out, `${name}-board.jpg`), { title }), title }
  } finally {
    await browser.close()
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [cmd, input, ...rest] = process.argv.slice(2)
  const opt = (k) => {
    const i = rest.indexOf(`--${k}`)
    return i >= 0 ? rest[i + 1] : undefined
  }
  if (cmd !== 'sketch' || !input) {
    console.error('usage: node scripts/storyboard.mjs sketch <screens.html> [--out dir] [--name a]  (see the top of this file)')
    process.exit(2)
  }
  sketch(input, { out: opt('out'), name: opt('name') })
    .then((r) => {
      console.log(`Sketch "${r.title}":`)
      console.log(`  ${r.sketch}  (clickable: attach it, the reply shows it)`)
      for (const p of r.pictures) console.log(`  ${p}`)
      console.log(`  ${r.board}`)
    })
    .catch((e) => {
      console.error(e.message)
      process.exit(1)
    })
}
