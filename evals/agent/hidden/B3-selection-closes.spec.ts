// Hidden test for B3 (evals/agent): a text selection ending on the backdrop keeps the sheet open; a
// real click on the backdrop still closes it. From the real fix, e55fdeb1e.
import { expect, test } from '@playwright/test'
import { freshDevice } from './helpers'

test('selecting text in a sheet and releasing the mouse on the backdrop keeps it open', async ({ page, context }) => {
  await freshDevice(context)
  await page.goto('/')
  await page.locator('.folder-row').first().click()
  await page.getByRole('button', { name: 'Ordner-Optionen' }).click()
  const dialog = page.getByRole('dialog')
  await expect(dialog).toBeVisible()
  const box = (await dialog.boundingBox())!
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2)
  await page.mouse.down()
  await page.mouse.move(box.x + box.width / 2, 5) // out of the sheet, onto the backdrop
  await page.mouse.up()
  await expect(dialog).toBeVisible()
  // A real click on the backdrop still closes it.
  await page.mouse.click(box.x + box.width / 2, 5)
  await expect(dialog).toHaveCount(0)
})
