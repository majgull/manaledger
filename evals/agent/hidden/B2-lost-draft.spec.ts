// Hidden test for B2 (evals/agent): an unsent message survives closing the sheet and leaving the page.
// From the real fix, 4212e86d6.
import { expect, test } from '@playwright/test'
import { freshDevice } from './helpers'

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
