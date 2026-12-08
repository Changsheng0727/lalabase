// What: when conversation_after_send_controller draws the line under the
//   reader's own newest message, that it keeps a timer only while it is
//   connected, never one longer than a browser keeps, and what it says to a
//   screen reader through the conversation's live region (its announcer).
// Type: node:test, the real controller in a vm with a fake drawAfterSend, the
//   real timerDelay and fake timers; the calls come in the order Stimulus makes
//   them. The rule of the line itself:
//   spec/javascript/lib/conversation_after_send.test.js; the page:
//   spec/system/conversation_after_send_spec.rb.
// Why: Stimulus calls disconnect() before it disconnects the targets, so every
//   post that leaves with the conversation asked for one more drawing after
//   the controller had cleared its timer, and that drawing started a timer of
//   up to an hour on posts no longer on the page, once per conversation left.
//   A delay above 2^31-1 ms runs at once, so a clock far behind the server's
//   redrew without end. And the line arrives inside a post, already full,
//   which a screen reader does not read out: the announcer, which stands on
//   the page from the start, says it.
import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { runInNewContext } from "node:vm"
import { setImmediate } from "node:timers/promises"
import { MAX_TIMER_MS, timerDelay } from "conversation_after_send"

const source = readFileSync(new URL("../../../app/javascript/controllers/conversation_after_send_controller.js", import.meta.url), "utf8")
  .replace(/^import .*\n/gm, "")
  .replace("export default class", "class AfterSendController")

const HOUR = 60 * 60 * 1000

// A line that speaks, known by its moment.
const line = (deadline, text = `Wer bis ${deadline} nicht liest`) => ({ dataset: { deadline, text } })

// `answer` is what the drawing answers, { left, line }: the milliseconds the
// line still holds and the line that speaks, both null when none speaks. It
// can be changed between drawings (`page.answer = ...`).
function fixture({ answer = { left: HOUR, line: line("11:34") }, announcer = true } = {}) {
  const live = new Set()
  const delays = []
  let drawings = 0
  let next = 0
  const page = { answer }
  const Controller = runInNewContext(`${source}\nAfterSendController`, {
    Controller: class {},
    Date,
    queueMicrotask,
    timerDelay,
    drawAfterSend: () => { drawings += 1; return page.answer },
    setTimeout: (_callback, delay) => { next += 1; live.add(next); delays.push(delay); return next },
    clearTimeout: (id) => { live.delete(id) }
  })
  const controller = new Controller()
  const posts = [{}, {}]
  controller.postTargets = posts
  const region = { textContent: "" }
  controller.hasAnnouncerTarget = announcer
  if (announcer) controller.announcerTarget = region

  // Stimulus: the targets first, then connect(); disconnect() first, then the targets.
  const connect = () => {
    posts.forEach((post) => controller.postTargetConnected(post))
    controller.connect?.()
  }
  const disconnect = () => {
    controller.disconnect?.()
    posts.forEach((post) => controller.postTargetDisconnected(post))
  }
  const draw = async () => {
    controller.postTargetConnected({})
    await setImmediate()
  }
  return Object.assign(page, { connect, disconnect, draw, live, delays, region, drawings: () => drawings })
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
  const page = fixture({ answer: { left: null, line: null } })
  page.connect()
  await setImmediate()

  assert.equal(page.live.size, 0)
})

test("waits no longer than a browser keeps a timer when the clock stands far behind", async () => {
  const page = fixture({ answer: { left: 40 * 24 * HOUR, line: line("11:34") } })
  page.connect()
  await setImmediate()

  assert.deepEqual(page.delays, [MAX_TIMER_MS])
})

test("says nothing for the line the page opens with, and says the line of a new own message", async () => {
  const page = fixture()
  page.connect()
  await setImmediate()
  assert.equal(page.region.textContent, "")

  page.answer = { left: HOUR, line: line("11:40") }
  await page.draw()

  assert.equal(page.region.textContent, "Wer bis 11:40 nicht liest")
})

test("says a line once, though an answer draws its post again", async () => {
  const page = fixture({ answer: { left: null, line: null } })
  page.connect()
  await setImmediate()
  page.answer = { left: HOUR, line: line("11:40") }
  await page.draw()
  page.region.textContent = "read out"

  page.answer = { left: HOUR - 5, line: line("11:40") }
  await page.draw()

  assert.equal(page.region.textContent, "read out")
})

test("goes quiet once no line speaks, and says nothing again when the page comes back from the cache", async () => {
  const page = fixture({ answer: { left: null, line: null } })
  page.connect()
  await setImmediate()
  page.answer = { left: HOUR, line: line("11:40") }
  await page.draw()

  page.answer = { left: null, line: null }
  await page.draw()
  assert.equal(page.region.textContent, "")

  page.disconnect()
  await setImmediate()
  page.region.textContent = "Wer bis 11:40 nicht liest"
  page.answer = { left: HOUR, line: line("11:40") }
  page.connect()
  await setImmediate()
  assert.equal(page.region.textContent, "")
})

test("draws without a region to speak in", async () => {
  const page = fixture({ announcer: false })
  page.connect()
  await setImmediate()
  page.answer = { left: HOUR, line: line("11:40") }
  await page.draw()

  assert.equal(page.drawings(), 2)
})
