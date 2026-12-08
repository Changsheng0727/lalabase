// What: when conversation_after_send_controller draws the line under the
//   reader's own newest message, and that it keeps a timer only while it is
//   connected.
// Type: node:test, the real controller in a vm with a fake drawAfterSend and
//   fake timers; the calls come in the order Stimulus makes them. The rule of
//   the line itself: spec/javascript/lib/conversation_after_send.test.js; the
//   page: spec/system/conversation_after_send_spec.rb.
// Why: Stimulus calls disconnect() before it disconnects the targets, so every
//   post that leaves with the conversation asked for one more drawing after
//   the controller had cleared its timer, and that drawing started a timer of
//   up to an hour on posts no longer on the page, once per conversation left.
import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { runInNewContext } from "node:vm"
import { setImmediate } from "node:timers/promises"

const source = readFileSync(new URL("../../../app/javascript/controllers/conversation_after_send_controller.js", import.meta.url), "utf8")
  .replace(/^import .*\n/gm, "")
  .replace("export default class", "class AfterSendController")

const HOUR = 60 * 60 * 1000

// `left` is what the drawing answers: the milliseconds the line still holds,
// or null when no line stands.
function fixture({ left = HOUR } = {}) {
  const live = new Set()
  let drawings = 0
  let next = 0
  const Controller = runInNewContext(`${source}\nAfterSendController`, {
    Controller: class {},
    Date,
    queueMicrotask,
    drawAfterSend: () => { drawings += 1; return left },
    setTimeout: () => { next += 1; live.add(next); return next },
    clearTimeout: (id) => { live.delete(id) }
  })
  const controller = new Controller()
  const posts = [{}, {}]
  controller.postTargets = posts

  // Stimulus: the targets first, then connect(); disconnect() first, then the targets.
  const connect = () => {
    posts.forEach((post) => controller.postTargetConnected(post))
    controller.connect?.()
  }
  const disconnect = () => {
    controller.disconnect?.()
    posts.forEach((post) => controller.postTargetDisconnected(post))
  }
  return { connect, disconnect, live, drawings: () => drawings }
}

test("draws once for the posts that arrive together and keeps one timer", async () => {
  const page = fixture()
  page.connect()
  await setImmediate()

  assert.equal(page.drawings(), 1)
  assert.equal(page.live.size, 1)
})

test("keeps no timer once the conversation leaves the page", async () => {
  const page = fixture()
  page.connect()
  await setImmediate()

  page.disconnect()
  await setImmediate()

  assert.equal(page.live.size, 0)
  assert.equal(page.drawings(), 1)
})

test("draws again when the conversation comes back from Turbo's cache", async () => {
  const page = fixture()
  page.connect()
  await setImmediate()
  page.disconnect()
  await setImmediate()

  page.connect()
  await setImmediate()

  assert.equal(page.drawings(), 2)
  assert.equal(page.live.size, 1)
})

test("keeps no timer where no line stands", async () => {
  const page = fixture({ left: null })
  page.connect()
  await setImmediate()

  assert.equal(page.live.size, 0)
})
