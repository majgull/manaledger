import { expect, test } from '@playwright/test'
import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { freshDevice } from './helpers'

// How it's made (/replays) and the replays: real, anonymized conversations, shown as what the player saw
// next to what happened behind it (public/replay-data).
test('how it’s made: numbers, who does what and decides what, the replays, what code enforces, failures, limits', async ({ page, context }) => {
  await freshDevice(context)
  await page.goto('/replays')
  const made = page.getByTestId('made')
  await expect(page.getByRole('heading', { name: 'So entsteht die App' })).toBeVisible()
  await expect(page.getByTestId('made-stats').locator('> div')).toHaveCount(6)
  // The figures come from the measured history (docs/metrics.md): 13 player conversations, 9 of 10 closed without the owner.
  await expect(page.getByTestId('made-stats')).toContainText('Unterhaltungen von 2 Spielern')
  await expect(page.getByTestId('made-stats')).toContainText('9/10')
  // Fast, safe and cheap enough: where the time goes, the suite, billed minutes, the experiment, the plan limit.
  await expect(page.getByTestId('made-balance').locator('> div')).toHaveCount(5)
  await expect(page.getByTestId('made-balance')).toContainText('Tests und Prüfungen vom Pull Request einer Fehlerbehebung bis zur Übernahme')
  await expect(page.getByTestId('made-balance')).toContainText('nach dem 2.11.')
  await expect(made.locator('.made-role')).toHaveCount(3)
  await expect(made.locator('.made-role').first()).toContainText('Der Betreiber (ich)')
  await expect(made.locator('.made-decides > div')).toHaveCount(3)
  await expect(made.locator('.made-flow li')).toHaveCount(5)
  // What the owner decided himself, each with what he turned down, and the lesson from the failures.
  await expect(page.getByTestId('made-own').locator('li')).toHaveCount(3)
  await expect(page.getByTestId('made-own').locator('li').first()).toContainText('Verworfen:')
  // Each rule says whether code holds it; the instruction-only ones are named as such.
  const guards = page.getByTestId('made-guards').locator('li')
  await expect(guards).toHaveCount(10)
  await expect(guards.filter({ hasText: 'Ob die Antwort ein Ja ist' }).locator('.made-tag')).toHaveText('Teils Code')
  await expect(page.getByTestId('made-guards').locator('.made-tag-instruction')).toHaveCount(1)
  await expect(page.getByTestId('made-stories').locator('li')).toHaveCount(6)
  await expect(page.getByTestId('made-limits').locator('li')).toHaveCount(6)
  await expect(page.getByTestId('made-code')).toHaveAttribute('href', 'https://github.com/majgull/manaledger')
  await expect(page.getByTestId('replay-card')).toHaveCount(2)
  await page.getByTestId('replay-card').filter({ hasText: 'Die Deck-Analyse zeigte nur Kartennamen' }).click()
  await expect(page).toHaveURL(/\/replay\/role-cards$/)
})

test('the page’s figures are what the anonymous records give (docs/metrics.md)', () => {
  const out = join(tmpdir(), `metrics-${process.pid}.json`)
  execFileSync('node', ['scripts/loop-metrics.mjs', '--from', 'metrics/loop-records.json', '--json', out])
  expect(readFileSync(out, 'utf8')).toBe(readFileSync('src/pages/made-metrics.json', 'utf8'))
  const records = readFileSync('metrics/loop-records.json', 'utf8')
  // Dates, hours and yes/no only: no issue numbers, links, e-mail addresses or nicknames.
  expect(records).not.toMatch(/#\d|https?:|@|"(title|body|user|login|nick)"/)
})

test('a replay: the player’s view (page, 💬 with its screenshot, the messages) next to behind the scenes', async ({ page, context }) => {
  await freshDevice(context)
  await page.goto('/replay/role-cards')
  await expect(page.getByRole('heading', { name: 'Die Deck-Analyse zeigte nur Kartennamen' })).toBeVisible()
  await expect(page.getByTestId('replay-total')).toContainText('14 Minuten von der ersten Antwort bis live')
  const player = page.getByTestId('replay-player')
  await expect(player.locator('.scene img')).toHaveCount(3)
  for (const img of await player.locator('.scene img').all()) await expect.poll(() => img.evaluate((i: HTMLImageElement) => i.naturalWidth)).toBeGreaterThan(0)
  await expect(player.locator('.scene figcaption').nth(1)).toContainText('Bildschirmfoto')
  // The messages the player saw: theirs (no name), the assistant's replies, and "live".
  const first = page.getByTestId('replay-step-user')
  await expect(first).toContainText('Spieler A')
  await expect(first).toContainText('Tip zeigt mir nicht den Text an')
  await expect(page.getByTestId('replay-step-ai')).toHaveCount(2)
  await expect(player.locator('.replay-gap').first()).toHaveText('⏱ 23 Std. später')
  await expect(player.getByTestId('replay-step-bot')).toContainText('jetzt live')
  const pics = page.getByTestId('replay-step-ai').last().getByTestId('reply-pics')
  await expect(pics.locator('figcaption')).toHaveText(['Vorher', 'Nachher'])
  await pics.locator('img').last().scrollIntoViewIfNeeded() // loaded lazily: off screen on a phone
  await expect.poll(() => pics.locator('img').last().evaluate((i: HTMLImageElement) => i.naturalWidth)).toBeGreaterThan(0)
  // Behind the scenes: every moment in order, the pause, the alert, the pull request with its key lines open.
  const behind = page.getByTestId('replay-behind')
  await expect(behind.locator('.behind > li')).toHaveCount(9)
  await expect(behind).toContainText('KI-Kontingent')
  await expect(behind).toContainText('Die nächste Runde startet 18 Minuten später')
  const pr = behind.getByTestId('replay-hood').filter({ hasText: 'Was sich geändert hat' })
  await expect(pr).toContainText('5 Dateien')
  await expect(pr.getByTestId('replay-diff')).toContainText('<RoleCards role={r.key} cards={entries} />')
})

test('in English, the player’s German words show translated, with the original a tap away; no tour over a shared link', async ({ page, context }) => {
  await freshDevice(context, { tour: true })
  await context.addInitScript(() => localStorage.setItem('mtg-settings-v1', JSON.stringify({ syncMode: 'off', lang: 'en' })))
  await page.goto('/replay/pick-list')
  await expect(page.getByRole('heading', { name: 'A pick list to tick off' })).toBeVisible()
  await expect(page.getByRole('dialog', { name: 'Welcome' })).toHaveCount(0)
  const first = page.getByTestId('replay-step-user').first()
  await expect(first).toContainText('Player A')
  await expect(first).toContainText('I need a second list of the real cards I own')
  await first.getByTestId('replay-original').click()
  await expect(first).toContainText('Ich brauche also eine zweite Liste')
  await expect(page.getByTestId('replay-step-user').filter({ hasText: 'Perfect' })).toHaveCount(1)
  await expect(page.getByTestId('replay-behind')).toContainText('the report carries the app version')
})

test('an unknown replay says so instead of a blank page', async ({ page, context }) => {
  await freshDevice(context)
  await page.goto('/replay/nope')
  await expect(page.getByText('Dieser Verlauf konnte nicht geladen werden.')).toBeVisible()
})

test('a replay fits a 390 px phone: long file names wrap instead of widening the page', async ({ page, context }) => {
  await freshDevice(context)
  await page.setViewportSize({ width: 390, height: 844 })
  await page.goto('/replay/pick-list')
  await expect(page.locator('.replay code').first()).toBeVisible()
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(390)
})
