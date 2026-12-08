// What: what a starter question of the overview does in the assistant's lane
//   (lib/assistant_starter.js).
// Type: node:test unit spec.
// Why: a click must never overwrite or send a draft the person is writing, and must start
//   a thread of its own rather than land in the thread that happens to be open.
import { test } from "node:test"
import assert from "node:assert/strict"
import { starterStep } from "assistant_starter"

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
