// What: what a starter question of the overview does in the assistant's lane
//   (lib/assistant_starter.js).
// Type: node:test unit spec.
// Why: a click must never overwrite or send a draft the person is writing, and must start
//   a thread of its own rather than land in the thread that happens to be open.
import { test } from "node:test"
import assert from "node:assert/strict"
import { starterStep, StarterLoad } from "assistant_starter"

test("an empty lane that shows the form of a new thread takes the question at once", () => {
  assert.equal(starterStep({ composerIsNewChat: true }), "send")
})

test("a lane that shows another thread, or nothing yet, loads a new thread first", () => {
  assert.equal(starterStep({ composerIsNewChat: false }), "new_thread")
  assert.equal(starterStep({}), "new_thread")
})

test("text in the field is a draft: the click only opens the lane", () => {
  assert.equal(starterStep({ fieldText: "Halb geschrieben", composerIsNewChat: true }), "open")
  assert.equal(starterStep({ fieldText: "Halb geschrieben" }), "open")
})

test("whitespace alone is no draft", () => {
  assert.equal(starterStep({ fieldText: "  \n ", composerIsNewChat: true }), "send")
})

test("a reference added to the coming message is a draft as well", () => {
  assert.equal(starterStep({ referenceCount: 1, composerIsNewChat: true }), "open")
})

test("a message on its way is never joined by a second one", () => {
  assert.equal(starterStep({ submitting: true, composerIsNewChat: true }), "open")
})

// The question of a "new_thread" step waits for ONE load of the lane, the one the click started.
const NEW_THREAD = "http://example.com/org/1/assistant_panel?new=1"
const OTHER_THREAD = "http://example.com/org/1/assistant_panel?chat_id=7"

function armed(question = "Womit anfangen?") {
  const load = new StarterLoad()
  return { load, url: load.arm(question, NEW_THREAD) }
}

test("only the requested render delivers the question, once", () => {
  const { load, url } = armed()
  load.started(url)

  assert.equal(load.rendered(OTHER_THREAD), null)
  assert.equal(load.rendered(url), "Womit anfangen?")
  assert.equal(load.rendered(url), null)
})

test("a failed request cannot send on a later navigation", () => {
  const { load, url } = armed()
  load.started(url)
  load.failed(url)
  load.started(NEW_THREAD)

  assert.equal(load.pending, false)
  assert.equal(load.rendered(NEW_THREAD), null)
})

// A page visit moves the lane: Turbo cancels the frame's request and asks its src again.
test("the same request started again is still the click's load", () => {
  const { load, url } = armed()
  load.started(url)
  load.started(url)

  assert.equal(load.pending, true)
  assert.equal(load.rendered(url), "Womit anfangen?")
})

test("a load of another address after the starter's request began cancels it", () => {
  const { load, url } = armed()
  load.started(url)
  load.started(NEW_THREAD)

  assert.equal(load.pending, false)
  assert.equal(load.rendered(url), null)
})

test("another navigation before the starter request cancels it", () => {
  const { load, url } = armed()
  load.started(OTHER_THREAD)
  assert.equal(load.pending, false)
  assert.equal(load.rendered(url), null)
})

test("a render without the request starting cannot send the question", () => {
  const { load, url } = armed()
  assert.equal(load.rendered(url), null)
  assert.equal(load.pending, false)
})

test("an earlier starter's render or error cannot consume its replacement", () => {
  const { load, url: first } = armed("Erste Frage")
  load.started(first)
  const second = load.arm("Zweite Frage", NEW_THREAD)
  load.started(second)

  load.failed(first)
  assert.equal(load.rendered(first), null)
  assert.equal(load.rendered(second), "Zweite Frage")
})

test("the render stays identifiable when pagination adds a parameter", () => {
  const { load, url } = armed()
  const responseUrl = new URL(url)
  responseUrl.searchParams.set("items", "20")
  load.started(url)
  assert.equal(load.rendered(responseUrl), "Womit anfangen?")
})
