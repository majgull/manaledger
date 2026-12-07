// The language of a feedback conversation, for the fixed texts workflows send (notification titles,
// "ist jetzt live"): the app language the issue workflow wrote into the issue
// ("| Language / currency | en / eur |"). German unless it says English. The assistant's own replies
// follow the language the person wrote in (docs/agents/feedback-agent.md).
const TEXT = {
  ai: { de: '🤖 Antwort vom KI-Assistenten', en: '🤖 Answer from the AI assistant' },
  dev: { de: '👤 Antwort vom Entwickler', en: '👤 Answer from the developer' },
  proposal: { de: '💡 Neuer Vorschlag für dich', en: '💡 A new proposal for you' },
  live: {
    de: '✅ Die Änderung ist jetzt live. Einmal neu laden, dann hast du sie.',
    en: '✅ The change is live now. Reload the app once and you have it.',
  },
}
const lang = (issueBody) => (/\|\s*Language \/ currency\s*\|\s*en\b/i.test(issueBody ?? '') ? 'en' : 'de')
const say = (key, l) => TEXT[key][l] ?? TEXT[key].de
module.exports = { lang, say, TEXT }
