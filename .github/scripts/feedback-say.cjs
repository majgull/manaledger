// Say something to the user in a feedback conversation from a workflow (deploy-check.yml): posts the
// comment on the issue, puts it into the app's inbox as a reply from the AI assistant, sends the
// phone notification, and optionally marks the conversation done. Needed because comments and
// closes made with the workflow token don't start feedback-sync.yml.
const { lang, say } = require('./feedback-lang.cjs')

// text: the words, or a key of feedback-lang.cjs's texts (then in the person's app language).
module.exports = async ({ github, context, core, issue, text: words, close }) => {
  const { owner, repo } = context.repo
  const { data: is } = await github.rest.issues.get({ owner, repo, issue_number: issue })
  const l = lang(is.body)
  const text = /^[a-z]+$/.test(words) ? say(words, l) : words
  const env = process.env
  const rpc = async (fn, args) => {
    const r = await fetch(`${env.SUPABASE_URL}/rest/v1/rpc/${fn}`, {
      method: 'POST',
      headers: { apikey: env.SUPABASE_ANON_KEY, Authorization: `Bearer ${env.SUPABASE_ANON_KEY}`, 'Content-Type': 'application/json' },
      body: JSON.stringify(fn === 'push_public_key' ? {} : { secret: env.FEEDBACK_AGENT_SECRET, ...args }),
    })
    const t = await r.text()
    if (!r.ok) throw new Error(`${fn}: ${r.status} ${t}`)
    return t ? JSON.parse(t) : null
  }
  const { data: c } = await github.rest.issues.createComment({ owner, repo, issue_number: issue, body: `<!-- ai -->${text}` })
  await rpc('agent_reply', { issue, comment_id: c.id, body: text, who: 'ai' })
  if (close) {
    await github.rest.issues.update({ owner, repo, issue_number: issue, state: 'closed', state_reason: 'completed' })
    await rpc('agent_status', { issue, done: true })
  }
  // Phone notification, like feedback-sync.yml.
  try {
    const push = await import('web-push').then((m) => m.default ?? m) // ESM only since 4
    const [pub, priv] = [await rpc('push_public_key', {}), await rpc('agent_push_key', {})]
    if (!pub || !priv) return
    push.setVapidDetails('mailto:noreply@your-app.vercel.app', pub, priv)
    const payload = JSON.stringify({ title: say('ai', l), body: text.length > 120 ? text.slice(0, 117) + '…' : text, url: `/inbox/issue/${issue}`, tag: `manaledger-issue-${issue}` })
    for (const s of await rpc('agent_push_targets', { issue }))
      await push.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: 86400 }).catch(async (e) => {
        if (e.statusCode === 404 || e.statusCode === 410) await rpc('agent_push_gone', { gone: s.endpoint })
      })
  } catch (e) {
    core.warning(`notification: ${e.message}`)
  }
}
