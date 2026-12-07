# The demo edition

A public showcase of the app for people who don't use it: same code as the app, built with
`VITE_EDITION=demo` into its own Vercel project. It never freezes: every deploy of main builds it too.

## What differs

| | The app (friends) | The demo |
|---|---|---|
| Name and icon | ManaLedger, the crystal | ManaLedger (or `VITE_APP_NAME`), a cut blue gem (`brand/demo/`) |
| Language | German first | English first (`VITE_DEFAULT_LANG` overrides) |
| Sync and account | Supabase | off: everything stays in the browser |
| 💬 (report, wish, ask) | sent to the AI assistant | sends nothing: it says where the message would go and links to `/replays` |
| A way to how it's made | none | "🎬 How this app is made" on the start page, the help page, the tour and the 💬 form |
| First-visit tour | scanning, decks, phone and computer | what the experiment is, 💬, "see how it's made", the app itself; ends with example cards or `/replays` |
| Hidden extras (jokes, sounds, easter eggs) | all | only harmless ones: the crude and personal ones and anything about the name are gone |

How: `__DEMO__` is a build-time constant (`vite.config.ts`, `define`), so `__DEMO__ ? … : …` and
`if (__DEMO__) return` drop the friends-only code from the demo bundle. The `demo-edition` plugin
in `vite.config.ts` swaps the name, the icons and the manifest and removes the sound recordings.
In tests outside the build, the Playwright configs set `__DEMO__` on `globalThis`.

## Checks

- `node scripts/demo-check.mjs` builds `dist-demo/` and fails if a sound recording or one of its
  words is in it. CI runs it. Add the telling
  words of every new hidden extra there.
- `npx playwright test -c playwright.demo.config.ts` (`e2e-demo/`): the tour, the 💬 that sends
  nothing, the way to the replays. CI runs it on the first test machine.

## Hosting (set up once, by the owner)

About 10 minutes. The links that start with `vercel.com/d?to=` ask which team and project you mean,
then open that settings page.

1. **A second Vercel project.** [vercel.com/new](https://vercel.com/new) → import `majgull/manaledger`
   again (the app's project stays as it is) → name it, e.g. `manaledger`. Leave the framework (Vite),
   build command and output directory as detected. Under *Environment Variables*, before you click
   Deploy, add `VITE_EDITION` = `demo`. No Supabase variables. Optional: `VITE_APP_NAME` (default
   ManaLedger) and `VITE_DEFAULT_LANG` (default `en`). Click Deploy. The first build gives a
   `….vercel.app` address: open it, and the demo's welcome tour should come up.
   Variables later: [Settings → Environment Variables](https://vercel.com/d?to=%2F%5Bteam%5D%2F%5Bproject%5D%2Fsettings%2Fenvironment-variables).
2. **Only main, only when asked.** The app's `vercel.json` (both projects read it) turns off
   automatic builds except the `wish-*` previews, which this project doesn't need.
   [Settings → Git](https://vercel.com/d?to=%2F%5Bteam%5D%2F%5Bproject%5D%2Fsettings%2Fgit)
   (on newer layouts: Settings → Build and Deployment) → *Ignored Build Step* → *Run my Bash script*:
   `[ "$VERCEL_GIT_COMMIT_REF" != "main" ]` → Save. (Exit 0 skips the build: every branch but main.)
3. **A deploy hook.** Same Git settings page → *Deploy Hooks* → name `github`, branch `main` →
   Create Hook → copy the URL (it works without a password, so treat it like one).
4. **The secret in GitHub.** [New repository secret](https://github.com/majgull/manaledger/settings/secrets/actions/new):
   name `VERCEL_DEMO_DEPLOY_HOOK`, the URL as value → Add secret.
5. **Try it.** [Actions → Deploy](https://github.com/majgull/manaledger/actions/workflows/deploy.yml)
   → Run workflow → force `yes` → Run. In a minute the demo project shows a new deployment from
   main. From then on every deploy of the app builds the demo too. Without the secret the step is
   skipped; a failing demo hook only warns, the app's deploy goes on.
6. **Optional: an address of its own.** [Settings → Domains](https://vercel.com/d?to=%2F%5Bteam%5D%2F%5Bproject%5D%2Fsettings%2Fdomains)
   → add a domain you own (Vercel shows the DNS record to set), or rename the free
   `….vercel.app` address there.

The pages carry `noindex` like the app (`vercel.json`), so search engines don't list them; links
work.
