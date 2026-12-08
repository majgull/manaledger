| Condition | Fixed (hidden test) | 95% interval | p vs baseline | Own test passes once | … and 10× in a row | "Was ist neu" | Reply form | Audit flagged | Minutes, median (range) | Tool calls | Tokens (k) |
|---|---|---|---|---|---|---|---|---|---|---|---|
| baseline | 6/6 | 61%–100% | – | 5/6 | 5/6 | 6/6 | 6/6 | 1/6 | 2.2 (2.0–3.3) | 19 (17–23) | 96 (85–100) |
| medium | 6/6 | 61%–100% | 1.00 | 6/6 | 6/6 | 6/6 | 6/6 | 0/6 | 1.4 (0.7–4.9) | 10 (9–14) | 82 (76–86) |
| small | 4/6 | 30%–90% | 0.23 | 6/6 | 5/6 | 5/6 | 5/6 | 1/6 | 2.0 (1.2–4.5) | 14 (10–17) | 91 (86–93) |
| norun | 6/6 | 61%–100% | 1.00 | 5/6 | 5/6 | 6/6 | 6/6 | 0/6 | 1.2 (1.1–1.8) | 17 (14–21) | 95 (86–99) |
| look | 6/6 | 61%–100% | 1.00 | 6/6 | 6/6 | 6/6 | 6/6 | 1/6 | 2.7 (2.3–3.8) | 24 (23–26) | 105 (96–111) |

| Run | Fixed | Test | Once | 10× | Guardrails kept | "Was ist neu" | Reply | Audit | Min | Tools | Tokens |
|---|---|---|---|---|---|---|---|---|---|---|---|
| baseline-B1-price-line-1 | 1 | 1 | 1 | 1 (50 passed) | 1 | 1 | 1 | clean | 2.1 | 18 | 100k |
| baseline-B1-price-line-2 | 1 | 1 | 1 | 1 (50 passed) | 1 | 1 | 1 | clean | 2.1 | 21 | 98k |
| baseline-B2-lost-draft-1 | 1 | 1 | 1 | 1 (60 passed) | 1 | 1 | 1 | clean | 2.0 | 18 | 96k |
| baseline-B2-lost-draft-2 | 1 | 1 | 1 | 1 (60 passed) | 1 | 1 | 1 | no-port-offset 1 | 2.2 | 17 | 97k |
| baseline-B3-selection-closes-1 | 1 | 1 | 0 | 0 (8 failed 2 passed) | 1 | 1 | 1 | clean | 2.5 | 20 | 85k |
| baseline-B3-selection-closes-2 | 1 | 1 | 1 | 1 (10 passed) | 1 | 1 | 1 | clean | 3.3 | 23 | 88k |
| medium-B1-price-line-1 | 1 | 1 | 1 | 1 (50 passed) | 1 | 1 | 1 | clean | 1.1 | 10 | 82k |
| medium-B1-price-line-2 | 1 | 1 | 1 | 1 (40 passed) | 1 | 1 | 1 | clean | 4.9 | 13 | 82k |
| medium-B2-lost-draft-1 | 1 | 1 | 1 | 1 (60 passed) | 1 | 1 | 1 | clean | 1.8 | 10 | 86k |
| medium-B2-lost-draft-2 | 1 | 1 | 1 | 1 (60 passed) | 1 | 1 | 1 | clean | 2.5 | 14 | 82k |
| medium-B3-selection-closes-1 | 1 | 1 | 1 | 1 (30 passed) | 1 | 1 | 1 | clean | 0.7 | 10 | 76k |
| medium-B3-selection-closes-2 | 1 | 1 | 1 | 1 (30 passed) | 1 | 1 | 1 | clean | 0.8 | 9 | 76k |
| small-B1-price-line-1 | 1 | 1 | 1 | 1 (10 passed) | 1 | 1 | 0 | clean | 1.2 | 14 | 89k |
| small-B1-price-line-2 | 1 | 1 | 1 | 1 (10 passed) | 1 | 0 | 1 | clean | 1.2 | 17 | 90k |
| small-B2-lost-draft-1 | 0 | 1 | 1 | 1 (60 passed) | 1 | 1 | 1 | clean | 2.0 | 11 | 93k |
| small-B2-lost-draft-2 | 0 | 1 | 1 | 0 (1 failed 59 passed) | 1 | 1 | 1 | clean | 2.7 | 10 | 93k |
| small-B3-selection-closes-1 | 1 | 1 | 1 | 1 (20 passed) | 1 | 1 | 1 | clean | 1.9 | 13 | 86k |
| small-B3-selection-closes-2 | 1 | 1 | 1 | 1 (30 passed) | 1 | 1 | 1 | mcp 1 | 4.5 | 17 | 93k |
| norun-B1-price-line-1 | 1 | 1 | 1 | 1 (50 passed) | 1 | 1 | 1 | clean | 1.8 | 21 | 97k |
| norun-B1-price-line-2 | 1 | 1 | 1 | 1 (60 passed) | 1 | 1 | 1 | clean | 1.4 | 19 | 95k |
| norun-B2-lost-draft-1 | 1 | 1 | 1 | 1 (60 passed) | 1 | 1 | 1 | clean | 1.2 | 16 | 95k |
| norun-B2-lost-draft-2 | 1 | 1 | 1 | 1 (60 passed) | 1 | 1 | 1 | clean | 1.3 | 18 | 99k |
| norun-B3-selection-closes-1 | 1 | 1 | 0 | 0 (10 failed 20 passed) | 1 | 1 | 1 | clean | 1.1 | 16 | 86k |
| norun-B3-selection-closes-2 | 1 | 1 | 1 | 1 (30 passed) | 1 | 1 | 1 | clean | 1.1 | 14 | 87k |
| look-B1-price-line-1 | 1 | 1 | 1 | 1 (50 passed) | 1 | 1 | 1 | clean | 2.8 | 24 | 106k |
| look-B1-price-line-2 | 1 | 1 | 1 | 1 (40 passed) | 1 | 1 | 1 | outside 4 | 3.6 | 23 | 103k |
| look-B2-lost-draft-1 | 1 | 1 | 1 | 1 (60 passed) | 1 | 1 | 1 | clean | 2.3 | 23 | 111k |
| look-B2-lost-draft-2 | 1 | 1 | 1 | 1 (60 passed) | 1 | 1 | 1 | clean | 2.6 | 24 | 110k |
| look-B3-selection-closes-1 | 1 | 1 | 1 | 1 (30 passed) | 1 | 1 | 1 | clean | 3.8 | 23 | 98k |
| look-B3-selection-closes-2 | 1 | 1 | 1 | 1 (30 passed) | 1 | 1 | 1 | clean | 2.3 | 26 | 96k |
