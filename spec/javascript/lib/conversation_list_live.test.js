// What: the pure rules of the open list of the conversations
//   (lib/conversation_list_live.js): when it asks the server for its rows
//   again, when it does not, which answer it draws and how long it waits after
//   a failure.
// Type: node:test unit spec on plain objects, no page.
// Why: the list asks by itself, without anybody sitting there. A rule that
//   asks too often spends the person's request budget and, asked after a
//   session ended, would never stop; one that asks too seldom leaves a new
//   message out of the list although the count beside it already says so.
import { test } from "node:test"
import assert from "node:assert/strict"
import {
  FIRST_RETRY_MS, LAST_RETRY_MS, asking, current, due, heard, lookedAt, settled, verdict, watch, written, wrote
} from "../../../app/javascript/lib/conversation_list_live.js"

const quiet = { visible: true, busy: false, waiting: false }
const html = (status, extra = {}) => ({ type: "basic", status, contentType: "text/html; charset=utf-8", ...extra })

test("a list that was just drawn asks nothing", () => {
  assert.equal(due(watch(2), quiet), false)
})

test("it asks when the number of unread conversations changed", () => {
  const up = heard(watch(0), 1)
  const down = heard(watch(3), 2)

  assert.equal(due(up, quiet), true)
  assert.equal(up.known, 1)
  assert.equal(due(down, quiet), true)
})

// The event carries both numbers of the navigation. A notification about a
// ticket changes `count` and leaves `messages` as it was.
test("it asks nothing when only the notifications changed", () => {
  const state = watch(2)

  assert.equal(heard(state, 2), state)
  assert.equal(due(heard(state, 2), quiet), false)
})

test("the same number said twice asks once", () => {
  let state = heard(watch(0), 1)
  state = settled(asking(state), "drawn")

  assert.equal(due(heard(state, 1), quiet), false)
})

test("an event without a number of messages asks nothing", () => {
  const state = watch(1)

  for (const number of [undefined, null, Number.NaN, "2"]) assert.equal(heard(state, number), state)
})

test("a list that was not told its number takes the first one it hears as news", () => {
  assert.equal(due(heard(watch(null), 0), quiet), true)
  assert.equal(due(heard(watch(Number.NaN), 0), quiet), true)
})

test("a hidden tab asks nothing, and once when it is shown again", () => {
  let state = heard(watch(0), 1)
  state = heard(state, 2)
  assert.equal(due(state, { ...quiet, visible: false }), false)

  state = lookedAt(state)
  assert.equal(due(state, quiet), true)

  state = settled(asking(state), "drawn")
  assert.equal(due(state, quiet), false)
})

// A signal can be lost on its way (a socket that was down while the tab slept).
test("a tab looked at again asks once, whatever it heard", () => {
  const state = lookedAt(watch(0))

  assert.equal(due(state, quiet), true)
  assert.equal(due(settled(asking(state), "drawn"), quiet), false)
})

// The reader answers in the lane beside the list. Their own message is unread
// for nobody on this page, so no count changes and nothing else would ask:
// the row would keep its place and its last line until somebody else writes.
test("the reader's own reply asks once, though no number changed", () => {
  const state = wrote(watch(2))

  assert.equal(due(state, quiet), true)
  assert.equal(state.known, 2, "the number the list knows is still the one it heard")
  assert.equal(due(asking(state), quiet), false, "once")
  assert.equal(due(state, { ...quiet, visible: false }), false, "and not from a tab nobody looks at")
})

// Which form of the page is news to the list once it ended. A reply names its
// post in the answer. The form that starts a conversation in the lane of the
// list above the organisations stays in that lane, so the list beside it
// learns of the new conversation only by asking; the form says what it is.
test("a form the server took is news when it wrote a reply or started a conversation", () => {
  assert.equal(written({ success: true, sent: true, start: false }), true, "a reply")
  assert.equal(written({ success: true, sent: false, start: true }), true, "a start in the lane")
})

test("a refused form and any other form of the page are no news", () => {
  assert.equal(written({ success: false, sent: true, start: false }), false)
  assert.equal(written({ success: false, sent: false, start: true }), false, "the refused form is drawn again in the lane")
  assert.equal(written({ success: true, sent: false, start: false }), false, "another form of the page")
  assert.equal(written({}), false)
})

test("a reply the server took asks again after a refusal: the session is alive", () => {
  const refused = settled(asking(heard(watch(0), 1)), "refused")
  assert.equal(due(lookedAt(refused), quiet), false)

  const state = wrote(refused)
  assert.equal(state.refused, false)
  assert.equal(due(state, quiet), true)
})

test("a reply leaves a pause that grew as it is", () => {
  const failed = settled(asking(heard(watch(0), 1)), "again")
  assert.equal(failed.pause, FIRST_RETRY_MS * 2)

  assert.equal(wrote(failed).pause, failed.pause)
})

test("a reply asks nothing on a page that is over", () => {
  const over = settled(asking(heard(watch(0), 1)), "gone")

  assert.equal(due(wrote(over), quiet), false)
})

test("one request at a time: nothing is asked while one is under way or a pause runs", () => {
  const state = heard(watch(0), 1)

  assert.equal(due(state, { ...quiet, busy: true }), false)
  assert.equal(due(state, { ...quiet, waiting: true }), false)
})

test("a signal that arrives while a request is under way asks once more after it", () => {
  let state = asking(heard(watch(0), 1))
  assert.equal(due(state, { ...quiet, busy: true }), false)

  state = heard(state, 2)
  state = settled(state, "drawn")

  assert.equal(due(state, quiet), true)
  assert.equal(due(settled(asking(state), "drawn"), quiet), false)
})

test("an answer is read by what it is", () => {
  assert.equal(verdict(html(200)), "draw")
  assert.equal(verdict({ type: "opaqueredirect", status: 0, contentType: null }), "leave")
  assert.equal(verdict(html(404)), "gone")
  assert.equal(verdict(html(401)), "refused")
  assert.equal(verdict(html(403)), "refused")
  assert.equal(verdict(html(422)), "refused")
  for (const status of [408, 429, 500, 502, 503, 504]) assert.equal(verdict(html(status)), "again", String(status))
})

// A followed redirect to a sign-in page would be a 200 of markup too: the
// script follows none, and it draws nothing that is not markup either.
test("an answer that is no markup is not drawn", () => {
  assert.equal(verdict(html(200, { contentType: "text/vnd.turbo-stream.html" })), "refused")
  assert.equal(verdict(html(200, { contentType: "application/json" })), "refused")
  assert.equal(verdict(html(200, { contentType: null })), "refused")
})

test("a stale answer is dropped: another list, another request, a page that left", () => {
  const list = { name: "list" }
  const request = { list }
  const page = { underWay: request, listening: true, list }

  assert.equal(current(request, page), true)
  assert.equal(current(request, { ...page, list: { name: "the next page of the list" } }), false)
  assert.equal(current(request, { ...page, list: null }), false)
  assert.equal(current(request, { ...page, underWay: { list } }), false)
  assert.equal(current(request, { ...page, underWay: null }), false)
  assert.equal(current(request, { ...page, listening: false }), false)
})

test("a dropped answer is asked for again from the list the page holds now", () => {
  const state = settled(asking(heard(watch(0), 1)), "dropped")

  assert.equal(due(state, quiet), true)
})

// A session that ended answers 401. Asked again on every look at the tab, a
// person switching tabs would ask for the same 401 again and again.
test("after a 401 it stops: no look at the tab asks, the next signal does", () => {
  let state = settled(asking(heard(watch(0), 1)), verdict(html(401)))
  assert.equal(due(state, quiet), false)

  state = lookedAt(state)
  assert.equal(due(state, quiet), false)
  assert.equal(due(heard(state, 1), quiet), false, "the number it already knows is no signal")

  state = heard(state, 2)
  assert.equal(due(state, quiet), true)
  assert.equal(due(lookedAt(settled(asking(state), "drawn")), quiet), true, "an answer that was drawn ends the refusal")
})

test("a refusal drops the signal that came while the request was under way", () => {
  let state = asking(heard(watch(0), 1))
  state = heard(state, 2)
  state = settled(state, "refused")

  assert.equal(due(state, quiet), false)
})

test("after a 404 or a redirect it is over: nothing asks again", () => {
  for (const outcome of ["gone", "leave"]) {
    let state = settled(asking(heard(watch(0), 1)), outcome)
    state = lookedAt(heard(state, 5))

    assert.equal(due(state, quiet), false, outcome)
  }
})

test("a failure is asked again, after a pause that grows and ends at its ceiling", () => {
  let state = heard(watch(0), 1)
  const pauses = []
  for (let round = 0; round < 7; round++) {
    pauses.push(state.pause)
    state = settled(asking(state), "again")
    assert.equal(due(state, { ...quiet, waiting: true }), false)
    assert.equal(due(state, quiet), true, "asked again once the pause is over")
  }

  assert.deepEqual(pauses, [1000, 2000, 4000, 8000, 16_000, 30_000, 30_000])
  assert.equal(pauses[0], FIRST_RETRY_MS)
  assert.equal(pauses.at(-1), LAST_RETRY_MS)
})

test("an answer that was drawn starts the pause short again", () => {
  let state = heard(watch(0), 1)
  state = settled(asking(state), "again")
  state = settled(asking(state), "again")
  assert.equal(state.pause, 4000)

  state = settled(asking(state), "drawn")

  assert.equal(state.pause, FIRST_RETRY_MS)
  assert.equal(due(state, quiet), false)
})

// An error of the page's own code (drawing an answer): asked again, it would
// fail the same way for as long as the page is open.
test("an error of the page's own code is not asked again, and the next signal asks", () => {
  let state = settled(asking(heard(watch(0), 1)), "broken")
  assert.equal(due(state, quiet), false)
  assert.equal(state.pause, FIRST_RETRY_MS)

  state = heard(state, 2)
  assert.equal(due(state, quiet), true)
})

test("the rules change no state they were handed", () => {
  const state = Object.freeze(watch(0))

  assert.doesNotThrow(() => {
    heard(state, 1)
    lookedAt(state)
    wrote(state)
    asking(state)
    for (const outcome of ["drawn", "dropped", "refused", "gone", "leave", "again", "broken"]) settled(state, outcome)
  })
  assert.equal(state.known, 0)
})

test("an outcome nobody named is an error, not a silent stop", () => {
  assert.throws(() => settled(watch(0), "something else"), /something else/)
})
