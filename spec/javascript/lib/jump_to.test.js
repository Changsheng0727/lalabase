import test from "node:test"
import assert from "node:assert"
import { coveredAbove, jumpTo, JUMP_GAP_PX } from "../../../app/javascript/lib/jump_to.js"

// What: a jump within the page lands below the fixed head of a phone and takes the focus.
// Why:  until 2026-12-07 only the conversation kept below that head; the jump to the
//   pending invitations of the members page put their heading under it. The browser
//   side (that the heading is really visible) is held by spec/system/memberships_management_spec.rb.

const documentWith = (headBottom) => ({
  querySelector: (selector) =>
    selector === ".mobile-page-head" && headBottom !== null
      ? { getBoundingClientRect: () => ({ bottom: headBottom }) }
      : null
})

function fakeTarget(doc, attributes = {}) {
  const calls = { scroll: [], focus: [], listeners: [] }
  const attrs = { ...attributes }
  return {
    calls,
    attrs,
    ownerDocument: doc,
    style: {},
    scrollIntoView: (options) => calls.scroll.push(options),
    focus: (options) => calls.focus.push(options),
    hasAttribute: (name) => name in attrs,
    setAttribute: (name, value) => { attrs[name] = value },
    removeAttribute: (name) => { delete attrs[name] },
    addEventListener: (type, listener, options) => calls.listeners.push({ type, listener, options })
  }
}

test("on a phone the target keeps below the fixed head, with room", () => {
  const target = fakeTarget(documentWith(86))
  jumpTo(target)
  assert.equal(target.style.scrollMarginTop, `${86 + JUMP_GAP_PX}px`)
  assert.deepEqual(target.calls.scroll, [{ block: "start" }])
})

// The head is not drawn on a desk: display none gives a box at 0.
test("on a desk only the room is kept", () => {
  assert.equal(coveredAbove(documentWith(0)), 0)
  assert.equal(coveredAbove(documentWith(null)), 0)
  const target = fakeTarget(documentWith(null))
  jumpTo(target, { behavior: "smooth" })
  assert.equal(target.style.scrollMarginTop, `${JUMP_GAP_PX}px`)
  assert.deepEqual(target.calls.scroll, [{ block: "start", behavior: "smooth" }])
})

// A head scrolled partly out of the window covers only what is left of it.
test("a head above the window covers nothing", () => {
  assert.equal(coveredAbove(documentWith(-20)), 0)
})

test("the target takes the focus without a second scroll, focusable for this jump only", () => {
  const target = fakeTarget(documentWith(null))
  jumpTo(target)
  assert.deepEqual(target.calls.focus, [{ preventScroll: true }])
  assert.equal(target.attrs.tabindex, "-1")
  const blur = target.calls.listeners.find(({ type }) => type === "blur")
  assert.deepEqual(blur.options, { once: true })
  blur.listener()
  assert.equal("tabindex" in target.attrs, false)
})

test("a tabindex of its own stays", () => {
  const target = fakeTarget(documentWith(null), { tabindex: "0" })
  jumpTo(target)
  assert.equal(target.attrs.tabindex, "0")
  assert.equal(target.calls.listeners.length, 0)
})
