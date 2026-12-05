// What: the rules of the translate button (what is sent, what "restore" gives
//   back, what a server answer means).
// Type: node:test unit spec, no browser.
// Why: the button replaces what somebody wrote. A second language must not
//   translate a translation, "restore" must never bring back a text older than
//   the one the translation was made from, and half an answer or a sign-in page
//   must never land in the field.
import { test } from "node:test"
import assert from "node:assert/strict"
import {
  afterEdit, afterTranslation, emptyDraft, hasOriginal, readAnswer, sourceFor, sourceText, startLanguage
} from "../../../app/javascript/lib/translate_draft.js"

const german = "Die Lieferung kommt am Dienstag."
const english = "The delivery arrives on Tuesday."
const french = "La livraison arrive mardi."

test("sends what the field holds for a first translation", () => {
  const draft = emptyDraft()

  assert.equal(hasOriginal(draft), false)
  assert.equal(sourceText(draft, german), german)
})

test("translates the original again for a second language", () => {
  const draft = afterTranslation(german, english, "en")

  assert.equal(sourceText(draft, english), german)
  assert.deepEqual(afterTranslation(sourceText(draft, english), french, "fr"),
                   { original: german, translated: french, language: "fr" })
})

test("translates a changed translation as it stands, and restores to that", () => {
  const draft = afterTranslation(german, english, "en")
  const changed = `${english} Thanks.`

  assert.equal(sourceText(draft, changed), changed)
  assert.equal(afterTranslation(sourceText(draft, changed), french, "fr").original, changed)
})

test("never restores a text older than the one the translation was made from", () => {
  const first = afterTranslation(german, english, "en")
  const rewritten = "Ein ganz anderer Text."
  const second = afterTranslation(sourceText(first, rewritten), "A completely different text.", "en")

  assert.equal(second.original, rewritten)
})

test("keeps the original while the translation is only changed, and forgets it once the field is empty", () => {
  const draft = afterTranslation(german, english, "en")

  assert.equal(afterEdit(draft, `${english} Thanks.`), draft)
  assert.deepEqual(afterEdit(draft, "  \n"), emptyDraft())
})

test("takes a whole translation from a 2xx answer", () => {
  assert.deepEqual(readAnswer(200, { text: english }), { kind: "translated", text: english })
})

test("takes the server's sentence from a refusal, whatever the status", () => {
  for (const status of [403, 422, 429, 503]) {
    assert.deepEqual(readAnswer(status, { error: "Nein.", code: "x" }), { kind: "refused", message: "Nein." })
  }
})

test("tells the brake's plain 429 from a failure", () => {
  assert.deepEqual(readAnswer(429, null), { kind: "throttled" })
  assert.deepEqual(readAnswer(500, null), { kind: "failed" })
})

test("never takes a translation from anything but a 2xx answer with a text", () => {
  assert.deepEqual(readAnswer(200, null), { kind: "failed" })
  assert.deepEqual(readAnswer(200, { text: "" }), { kind: "failed" })
  assert.deepEqual(readAnswer(200, { text: 5 }), { kind: "failed" })
  assert.deepEqual(readAnswer(0, null), { kind: "failed" })
  assert.deepEqual(readAnswer(401, { text: english }), { kind: "failed" })
})

test("starts with the language chosen last, if it is still offered", () => {
  assert.equal(startLanguage("fr", ["en", "de", "fr"], "en"), "fr")
  assert.equal(startLanguage("tlh", ["en", "de", "fr"], "en"), "en")
  assert.equal(startLanguage(null, ["en", "de", "fr"], "de"), "de")
})

// Whose AI a click asks. In the form that starts a conversation above the
// organisations "In" is a choice, and the organisation's part of the form (with
// the source) arrives a moment after the choice. Until 2026-12-05 the button
// took whatever source stood in the form: after a change from one organisation
// to another, the draft went to the provider of the one chosen BEFORE, for as
// long as the new part was on its way.
test("asks the source of the organisation that is chosen, never another one", () => {
  assert.deepEqual(sourceFor("south", ["south"]), { kind: "ready", index: 0 })
  assert.deepEqual(sourceFor("south", ["north", "south"]), { kind: "ready", index: 1 })
  assert.deepEqual(sourceFor("south", ["north"]), { kind: "waiting" }, "the part of the organisation chosen before")
  assert.deepEqual(sourceFor("south", []), { kind: "waiting" }, "its part has not arrived")
})

test("asks nobody while no organisation is chosen, whatever source still stands in the form", () => {
  assert.deepEqual(sourceFor("", ["north"]), { kind: "unchosen" })
  assert.deepEqual(sourceFor("", []), { kind: "unchosen" })
})

test("takes the one source of a form that has no choice", () => {
  assert.deepEqual(sourceFor(undefined, ["north"]), { kind: "ready", index: 0 })
  assert.deepEqual(sourceFor(null, ["north"]), { kind: "ready", index: 0 })
  assert.deepEqual(sourceFor(undefined, []), { kind: "missing" })
})
