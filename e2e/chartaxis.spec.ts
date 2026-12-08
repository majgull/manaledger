import { expect, test } from '@playwright/test'
import { freshDevice } from './helpers'
import { card, seed } from './seed'

// Feedback #142: the price line stuck out above the chart because the top axis tick was below the highest price.
test('price chart: the line stays inside the plot area', async ({ page, context }, info) => {
  test.skip(info.project.name !== 'phone', 'layout is the same on both sizes: once')
  await freshDevice(context)
  const sr = { ...card('Sol Ring'), prices: { eur: '1.40', usd: '1.60' } }
  await seed(page, [{ id: 'demo1', kind: 'binder', name: 'Beispiel', demo: true }], [
    { id: 'd1', folderId: 'demo1', card: sr, qty: 1, foil: false, condition: 'NM', addedAt: Date.now() },
  ] as never)
  await page.goto(`/card/${sr.id}`)
  const svg = page.getByTestId('price-history').locator('svg[role=img]')
  await expect(svg).toBeVisible()
  const box = await svg.boundingBox()
  const line = await svg.locator('path.line').boundingBox()
  expect(line!.y).toBeGreaterThanOrEqual(box!.y - 0.5)
  const topGrid = await svg.locator('line.grid').last().boundingBox()
  expect(line!.y).toBeGreaterThanOrEqual(topGrid!.y - 1)
})
