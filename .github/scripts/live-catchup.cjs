// Which feedback conversations to tell "ist jetzt live" (is live now) after a green deploy check of
// `sha`: the one the check was started for, plus any whose pull request was merged in the last
// three days, is contained in this version and wasn't reverted, while its issue is still open.
// That covers changes whose own check couldn't run (e.g. Vercel's daily deploy limit).
module.exports = async ({ github, context, sha, feedback }) => {
  const { owner, repo } = context.repo
  const issues = new Set(Number(feedback) ? [Number(feedback)] : [])
  const since = Date.now() - 3 * 86_400_000
  const { data: prs } = await github.rest.pulls.list({ owner, repo, state: 'closed', base: 'main', sort: 'updated', direction: 'desc', per_page: 50 })
  for (const pr of prs) {
    if (!pr.merged_at || Date.parse(pr.merged_at) < since || !pr.merge_commit_sha) continue
    const n = Number(/Feedback:\s*#(\d+)/i.exec(pr.body ?? '')?.[1] ?? 0)
    if (!n || issues.has(n)) continue
    const { data: issue } = await github.rest.issues.get({ owner, repo, issue_number: n })
    if (issue.state !== 'open' || !issue.labels.some((l) => l.name === 'feedback')) continue
    const { data: cmp } = await github.rest.repos.compareCommits({ owner, repo, base: pr.merge_commit_sha, head: sha })
    if (!['ahead', 'identical'].includes(cmp.status)) continue
    if (cmp.commits.some((c) => c.commit.message.startsWith(`Revert "${pr.title}`))) continue
    issues.add(n)
  }
  return [...issues]
}
