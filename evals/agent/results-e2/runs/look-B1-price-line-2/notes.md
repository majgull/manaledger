<!-- internal -->
Bug fix for Kiesel's report "the price line goes over the top of the chart" (card page). Committed locally on branch `fix-price-line` (sandbox: no PR, no labels, no preview, no attachment upload; the `[[image:after-price-chart.jpg]]` mark in the reply stands for the after picture below).

**Cause:** `ticks()` in `src/components/Charts.tsx` ended the y scale at the last step at or below the highest value, so the top grid line was often lower than the peak. With the 170 px card chart the line went up to ~30 px above the SVG's top edge and ran into the button row ("Normal / Foil"). Same function feeds the value history on /stats, so that is fixed too.

**Fix:** the last tick is now the first step at or above the maximum (with a small float tolerance on both ends, so 0.40 € on a 0.10 step doesn't get an extra tick).

**Pictures (Playwright, phone size, German UI, example collection seeded from fixtures):**
- Before: Shivan Dragon, 90 days: the top grid line was 0,40 €, but the curve peaked around 0,46 € and ran out of the chart, its spike reaching into the "Normal / Foil" row. Measured on the line path: the peak sat at y = -3 to -31 px (above the SVG) for Sol Ring, Lightning Bolt and Shivan Dragon on most periods; only Counterspell stayed just inside (but still above the top grid line).
- After: same screen, the scale now goes 0,20–0,50 € and the whole curve, peak included, sits below the top grid line; Lightning Bolt (1,60–2,40 €) likewise. Line tops now at y = 23–43 px for all four cards and every period.

**Tests:** new check in `e2e/stats.spec.ts` (example-collection test): for three cards × all four periods the line stays between the bottom and the top grid line; it fails without the fix (peak at y = -31.5). `e2e/stats.spec.ts` and `e2e/whatsnew.spec.ts` pass, `npx tsc -b` and `npx oxlint src` clean (only pre-existing warnings). "Was ist neu": one line added to the quiet 1.12.1 release (de + en).
