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
  load.arm(question, NEW_THREAD)
  return load
}

test("the load the click started hands over its question, once", () => {
  const load = armed()
  load.started(new URL(NEW_THREAD))

  assert.equal(load.loaded(), "Womit anfangen?")
  assert.equal(load.loaded(), null)
  assert.equal(load.pending, false)
})

test("a load that failed forgets the question, and a later load of the same address sends nothing", () => {
  const load = armed()
  load.started(NEW_THREAD)
  load.forget()

  // "Neuer Chat" asks for the very address the click asked for.
  load.started(NEW_THREAD)
  assert.equal(load.loaded(), null)
})

test("a second load before the first one ended takes the question away", () => {
  const load = armed()
  load.started(NEW_THREAD)
  load.started(NEW_THREAD)

  assert.equal(load.pending, false)
  assert.equal(load.loaded(), null)
})

test("a load of another address is not the one the click started", () => {
  const load = armed()
  load.started(OTHER_THREAD)

  assert.equal(load.pending, false)
  assert.equal(load.loaded(), null)
})

test("a frame that loads without the request starting is not the click's load", () => {
  const load = armed()

  assert.equal(load.loaded(), null)
  assert.equal(load.pending, false)
})

test("a second click replaces the question the first one left waiting", () => {
  const load = armed("Erste Frage")
  load.arm("Zweite Frage", NEW_THREAD)
  load.started(NEW_THREAD)

  assert.equal(load.loaded(), "Zweite Frage")
})

test("the order of the parameters does not make another load", () => {
  const load = new StarterLoad()
  load.arm("Frage", "http://example.com/org/1/assistant_panel?a=1&new=1")
  load.started("http://example.com/org/1/assistant_panel?new=1&a=1")

  assert.equal(load.loaded(), "Frage")
})
