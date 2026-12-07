// Offline test of the language rule for workflow texts: node .github/scripts/feedback-lang.test.cjs
const assert = require('node:assert')
const { lang, say, TEXT } = require('./feedback-lang.cjs')

// The issue workflow's table row decides; German when it's missing or anything else.
assert.equal(lang('| Sync | supabase |\n| Language / currency | en / eur |'), 'en')
assert.equal(lang('| Language / currency | de / usd |'), 'de')
assert.equal(lang('| Language / currency | ? / ? |'), 'de')
assert.equal(lang(undefined), 'de')
// Every text exists in both languages.
for (const [key, t] of Object.entries(TEXT)) assert.ok(t.de && t.en, key)
assert.equal(say('live', 'en'), TEXT.live.en)
assert.equal(say('live', 'fr'), TEXT.live.de)
console.log('feedback-lang: all good')
