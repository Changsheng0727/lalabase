// What: which post of an open conversation shows the line after sending
//   ("Wer bis 11:34 nicht liest, ...") and how long it holds
//   (lib/conversation_after_send.js).
// Type: node:test unit spec, with plain objects for the posts.
// Why: the line promises something about the reader's newest message only. It
//   must go with the next message of anybody and once its hour is over, and it
//   must not stand under an older message of the reader's after a reply of
//   somebody else. The timer that takes it away must not fire at once for a
//   moment a browser cannot wait for (a clock far behind the server's).
import { test } from "node:test"
import assert from "node:assert/strict"
import { drawAfterSend, MAX_TIMER_MS, speakingIndex, timerDelay } from "conversation_after_send"

const NOW = Date.parse("2026-12-08T10:34:00Z")
const LATER = "2026-12-08T11:34:00Z"
const PAST = "2026-12-08T10:33:59Z"

function post({ kind = "message", own = false, deadline = LATER, text = "Wer bis 11:34 nicht liest" } = {}) {
  const line = own ? { dataset: { deadline, text }, textContent: "" } : null
  return {
    dataset: { conversationPost: kind, ...(own ? { conversationPostOwn: "true" } : {}) },
    line,
    querySelector: (selector) => (selector === "[data-conversation-after-send]" ? line : null)
  }
}

const lines = (posts) => posts.map((item) => item.line?.textContent ?? null)

test("the reader's own newest message speaks while its hour is not over", () => {
  assert.equal(speakingIndex([{ kind: "message", own: false, deadline: NaN },
                              { kind: "message", own: true, deadline: NOW + 1 }], NOW), 1)
})

test("a message of somebody else after it takes the line away", () => {
  assert.equal(speakingIndex([{ kind: "message", own: true, deadline: NOW + 1000 },
                              { kind: "message", own: false, deadline: NaN }], NOW), -1)
})

test("the reader's next message takes it from the one before", () => {
  assert.equal(speakingIndex([{ kind: "message", own: true, deadline: NOW + 1000 },
                              { kind: "message", own: true, deadline: NOW + 2000 }], NOW), 1)
})

test("a system entry is no message and leaves the line where it is", () => {
  assert.equal(speakingIndex([{ kind: "message", own: true, deadline: NOW + 1000 },
                              { kind: "system", own: false, deadline: NaN }], NOW), 0)
})

test("the line goes at its moment, and a message without a moment never speaks", () => {
  assert.equal(speakingIndex([{ kind: "message", own: true, deadline: NOW }], NOW), -1)
  assert.equal(speakingIndex([{ kind: "message", own: true, deadline: NaN }], NOW), -1)
  assert.equal(speakingIndex([], NOW), -1)
})

test("draws the words into the newest own message and answers how long they hold and which line speaks", () => {
  const posts = [post({ own: true }), post(), post({ own: true })]
  posts[0].line.textContent = "an older line"

  assert.deepEqual(drawAfterSend(posts, NOW), { left: 60 * 60 * 1000, line: posts[2].line })
  assert.deepEqual(lines(posts), ["", null, "Wer bis 11:34 nicht liest"])
})

test("empties every line once somebody else wrote, and names no time to wait and no line", () => {
  const posts = [post({ own: true }), post()]
  posts[0].line.textContent = "Wer bis 11:34 nicht liest"

  assert.deepEqual(drawAfterSend(posts, NOW), { left: null, line: null })
  assert.deepEqual(lines(posts), ["", null])
})

test("empties the line of a message whose hour is over", () => {
  const posts = [post({ own: true, deadline: PAST })]
  posts[0].line.textContent = "Wer bis 10:33 nicht liest"

  assert.deepEqual(drawAfterSend(posts, NOW), { left: null, line: null })
  assert.deepEqual(lines(posts), [""])
})

test("waits no longer than a browser keeps a timer, and never less than nothing", () => {
  assert.equal(timerDelay(60 * 60 * 1000), 60 * 60 * 1000)
  assert.equal(timerDelay(40 * 24 * 60 * 60 * 1000), MAX_TIMER_MS)
  assert.equal(MAX_TIMER_MS, 2 ** 31 - 1)
  assert.equal(timerDelay(-5), 0)
})
