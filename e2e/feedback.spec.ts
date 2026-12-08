import { expect, test } from '@playwright/test'
import { freshDevice, proof } from './helpers'
import { card, seed } from './seed'

test('report a bug with a screenshot from inside the app', async ({ page, context, request }, info) => {
  await freshDevice(context)
  const marker = `Foil-Karten werden nicht erkannt ${info.project.name} ${Date.now()}`
  await page.goto('/settings')
  await page.getByRole('link', { name: 'Fehler, Wunsch oder Frage' }).click()
  await expect(page.getByRole('heading', { name: 'Fehler, Wunsch oder Frage' })).toBeVisible()

  // Something went wrong earlier in the session; it should travel with the report.
  await page.evaluate(() => console.error('Kamera-Test-Fehler'))

  await page.getByRole('button', { name: 'Etwas funktioniert nicht' }).click()
  // Questions need the inbox (account sync), which this server doesn't have.
  await expect(page.getByTestId('kind-question')).toHaveCount(0)
  await page.getByRole('textbox', { name: 'Was ist passiert, und was hast du erwartet?' }).fill(marker)
  await page.getByLabel('Screenshot anhängen').setInputFiles('public/icon-512.png')
  await expect(page.getByAltText('Screenshot-Vorschau')).toBeVisible()
  await proof(page, info, '60-feedback-form')
  await page.getByRole('button', { name: 'Senden' }).click()
  await expect(page.getByRole('status')).toHaveText('Danke! Deine Nachricht wurde gesendet.')
  await expect(page.getByTestId('sent-feedback')).toContainText(marker)
  await proof(page, info, '61-feedback-sent')

  // The developer's side: the report arrived with screenshot and context.
  const res = await request.get(`${process.env.E2E_SYNC_URL ?? 'http://localhost:8788'}/feedback`, { headers: { Authorization: 'Bearer e2e-token' } })
  const all = (await res.json()) as { kind: string; message: string; screenshot: string; context: Record<string, unknown> }[]
  const mine = all.find((f) => f.message === marker)!
  expect(mine.kind).toBe('bug')
  expect(mine.screenshot).toMatch(/^data:image\/jpeg;base64,/)
  expect(mine.context.page).toBe('/feedback')
  expect(mine.context.language).toBe('de')
  expect(typeof mine.context.version).toBe('string')
  expect(JSON.stringify(mine.context.errors)).toContain('Kamera-Test-Fehler')

  // A wish, without screenshot.
  await page.getByRole('button', { name: 'Ich wünsche mir …' }).click()
  await page.getByRole('textbox', { name: 'Was soll die App können?' }).fill('Preisverlauf pro Karte ' + marker)
  await page.getByRole('button', { name: 'Senden' }).click()
  await expect(page.getByTestId('sent-feedback').locator('.list-row')).toHaveCount(2)
})

test('a report from a deck carries its cards (no prices) and a short device name', async ({ page, context, request }, info) => {
  await freshDevice(context)
  await seed(page, [{ id: 'd9', kind: 'deck', name: 'Feuerwerk', format: 'casual' }], [
    { id: 'x1', folderId: 'd9', card: card('Lightning Bolt'), qty: 4, foil: false, condition: 'NM', addedAt: Date.now(), board: 'main' },
  ])
  // From the collection (no card list to attach) via Einstellungen: no box.
  await page.goto('/')
  await page.goto('/settings')
  await page.getByRole('link', { name: 'Fehler, Wunsch oder Frage' }).click()
  await expect(page.getByTestId('with-page')).toHaveCount(0)
  // From a deck via Einstellungen (the usual way): the deck counts, not Einstellungen.
  await page.goto('/deck/d9')
  await expect(page.getByRole('heading', { name: 'Feuerwerk' })).toBeVisible()
  await page.getByRole('link', { name: 'Einstellungen' }).first().click()
  await page.getByRole('link', { name: 'Fehler, Wunsch oder Frage' }).click()
  await expect(page.getByTestId('with-page')).toBeChecked()
  await expect(page.getByText('/deck/d9')).toBeVisible()
  const marker = `Deckfehler ${info.project.name} ${Date.now()}`
  await page.getByRole('textbox', { name: 'Was ist passiert, und was hast du erwartet?' }).fill(marker)
  await page.getByRole('button', { name: 'Senden' }).click()
  await expect(page.getByRole('status')).toHaveText('Danke! Deine Nachricht wurde gesendet.')

  const res = await request.get(`${process.env.E2E_SYNC_URL ?? 'http://localhost:8788'}/feedback`, { headers: { Authorization: 'Bearer e2e-token' } })
  const all = (await res.json()) as { message: string; snapshot: { folder: { name: string }; entries: { name: string; qty: number }[] }; context: Record<string, string> }[]
  const mine = all.find((f) => f.message === marker)!
  expect(mine.context.from).toBe('/deck/d9')
  expect(mine.context.device).toMatch(/ · /)
  expect(mine.context.device).not.toMatch(/Mozilla/)
  expect(mine.snapshot.folder.name).toBe('Feuerwerk')
  expect(mine.snapshot.entries).toEqual([expect.objectContaining({ name: 'Lightning Bolt', qty: 4 })])
  expect(JSON.stringify(mine.snapshot)).not.toMatch(/eur|usd|price/)
})

test('💬 on any page: feedback about that page in a sheet, with a screenshot, without leaving it', async ({ page, context, request }, info) => {
  await freshDevice(context)
  await seed(page, [{ id: 'd7', kind: 'deck', name: 'Kobolde', format: 'casual' }], [
    { id: 'k1', folderId: 'd7', card: card('Lightning Bolt'), qty: 3, foil: false, condition: 'NM', addedAt: Date.now(), board: 'main' },
  ])
  await page.goto('/deck/d7')
  await expect(page.getByRole('heading', { name: 'Kobolde' })).toBeVisible()
  await page.getByTestId('feedback-fab').click()
  const sheet = page.getByRole('dialog', { name: 'Fehler, Wunsch oder Frage' })
  await expect(sheet).toBeVisible()
  await expect(sheet.getByTestId('about-page')).toHaveText('Diese Seite: Kobolde')
  await expect(sheet.getByTestId('about-page')).toHaveAttribute('aria-pressed', 'true')
  await expect(sheet.getByRole('textbox')).toBeFocused()
  await expect(sheet.getByAltText('Screenshot-Vorschau')).toBeVisible({ timeout: 15_000 })
  await expect(sheet.getByTestId('with-page')).toBeChecked()
  await proof(page, info, '62-feedback-sheet')
  const marker = `Kobolde-Fehler ${info.project.name} ${Date.now()}`
  await sheet.getByRole('textbox').fill(marker)
  await sheet.getByRole('button', { name: 'Senden', exact: true }).click()
  await expect(page.getByRole('status')).toHaveText('Danke! Deine Nachricht wurde gesendet.')
  await expect(sheet).toHaveCount(0)
  await expect(page).toHaveURL(/\/deck\/d7$/) // still where he was
  expect(await page.evaluate(() => localStorage.getItem('manaledger.feedback-draft'))).toBeNull() // sent: no draft left

  // "Etwas anderes": not about this page, so no cards and no automatic screenshot.
  await page.getByTestId('feedback-fab').click()
  await sheet.getByTestId('about-other').click()
  await expect(sheet.getByTestId('with-page')).toHaveCount(0)
  await expect(sheet.getByAltText('Screenshot-Vorschau')).toHaveCount(0)
  await sheet.getByRole('button', { name: 'Ich wünsche mir …' }).click()
  await sheet.getByRole('textbox').fill('Allgemeiner Wunsch ' + marker)
  await sheet.getByRole('button', { name: 'Senden', exact: true }).click()
  await expect(sheet).toHaveCount(0)

  const res = await request.get(`${process.env.E2E_SYNC_URL ?? 'http://localhost:8788'}/feedback`, { headers: { Authorization: 'Bearer e2e-token' } })
  const all = (await res.json()) as { kind: string; message: string; screenshot: string | null; snapshot: { folder: { name: string } } | null; context: Record<string, string> }[]
  const first = all.find((f) => f.message === marker)!
  expect(first.context.from).toBe('/deck/d7')
  expect(first.snapshot?.folder.name).toBe('Kobolde')
  expect(first.screenshot).toMatch(/^data:image\/jpeg;base64,/)
  const second = all.find((f) => f.message === 'Allgemeiner Wunsch ' + marker)!
  expect(second.kind).toBe('wish')
  expect(second.context.from).toBe('')
  expect(second.snapshot).toBeNull()
  expect(second.screenshot).toBeNull()

  // Not in the way: no 💬 in the scanner or while playtesting.
  await page.goto('/scan')
  await expect(page.getByTestId('feedback-fab')).toHaveCount(0)
})

test('mark up the screenshot: a box, undo, an arrow', async ({ page, context }, info) => {
  await freshDevice(context)
  await seed(page, [{ id: 'd8', kind: 'deck', name: 'Elfen', format: 'casual' }], [])
  await page.goto('/deck/d8')
  await page.getByTestId('feedback-fab').click()
  const sheet = page.getByRole('dialog', { name: 'Fehler, Wunsch oder Frage' })
  await expect(sheet.getByAltText('Screenshot-Vorschau')).toBeVisible({ timeout: 15_000 })
  const before = await sheet.getByAltText('Screenshot-Vorschau').getAttribute('src')
  await sheet.getByTestId('shot-mark').click()
  const marker = page.getByRole('dialog', { name: 'Markiere, was du meinst' })
  const canvas = marker.getByTestId('annotate-canvas')
  await expect(canvas).toBeVisible()
  const box = (await canvas.boundingBox())!
  const drag = async (x1: number, y1: number, x2: number, y2: number) => {
    await page.mouse.move(box.x + box.width * x1, box.y + box.height * y1)
    await page.mouse.down()
    await page.mouse.move(box.x + box.width * x2, box.y + box.height * y2, { steps: 6 })
    await page.mouse.up()
  }
  await drag(0.2, 0.2, 0.6, 0.35) // a box
  await marker.getByRole('button', { name: 'Rückgängig' }).click()
  await expect(marker.getByRole('button', { name: 'Rückgängig' })).toBeDisabled()
  await drag(0.2, 0.2, 0.6, 0.35)
  await marker.getByTestId('tool-arrow').click()
  await drag(0.8, 0.7, 0.55, 0.4)
  await proof(page, info, '63-feedback-markup')
  await marker.getByTestId('annotate-done').click()
  await expect(marker).toHaveCount(0)
  const after = await sheet.getByAltText('Screenshot-Vorschau').getAttribute('src')
  expect(after).toMatch(/^data:image\/jpeg;base64,/)
  expect(after).not.toBe(before)
})

test('over the limits a report is saved and gets its turn later: the message says when', async ({ page, context }) => {
  await freshDevice(context)
  // The database's answer for a report over 5 an hour: it waits until 35 minutes from now.
  const turn = new Date(Date.now() + 35 * 60_000)
  await page.route('**/feedback', (route) =>
    route.request().method() === 'POST' ? route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify({ release_at: turn.toISOString() }) }) : route.fallback(),
  )
  await page.goto('/feedback')
  await page.getByRole('textbox', { name: 'Was ist passiert, und was hast du erwartet?' }).fill('Noch eine Meldung')
  await page.getByRole('button', { name: 'Senden' }).click()
  const time = turn.toLocaleTimeString('de-DE', { hour: '2-digit', minute: '2-digit' })
  const day = turn.toDateString() === new Date().toDateString() ? 'heute' : 'morgen'
  await expect(page.getByRole('status')).toHaveText(
    `Gespeichert! Du bist gerade über deinem Limit, darum kommt diese Nachricht ${day} um ${time} Uhr an die Reihe.`,
  )
  // Saved, so the form is empty again.
  await expect(page.getByRole('textbox', { name: 'Was ist passiert, und was hast du erwartet?' })).toHaveValue('')
})

test('far too many reports at once (30 waiting): the message says so, the text stays', async ({ page, context }) => {
  await freshDevice(context)
  await page.route('**/feedback', (route) => (route.request().method() === 'POST' ? route.fulfill({ status: 429, body: 'FEEDBACK_RATE_LIMIT' }) : route.fallback()))
  await page.goto('/feedback')
  await page.getByRole('textbox', { name: 'Was ist passiert, und was hast du erwartet?' }).fill('Noch eine Meldung')
  await page.getByRole('button', { name: 'Senden' }).click()
  await expect(page.getByRole('status')).toHaveText('Das sind gerade zu viele Nachrichten auf einmal. Bitte warte ein bisschen, bevor du weitere schickst.')
  await expect(page.getByRole('textbox', { name: 'Was ist passiert, und was hast du erwartet?' })).toHaveValue('Noch eine Meldung')
})

test('an unsent message survives closing the sheet and leaving the page', async ({ page, context }) => {
  await freshDevice(context)
  await page.goto('/settings')
  await page.getByTestId('feedback-fab').click()
  await page.getByRole('button', { name: 'Ich wünsche mir …' }).click()
  await page.getByRole('textbox', { name: 'Was soll die App können?' }).fill('Entwurf bleibt')
  await page.goto('/decks')
  await page.getByTestId('feedback-fab').click()
  await expect(page.getByRole('textbox', { name: 'Was soll die App können?' })).toHaveValue('Entwurf bleibt')
})

test('an unsent draft keeps its screenshot', async ({ page, context }) => {
  await freshDevice(context)
  await page.goto('/settings')
  await page.getByTestId('feedback-fab').click()
  const sheet = page.getByRole('dialog', { name: 'Fehler, Wunsch oder Frage' })
  await expect(sheet.getByAltText('Screenshot-Vorschau')).toBeVisible({ timeout: 15_000 })
  await sheet.getByRole('textbox').fill('Mit Bild')
  const src = await sheet.getByAltText('Screenshot-Vorschau').getAttribute('src')
  await page.reload()
  await page.getByTestId('feedback-fab').click()
  await expect(page.getByRole('textbox', { name: 'Was ist passiert, und was hast du erwartet?' })).toHaveValue('Mit Bild')
  await expect(page.getByAltText('Screenshot-Vorschau')).toHaveAttribute('src', src!)
})

test('a photo of a sketch on paper: pictures can be added to any report, from the gallery or (on a phone) the camera', async ({ page, context }, info) => {
  await freshDevice(context)
  await page.goto('/feedback') // the form on its own page: no screenshot of a page
  const more = page.getByTestId('more-pictures')
  await expect(page.getByTestId('photo-hint')).toContainText('Zeichne deine Idee auf Papier')
  // Phones and tablets get the camera too; a desktop only the file picker.
  await expect(more.getByTestId('answer-pic-camera')).toHaveCount(info.project.name === 'phone' ? 1 : 0)
  const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==', 'base64')
  await more.getByTestId('answer-pic-input').setInputFiles({ name: 'sketch.png', mimeType: 'image/png', buffer: png })
  await expect(more.locator('img')).toHaveCount(1)
  await expect(more.getByRole('button', { name: /Bild 1 entfernen|Remove picture 1/ })).toBeVisible()
})
