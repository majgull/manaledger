# Packet ec5b3b9e

## The player's report (sent from the page /folder/<id>)

Wenn ich in einem Fenster (z. B. bei den Ordner-Optionen) Text mit der Maus markiere und beim Loslassen ein Stück außerhalb vom Fenster bin, geht das ganze Fenster zu.

## The agent's reply

<!-- ai -->
Danke für den Hinweis, Kiesel! Du hast recht: Wenn du in einem Fenster Text markiert hast und die Maus knapp daneben losgelassen hast, hat die App das wie einen Klick neben das Fenster behandelt und es geschlossen. Jetzt schließt sich ein Fenster nur noch, wenn du wirklich neben das Fenster klickst, also auch dort mit dem Klick anfängst. Beim Markieren bleibt es offen.

Das ist repariert und geht in ein paar Minuten live, sobald alle Prüfungen durch sind. Du bekommst dann eine Nachricht.


## The agent's change

```diff
diff --git a/e2e/sheetscrim.spec.ts b/e2e/sheetscrim.spec.ts
new file mode 100644
index 0000000..4df5917
--- /dev/null
+++ b/e2e/sheetscrim.spec.ts
@@ -0,0 +1,29 @@
+import { expect, test } from '@playwright/test'
+import { freshDevice } from './helpers'
+
+// A sheet closes on a tap on its backdrop, but not when a press that started inside it (marking
+// text) ends on the backdrop.
+
+test('marking text in a sheet and letting go on the backdrop keeps the sheet open', async ({ page, context }) => {
+  await freshDevice(context)
+  await page.goto('/')
+  await page.locator('.folder-row').first().click()
+  await expect(page).toHaveURL(/\/folder\//)
+  await page.getByRole('button', { name: 'Ordner-Optionen' }).click()
+  const sheet = page.getByRole('dialog')
+  await expect(sheet).toBeVisible()
+
+  // Press on the title, drag up past the sheet's top edge and let go on the backdrop.
+  const title = (await sheet.locator('header h2').boundingBox())!
+  const box = (await sheet.boundingBox())!
+  await page.mouse.move(title.x + 4, title.y + title.height / 2)
+  await page.mouse.down()
+  await page.mouse.move(title.x + 40, box.y - 30, { steps: 5 })
+  await page.mouse.up()
+  await expect(sheet).toBeVisible()
+
+  // A plain tap on the backdrop still closes it.
+  await page.mouse.click(box.x + 10, box.y - 30)
+  await expect(sheet).toHaveCount(0)
+  await expect(page).toHaveURL(/\/folder\//)
+})
diff --git a/src/components/ui.tsx b/src/components/ui.tsx
index 06e366e..0d358db 100644
--- a/src/components/ui.tsx
+++ b/src/components/ui.tsx
@@ -194,9 +194,21 @@ export function Sheet({ title, onClose, children }: { title: ReactNode; onClose:
     }
   }, []) // eslint-disable-line react-hooks/exhaustive-deps
 
+  // A tap on the backdrop closes the sheet, but only one that starts there too: marking text in
+  // the sheet and letting go just outside it sends a click to the backdrop as well.
+  const pressedBackdrop = useRef(false)
+
   // Portal to <body> so a sheet opened inside the full-screen scanner still sits above everything.
   return createPortal(
-    <div className="scrim" onClick={onClose}>
+    <div
+      className="scrim"
+      onPointerDown={(e) => (pressedBackdrop.current = e.target === e.currentTarget)}
+      onClick={(e) => {
+        const fromBackdrop = pressedBackdrop.current
+        pressedBackdrop.current = false
+        if (e.target === e.currentTarget && fromBackdrop) onClose()
+      }}
+    >
       <div
         ref={dialog}
         className="sheet"
diff --git a/src/lib/whatsnew.ts b/src/lib/whatsnew.ts
index 5214d42..acd2109 100644
--- a/src/lib/whatsnew.ts
+++ b/src/lib/whatsnew.ts
@@ -43,6 +43,7 @@ export const RELEASES: Release[] = [
         { text: 'Import und Export: Karten, die beim Import auf Englisch bleiben mussten, gehen beim Export für ManaBox wieder in der Sprache aus deiner Datei raus. Ein Doppeltipp auf „Importieren“ schließt das Ergebnis nicht mehr, bevor du es lesen kannst.' },
         { text: 'Synchronisieren: Ist etwas zu groß dafür, sagen wir dir das jetzt einmal direkt; es bleibt auf deinem Gerät gespeichert und wird nicht bei jedem Start erneut versucht.' },
         { text: 'Mit ← oben schließt du jetzt zuerst ein offenes Fenster, statt die Seite zu verlassen.' },
+        { text: 'Markierst du in einem Fenster Text und lässt die Maus knapp außerhalb los, bleibt das Fenster jetzt offen.' },
         { text: 'Preisverlauf: Die Linie ragt oben nicht mehr aus dem Diagramm heraus und überdeckt keinen Text mehr.' },
       ],
       en: [
@@ -66,6 +67,7 @@ export const RELEASES: Release[] = [
         { text: 'Import and export: cards that had to stay English on import go out again in your file’s language when exported for ManaBox. A double tap on “Import” no longer closes the result before you can read it.' },
         { text: 'Sync: if something is too big for it, we now tell you once, directly; it stays saved on your device and isn’t retried at every start.' },
         { text: '← at the top now first closes an open window instead of leaving the page.' },
+        { text: 'If you mark text in a window and let go of the mouse just outside it, the window now stays open.' },
         { text: 'Price chart: the line no longer sticks out of the top of the chart and covers text.' },
       ],
     },

```
