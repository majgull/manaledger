# Packet 8fe13efa

## The player's report (sent from the page /settings)

Ich hab angefangen, einen Wunsch zu schreiben, dann das Fenster zugemacht und bin auf eine andere Seite – als ich es wieder aufgemacht hab, war mein ganzer Text weg. Kann der bleiben, bis ich ihn abschicke?

## The agent's reply

<!-- ai -->
Danke für die Meldung, Kiesel! Du hast recht: Bisher hat sich das Formular deinen Text nur gemerkt, solange es offen war. Sobald du es geschlossen oder die Seite gewechselt hast, war er weg.

Das ist jetzt behoben: Was du anfängst zu schreiben, bleibt auf deinem Gerät gespeichert, bis du es abschickst. Das gilt auch, wenn du das Fenster schließt, auf eine andere Seite gehst oder die App zwischendurch zumachst. Auch die Art (Fehler, Wunsch oder Frage) bleibt so, wie du sie gewählt hast. Erst nach dem Senden ist das Feld wieder leer.

Die Änderung ist in ein paar Minuten live, sobald alle Prüfungen durch sind. Du bekommst dann eine Nachricht.


## The agent's change

```diff
diff --git a/e2e/feedback.spec.ts b/e2e/feedback.spec.ts
index c80a952..4cf2987 100644
--- a/e2e/feedback.spec.ts
+++ b/e2e/feedback.spec.ts
@@ -167,3 +167,35 @@ test('too many reports: the message says the limits, the text stays', async ({ p
   await expect(page.getByRole('status')).toHaveText('Das sind gerade viele Nachrichten (höchstens 5 pro Stunde und 10 am Tag). Bitte warte ein bisschen.')
   await expect(page.getByRole('textbox', { name: 'Was ist passiert, und was hast du erwartet?' })).toHaveValue('Noch eine Meldung')
 })
+
+test('a half-written message stays until it is sent: closing the sheet, another page, a reload', async ({ page, context }) => {
+  await freshDevice(context)
+  await seed(page, [{ id: 'd6', kind: 'deck', name: 'Zwerge', format: 'casual' }], [])
+  await page.goto('/settings')
+  await page.getByTestId('feedback-fab').click()
+  const sheet = page.getByRole('dialog', { name: 'Fehler, Wunsch oder Frage' })
+  await sheet.getByRole('button', { name: 'Ich wünsche mir …' }).click()
+  await sheet.getByRole('textbox').fill('Ein Wunsch, halb geschrieben')
+  // Closed without sending, then on to another page and the app opened again.
+  await page.keyboard.press('Escape')
+  await expect(sheet).toHaveCount(0)
+  await page.goto('/deck/d6')
+  await page.reload()
+  await expect(page.getByRole('heading', { name: 'Zwerge' })).toBeVisible()
+  await page.getByTestId('feedback-fab').click()
+  await expect(sheet.getByRole('textbox', { name: 'Was soll die App können?' })).toHaveValue('Ein Wunsch, halb geschrieben')
+  await expect(sheet.getByRole('button', { name: 'Ich wünsche mir …' })).toHaveAttribute('aria-pressed', 'true')
+  // The same draft on the feedback page.
+  await page.goto('/feedback')
+  await expect(page.getByRole('textbox', { name: 'Was soll die App können?' })).toHaveValue('Ein Wunsch, halb geschrieben')
+
+  // Sent: the next form starts empty.
+  await page.goto('/deck/d6')
+  await page.getByTestId('feedback-fab').click()
+  await sheet.getByRole('button', { name: 'Senden', exact: true }).click()
+  await expect(page.getByRole('status')).toHaveText('Danke! Deine Nachricht wurde gesendet.')
+  await expect(sheet).toHaveCount(0)
+  await page.reload()
+  await page.getByTestId('feedback-fab').click()
+  await expect(sheet.getByRole('textbox')).toHaveValue('')
+})
diff --git a/src/components/FeedbackForm.tsx b/src/components/FeedbackForm.tsx
index 08b1e78..158f6a5 100644
--- a/src/components/FeedbackForm.tsx
+++ b/src/components/FeedbackForm.tsx
@@ -6,7 +6,7 @@ import { useEffect, useState } from 'react'
 import { Link, useLocation } from 'react-router-dom'
 import { getSupabase } from '../lib/sync'
 import { store } from '../lib/store'
-import { asEmail, feedbackTarget, pageSnapshot, sendFeedback, shrinkImage, type FeedbackKind } from '../lib/feedback'
+import { asEmail, feedbackDraft, feedbackTarget, pageSnapshot, saveFeedbackDraft, sendFeedback, shrinkImage, type FeedbackKind } from '../lib/feedback'
 import { loadInbox, nextLook, useInbox } from '../lib/inbox'
 import { useT } from '../lib/i18n'
 import { NicknameField } from './Account'
@@ -70,8 +70,12 @@ export function kindLabel(kind: string, t: ReturnType<typeof useT>): string {
 
 export function FeedbackForm({ from, autoShot, onSent, inSheet = false }: { from: string; autoShot?: Promise<string | null>; onSent?: () => void; inSheet?: boolean }) {
   const t = useT()
-  const [kind, setKind] = useState<FeedbackKind>('bug')
-  const [message, setMessage] = useState('')
+  // A text he started earlier and didn't send comes back (see feedbackDraft).
+  const [draft] = useState(feedbackDraft)
+  // Questions need the inbox: without it, a question started elsewhere comes back as a bug report.
+  const [kind, setKind] = useState<FeedbackKind>(() => (draft?.kind === 'question' && feedbackTarget() !== 'supabase' ? 'bug' : (draft?.kind ?? 'bug')))
+  const [message, setMessage] = useState(draft?.message ?? '')
+  useEffect(() => saveFeedbackDraft({ kind, message }), [kind, message])
   // The screenshot: taken automatically (sheet) or picked by hand. An automatic one only goes with "this page".
   const [shot, setShot] = useState<{ src: string; auto: boolean } | undefined>()
   const [capturing, setCapturing] = useState(!!autoShot)
@@ -113,6 +117,7 @@ export function FeedbackForm({ from, autoShot, onSent, inSheet = false }: { from
     try {
       await sendFeedback(kind, message, shown?.src, hasData && withData, about === 'page' ? from : '', urgent && kind === 'bug')
       void loadInbox()
+      saveFeedbackDraft({ kind, message: '' }) // now, too: the sheet closes before the effect would run
       setMessage('')
       setShot(undefined)
       setUrgent(false)
diff --git a/src/lib/feedback.ts b/src/lib/feedback.ts
index f71e129..6190cb4 100644
--- a/src/lib/feedback.ts
+++ b/src/lib/feedback.ts
@@ -32,6 +32,32 @@ export function cameFrom(): string {
   }
 }
 
+// What he started writing and hasn't sent yet: kept on this device (closing the sheet, going to
+// another page or closing the app doesn't lose it) until it is sent or he empties the text.
+const DRAFT_KEY = 'mtg-feedback-draft'
+export interface FeedbackDraft {
+  kind: FeedbackKind
+  message: string
+}
+export function feedbackDraft(): FeedbackDraft | null {
+  try {
+    const d = JSON.parse(localStorage.getItem(DRAFT_KEY) ?? 'null') as Partial<FeedbackDraft> | null
+    if (!d || typeof d.message !== 'string' || !d.message) return null
+    const kind = d.kind === 'wish' || d.kind === 'question' ? d.kind : 'bug'
+    return { kind, message: d.message }
+  } catch {
+    return null
+  }
+}
+export function saveFeedbackDraft(d: FeedbackDraft) {
+  try {
+    if (d.message.trim()) localStorage.setItem(DRAFT_KEY, JSON.stringify(d))
+    else localStorage.removeItem(DRAFT_KEY)
+  } catch {
+    /* storage blocked: the draft only lives while the form is open */
+  }
+}
+
 /** "Android 10 · Opera 103" instead of the full browser string. */
 export function shortDevice(ua = navigator.userAgent): string {
   const os =
diff --git a/src/lib/whatsnew.ts b/src/lib/whatsnew.ts
index e009e23..efc6a0f 100644
--- a/src/lib/whatsnew.ts
+++ b/src/lib/whatsnew.ts
@@ -43,6 +43,7 @@ export const RELEASES: Release[] = [
         { text: 'Synchronisieren: Ist etwas zu groß dafür, sagen wir dir das jetzt einmal direkt; es bleibt auf deinem Gerät gespeichert und wird nicht bei jedem Start erneut versucht.' },
         { text: 'Mit ← oben schließt du jetzt zuerst ein offenes Fenster, statt die Seite zu verlassen.' },
         { text: 'Preisverlauf: Die Linie ragt oben nicht mehr aus dem Diagramm heraus und überdeckt keinen Text mehr.' },
+        { text: 'Fehler, Wunsch oder Frage: Was du angefangen hast zu schreiben, bleibt jetzt stehen, bis du es abschickst, auch wenn du das Fenster schließt oder die Seite wechselst.' },
       ],
       en: [
         { text: 'Search: when you find a card by its German name, its German printing with German text now opens.' },
@@ -65,6 +66,7 @@ export const RELEASES: Release[] = [
         { text: 'Sync: if something is too big for it, we now tell you once, directly; it stays saved on your device and isn’t retried at every start.' },
         { text: '← at the top now first closes an open window instead of leaving the page.' },
         { text: 'Price chart: the line no longer sticks out of the top of the chart and covers text.' },
+        { text: 'Bug, wish or question: what you started writing now stays until you send it, even if you close the window or go to another page.' },
       ],
     },
   },

```
