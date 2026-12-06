// What: which posts of an open conversation show the line of their day
//   (lib/conversation_days.js).
// Type: node:test unit spec, with plain objects for the posts.
// Why: every answer draws the line at its own first post, because it cannot
//   know what stands on the page. Without the page's own pass a reply on a day
//   that is already open would repeat the date, and older posts loaded on top
//   would leave the date standing in the middle of their day.
import { test } from "node:test"
import assert from "node:assert/strict"
import { drawDayLines, opensDay } from "conversation_days"

function post(day, { shown = true, line = true } = {}) {
  const classes = new Set(shown ? [] : ["hidden"])
  const lineNode = {
    classList: {
      toggle(name, force) { force ? classes.add(name) : classes.delete(name) },
      contains: (name) => classes.has(name)
    }
  }
  return {
    dataset: { conversationDay: day },
    line: lineNode,
    querySelector: (selector) => (line && selector === "[data-conversation-day-line]" ? lineNode : null)
  }
}

const shown = (posts) => posts.map((item) => !item.line.classList.contains("hidden"))

test("the first post opens its day, and so does every post of another day than the one before", () => {
  assert.deepEqual(opensDay(["2026-12-04", "2026-12-04", "2026-12-05", "2026-12-05", "2026-12-06"]),
                   [true, false, true, false, true])
})

test("no post, no line; one post opens its day", () => {
  assert.deepEqual(opensDay([]), [])
  assert.deepEqual(opensDay(["2026-12-04"]), [true])
})

test("a reply on a day that is open hides the line it brought", () => {
  const page = [post("2026-12-04"), post("2026-12-04", { shown: false }), post("2026-12-04")]

  drawDayLines(page)

  assert.deepEqual(shown(page), [true, false, false])
})

test("older posts on top take the line from the post that opened the day before them", () => {
  const older = [post("2026-12-03"), post("2026-12-04", { shown: false })]
  const page = [...older, post("2026-12-04"), post("2026-12-05")]

  drawDayLines(page)

  assert.deepEqual(shown(page), [true, true, false, true])
})

test("a post that leaves gives the line to the next post of its day", () => {
  const page = [post("2026-12-04", { shown: false }), post("2026-12-05")]

  drawDayLines(page)

  assert.deepEqual(shown(page), [true, true])
})

test("a post without a line is counted and left alone", () => {
  const page = [post("2026-12-04", { line: false }), post("2026-12-04")]

  assert.doesNotThrow(() => drawDayLines(page))
  assert.deepEqual(shown(page).slice(1), [false])
})
