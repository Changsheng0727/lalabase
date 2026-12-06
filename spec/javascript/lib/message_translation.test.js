import { test } from "node:test"
import assert from "node:assert/strict"
import { nextStep, paragraphsOf } from "message_translation"

// What the page does with the translation of a message somebody else wrote
// (conversation_translate_controller): how the text of a translation becomes
// paragraphs, and what a click on the link does. The cut of the paragraphs is
// the server's for a typed message (Posts::PlainTextBody): its spec holds the
// same cases.

test("a text without a break is one paragraph of one line", () => {
  assert.deepEqual(paragraphsOf("Guten Morgen"), [["Guten Morgen"]])
})

test("a blank line separates paragraphs, a single break is a line of its paragraph", () => {
  assert.deepEqual(paragraphsOf("Hallo zusammen,\n\ndie Lieferung kommt\nam Dienstag."),
                   [["Hallo zusammen,"], ["die Lieferung kommt", "am Dienstag."]])
})

test("several blank lines, and blank lines of spaces and tabs, separate once", () => {
  assert.deepEqual(paragraphsOf("eins\n\n\n\nzwei\n \t\n\ndrei"), [["eins"], ["zwei"], ["drei"]])
})

test("blank lines at the edges are dropped", () => {
  assert.deepEqual(paragraphsOf("\n\n  \neins\nzwei\n\n \n"), [["eins", "zwei"]])
})

test("Windows and old Mac breaks are breaks", () => {
  assert.deepEqual(paragraphsOf("eins\r\nzwei\r\n\r\ndrei\rvier"), [["eins", "zwei"], ["drei", "vier"]])
})

test("spaces inside a line stay as they are", () => {
  assert.deepEqual(paragraphsOf("  eins  zwei  "), [["  eins  zwei  "]])
})

test("markup in a translation is text: nothing is cut, nothing is read as a tag", () => {
  const text = '<img src=x onerror="alert(1)">\n\n<script>alert(2)</script> & <b>fett</b>'
  assert.deepEqual(paragraphsOf(text), [['<img src=x onerror="alert(1)">'], ["<script>alert(2)</script> & <b>fett</b>"]])
})

test("nothing gives no paragraph", () => {
  for (const nothing of ["", "   ", "\n\n", null, undefined]) assert.deepEqual(paragraphsOf(nothing), [])
})

test("a click asks the server only while the page holds no translation", () => {
  assert.equal(nextStep({ showing: false, held: "", busy: false }), "ask")
  assert.equal(nextStep({ showing: false, held: undefined, busy: false }), "ask")
  assert.equal(nextStep({ showing: false, held: "Guten Morgen", busy: false }), "show")
})

test("a click on a shown translation gives the original back", () => {
  assert.equal(nextStep({ showing: true, held: "Guten Morgen", busy: false }), "original")
})

test("a click while the answer is on its way does nothing, whatever else is true", () => {
  assert.equal(nextStep({ showing: false, held: "", busy: true }), "wait")
  assert.equal(nextStep({ showing: true, held: "Guten Morgen", busy: true }), "wait")
})
