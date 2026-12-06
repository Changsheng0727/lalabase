// What the page does with the translation of a message somebody else wrote
// (conversation_translate_controller). Pure, so the rules can be pinned without
// a browser (spec/javascript/lib/message_translation.test.js).
//
// * A translation is TEXT, written by a model: it reaches the page as text and
//   becomes paragraphs and line breaks here, never markup. The cut is the one
//   the server makes of a message that was typed (Posts::PlainTextBody): blank
//   lines separate paragraphs, a single break is a line of its paragraph, blank
//   lines at the edges are dropped.
// * A click on the link at a message shows the translation or the original
//   again. The server is asked only while the page holds no translation of
//   that message: a kept one came with the page, and one that was fetched is
//   remembered for as long as the page lives.

// The paragraphs of a text, each as its lines: [["a", "b"], ["c"]].
export function paragraphsOf(text) {
  return String(text ?? "")
    .replace(/\r\n?/g, "\n")
    .split(/\n(?:[ \t]*\n)+/)
    .map((paragraph) => paragraph.replace(/^(?:[ \t]*\n)+|(?:\n[ \t]*)+$/g, ""))
    .filter((paragraph) => paragraph.trim() !== "")
    .map((paragraph) => paragraph.split("\n"))
}

// What a click does, from what the page knows about the message:
//   showing  the translation is what stands there now
//   held     the translation the page holds ("" or undefined for none)
//   busy     an answer for this message is on its way
//   "wait"      nothing: the answer decides
//   "original"  show the original again
//   "show"      show the translation the page holds
//   "ask"       ask the server for it
export function nextStep({ showing, held, busy }) {
  if (busy) return "wait"
  if (showing) return "original"
  return held ? "show" : "ask"
}
