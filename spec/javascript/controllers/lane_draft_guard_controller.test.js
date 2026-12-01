import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

// The question before typed text in the lane of an inbox is lost: a click that replaces
// or shuts the lane asks while a draft field of the lane holds text; "no" stops the click
// before Turbo and the lane's controllers see it, "yes" and every other click go on.

const source = readFileSync(new URL('../../../app/javascript/controllers/lane_draft_guard_controller.js', import.meta.url), 'utf8')
  .replace(/^import .*\n/gm, '')
  .replace('export default class', 'class LaneDraftGuardController')

function build({ answer = false, drafts = [] } = {}) {
  const asked = []
  const window = { confirm: (question) => { asked.push(question); return answer } }
  const Controller = runInNewContext(`${source}\nLaneDraftGuardController`, { Controller: class {}, window })
  const controller = new Controller()
  const lane = { querySelectorAll: (selector) => (selector === '[data-lane-draft]' ? drafts.map((value) => ({ value })) : []) }
  Object.assign(controller, { questionValue: 'Entwurf verwerfen?', element: { querySelector: (selector) => (selector === '#ticket_pane' ? lane : null) } })
  return { controller, asked, Controller }
}

function click(matches) {
  const event = {
    prevented: false,
    stopped: false,
    target: { closest: (selector) => (matches && selector.includes(matches) ? {} : null) },
    preventDefault() { this.prevented = true },
    stopImmediatePropagation() { this.stopped = true }
  }
  return event
}

test('tells a draft from empty and blank fields', () => {
  const { Controller } = build()
  assert.equal(Controller.hasDraft([]), false)
  assert.equal(Controller.hasDraft([{ value: '' }, { value: '  \n' }]), false)
  assert.equal(Controller.hasDraft([{ value: '' }, { value: 'Hallo' }]), true)
})

test('asks before another row replaces a lane with a draft, and "no" keeps it', () => {
  const { controller, asked } = build({ answer: false, drafts: ['Halber Satz'] })
  const event = click('a[data-turbo-frame="ticket_pane"]')
  controller.guard(event)

  assert.deepEqual(asked, ['Entwurf verwerfen?'])
  assert.equal(event.prevented, true)
  assert.equal(event.stopped, true)
})

test('lets the click go on after "yes"', () => {
  const { controller, asked } = build({ answer: true, drafts: ['Halber Satz'] })
  const event = click('[data-lane-close]')
  controller.guard(event)

  assert.equal(asked.length, 1)
  assert.equal(event.prevented, false)
  assert.equal(event.stopped, false)
})

test('asks nothing without a draft, and nothing for a click that leaves the lane alone', () => {
  const empty = build({ drafts: ['', ' '] })
  const rowClick = click('a[data-turbo-frame="ticket_pane"]')
  empty.controller.guard(rowClick)
  assert.deepEqual(empty.asked, [])
  assert.equal(rowClick.prevented, false)

  const drafted = build({ drafts: ['Text'] })
  const elsewhere = click(null)
  drafted.controller.guard(elsewhere)
  assert.deepEqual(drafted.asked, [])
  assert.equal(elsewhere.prevented, false)
})

test('guards the way to the full view and the close button too', () => {
  for (const selector of ['a.inbox-lane-actions__open', '[data-lane-close]', 'a.inbox-lane-notice__link']) {
    const { controller, asked } = build({ drafts: ['Text'] })
    const event = click(selector)
    controller.guard(event)
    assert.equal(asked.length, 1, selector)
    assert.equal(event.prevented, true, selector)
  }
})
