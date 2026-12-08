<!-- internal -->
Bug fix for "price line goes past the top of the chart" (Kiesel, card page).

Cause: `ticks()` in src/components/Charts.tsx stopped at the last clean step at or below the highest value, so the top grid line (y1 of the scale) could sit below the peak, and the line and its shaded area were drawn above the chart (the svg has `overflow: visible`) into the 30 Tage / Normal / Foil buttons. Every LineChart was affected: the card page's price history and the Value over time chart in Statistics. The ticks now run from at or below the lowest to at or above the highest value.

Pictures (phone size 412×915, German UI, example collection with its made-up price curves, today's date):
- Before: on every card and period I measured (Sol Ring, Lightning Bolt, Shivan Dragon × 30 days / 90 days / 1 year / All, 12 of 12) the line rose above the top grid line. On Sonnenring (Sol Ring), 90 days, the top label was 1,50 € and the peak (~1,54 €) poked over it; on Shivan Dragon, 90 days, the scale ended at 0,40 € while the curve climbed to ~0,47 €, reaching almost up to the "Normal / Foil" buttons.
- After: same cards and periods, 12 of 12 inside. Sonnenring's scale now goes to 1,60 €, Shivan Dragon's to 0,50 €, and the peaks sit below the top line with space to spare. Nothing else on the page moved.

Test: new Playwright test in e2e/stats.spec.ts with a fixed clock (so the example curves are the same on every run). It checks that the line stays between the top and bottom grid lines for two cards × four periods; it fails on the old code (Sol Ring, 30 days: line top at -31.5 vs grid 14) and passes now. e2e/stats.spec.ts and e2e/whatsnew.spec.ts pass (9/9), `npx tsc -b` is clean, `npx oxlint src` shows only existing warnings. One line added to "Was ist neu" 1.12.1 (quiet).

Sandbox: committed locally (fb3f104), no pull request, picture not attached; the reply's image mark stands for the after picture.
