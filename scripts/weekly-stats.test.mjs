// Offline test of the weekly numbers' helpers: node scripts/weekly-stats.test.mjs
import assert from 'node:assert'
import { duration, firstAnswer, jobMinutes, kindOf, liveAt, onHomeRunner, quantile } from './weekly-stats.mjs'

// The first reply in the app: an AI reply, or the question lane's note; not internal notes or status.
const c = (at, body) => ({ created_at: at, body })
assert.equal(firstAnswer([c('t1', '<!-- internal -->\nBuilt a first part'), c('t2', '<!-- internal status unreachable -->\nx'), c('t3', '<!-- ai -->\nHallo')]), 't3')
assert.equal(firstAnswer([c('t1', '<!-- internal -->\nAnswered in the app by the question lane (closed).')]), 't1')
assert.equal(firstAnswer([c('t1', 'a person wrote')]), null)
// "Is live" in both languages (deploy-check.yml through feedback-lang.cjs).
assert.equal(liveAt([c('t1', '<!-- ai -->✅ Die Änderung ist jetzt live. Einmal neu laden, dann hast du sie.')]), 't1')
assert.equal(liveAt([c('t2', '<!-- ai -->✅ The change is live now. Reload the app once and you have it.')]), 't2')
assert.equal(liveAt([c('t3', '<!-- ai -->Danke!')]), null)

assert.equal(quantile([5, 1, 3], 0.5), 3)
assert.equal(quantile([1, 2, 3, 4, 5, 6, 7, 8, 9, 10], 0.9), 10)
assert.equal(quantile([], 0.5), null)
assert.deepEqual([duration(45_000), duration(12 * 60_000), duration(3.5 * 3_600_000), duration(2.1 * 86_400_000), duration(null)], ['45 s', '12 min', '3.5 h', '2.1 d', '–'])

assert.equal(kindOf([{ name: 'feedback' }, { name: 'question' }]), 'question')
assert.equal(kindOf(['report', 'owner']), null)
// GitHub bills each job rounded up to a whole minute; the home runners ("home-…") are free.
assert.equal(jobMinutes({ started_at: '2026-11-02T10:00:00Z', completed_at: '2026-11-02T10:00:05Z' }), 1)
assert.equal(jobMinutes({ started_at: '2026-11-02T10:00:00Z', completed_at: '2026-11-02T10:06:01Z' }), 7)
assert.equal(jobMinutes({ started_at: null, completed_at: null }), 0)
assert.equal(onHomeRunner({ runner_name: 'home-7ikSxBPJkBHWP' }), true)
assert.equal(onHomeRunner({ runner_name: 'GitHub Actions 12' }), false)

console.log('weekly-stats: all good')
