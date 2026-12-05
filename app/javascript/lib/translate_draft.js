// What the translate button remembers about the field it stands at
// (neo_translate_controller): the text a translation was made from, and the
// translation that was put into the field. Pure, so the three rules can be
// pinned without a browser (spec/javascript/lib/translate_draft.test.js).
//
// * A second language translates the ORIGINAL again while the field still
//   holds the last translation: "English, no, French" must not translate a
//   translation. Once the field holds anything else (the writer changed the
//   translation, or wrote something new), that is what is translated, and
//   what "restore" gives back from then on.
// * "Restore" gives back the text the translation in the field was made
//   from, never a text older than that: a field that was rewritten after a
//   translation must not get the message before it back.
// * An emptied field forgets both.
// * A click asks the AI of the organisation the form writes in, and no other
//   (sourceFor).

export function emptyDraft() {
  return { original: null, translated: null, language: null }
}

export function hasOriginal(draft) {
  return draft.original !== null
}

// The text to send for a translation of what the field holds now.
export function sourceText(draft, fieldValue) {
  if (hasOriginal(draft) && fieldValue === draft.translated) return draft.original
  return fieldValue
}

// The draft after `translation` (in `language`) was made from `sent` and put
// into the field.
export function afterTranslation(sent, translation, language) {
  return { original: sent, translated: translation, language }
}

// The draft after the field changed by the writer's hand: forgotten once the
// field is empty, kept otherwise (a changed translation still has its original).
export function afterEdit(draft, fieldValue) {
  return fieldValue.trim() === "" ? emptyDraft() : draft
}

// What a server answer means for the page. `status` and `body` as they came:
// `body` is the parsed JSON or null (the brake of the server answers plain
// text, a session that ended answers a redirect or 401 without JSON).
//   { kind: "translated", text }   the whole translation
//   { kind: "refused", message }   the server's own sentence
//   { kind: "throttled" }          too many requests in a short time
//   { kind: "failed" }             anything else
export function readAnswer(status, body) {
  if (status >= 200 && status < 300 && body && typeof body.text === "string" && body.text !== "") {
    return { kind: "translated", text: body.text }
  }
  if (body && typeof body.error === "string" && body.error !== "") return { kind: "refused", message: body.error }
  if (status === 429) return { kind: "throttled" }
  return { kind: "failed" }
}

// The language the button starts with: the one this browser chose last, if
// the list still offers it, else the page's default.
export function startLanguage(remembered, offered, fallback) {
  return offered.includes(remembered) ? remembered : fallback
}

// Whose AI a click asks: the source of the organisation the form writes in
// (Neo::Translate::SourceComponent, which names its organisation).
//   chosen         the organisation the form's choice names ("In" of the form
//                  that starts a conversation above the organisations), "" while
//                  none is chosen; undefined or null in a form of one
//                  organisation, which has no choice
//   organisations  the organisation of every source the form holds, in order
// The organisation's part of the form arrives a moment after the choice, and
// until then the form still holds the part of the organisation chosen before.
// That source is nobody's: a draft written for one organisation must not reach
// the provider of another.
//   { kind: "ready", index }  the source to ask
//   { kind: "waiting" }       the part of the chosen organisation is on its way
//   { kind: "unchosen" }      a choice, and nothing chosen
//   { kind: "missing" }       no choice and no source
export function sourceFor(chosen, organisations) {
  if (chosen === undefined || chosen === null) return organisations.length > 0 ? { kind: "ready", index: 0 } : { kind: "missing" }
  if (chosen === "") return { kind: "unchosen" }

  const index = organisations.indexOf(chosen)
  return index < 0 ? { kind: "waiting" } : { kind: "ready", index }
}
