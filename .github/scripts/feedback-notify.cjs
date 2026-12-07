// Phone notification for a feedback conversation from a workflow (the same as feedback-sync.yml sends
// for replies). Needs web-push installed (npm i --no-save web-push@4.0.0) and the database secrets.
module.exports = async ({ core, issue, title, text }) => {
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
  try {
    const push = await import('web-push').then((m) => m.default ?? m) // ESM only since 4
    const [pub, priv] = [await rpc('push_public_key', {}), await rpc('agent_push_key', {})]
    if (!pub || !priv) return
    push.setVapidDetails('mailto:noreply@your-app.vercel.app', pub, priv)
    const plain = text.replace(/\[\[(share|image|sketch|choices?|teilen|bild|lang):[^\]]*\]\]/gi, '').replace(/[*_`>#|]/g, '').replace(/\s+/g, ' ').trim()
    const payload = JSON.stringify({ title, body: plain.length > 120 ? plain.slice(0, 117) + '…' : plain, url: `/inbox/issue/${issue}`, tag: `manaledger-issue-${issue}` })
    let sent = 0
    for (const s of await rpc('agent_push_targets', { issue }))
      await push
        .sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: 86400 })
        .then(() => sent++)
        .catch(async (e) => {
          if (e.statusCode === 404 || e.statusCode === 410) await rpc('agent_push_gone', { gone: s.endpoint })
        })
    core.info(`notification sent to ${sent} device(s)`)
  } catch (e) {
    core.warning(`notification: ${e.message}`)
  }
}
