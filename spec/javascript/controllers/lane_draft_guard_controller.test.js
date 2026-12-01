import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

// The question before typed text in the lane of an inbox is lost. Whatever replaces or
// shuts the lane asks while a draft field of the lane holds text: a click that loads the
// lane or shuts it, a visit of a whole page (a status tab, a filter, a row that leaves),
// Escape. "No" stops the event before anybody else sees it; "yes" discards the text and
// lets it go on. A visit that a form sent from the lane proposes is no loss.

const source = readFileSync(new URL('../../../app/javascript/controllers/lane_draft_guard_controller.js', import.meta.url), 'utf8')
  .replace(/^import .*\n/gm, '')
  .replace('export default class', 'class LaneDraftGuardController')

function build({ answer = false, drafts = [], openMenu = false } = {}) {
  const asked = []
  const timers = []
  const window = {
    confirm: (question) => { asked.push(question); return answer },
    addEventListener() {},
    removeEventListener() {}
  }
  const document = {
    addEventListener() {},
    removeEventListener() {},
    querySelector: (selector) => (openMenu && selector.includes('details[open]') ? {} : null)
  }
  const setTimeout = (callback) => { timers.push(callback); return timers.length }
  const clearTimeout = () => {}
  const Controller = runInNewContext(`${source}\nLaneDraftGuardController`, {
    Controller: class {}, window, document, setTimeout, clearTimeout, Boolean, Array, String
  })
  const fields = drafts.map((value) => ({ value }))
  const lane = { querySelectorAll: (selector) => (selector === '[data-lane-draft]' ? fields : []) }
  const state = { closed: 0 }
  const closeButton = { click: () => { state.closed += 1 } }
  const controller = new Controller()
  Object.assign(controller, {
    questionValue: 'Entwurf verwerfen?',
    element: {
      querySelector: (selector) => {
        if (selector === '#ticket_pane') return lane
        if (selector === '#ticket_pane [data-lane-close]') return closeButton
        return null
      },
      addEventListener() {},
      removeEventListener() {}
    }
  })
  controller.connect()
  return { controller, asked, fields, timers, Controller, get closed() { return state.closed } }
}

function event(extra = {}) {
  return {
    prevented: false,
    stopped: false,
    preventDefault() { this.prevented = true },
    stopImmediatePropagation() { this.stopped = true },
    ...extra
  }
}

function click(matches) {
  return event({ target: { closest: (selector) => (matches && selector.includes(matches) ? {} : null) } })
}

test('tells a draft from empty and blank fields', () => {
  const { Controller } = build()
  assert.equal(Controller.hasDraft([]), false)
  assert.equal(Controller.hasDraft([{ value: '' }, { value: '  \n' }]), false)
  assert.equal(Controller.hasDraft([{ value: '' }, { value: 'Hallo' }]), true)
})

test('asks before another row replaces a lane with a draft, and "no" keeps lane and text', () => {
  const { controller, asked, fields } = build({ answer: false, drafts: ['Halber Satz'] })
  const rowClick = click('a[data-turbo-frame="ticket_pane"]')
  controller.guard(rowClick)

  assert.deepEqual(asked, ['Entwurf verwerfen?'])
  assert.equal(rowClick.prevented, true)
  assert.equal(rowClick.stopped, true)
  assert.equal(fields[0].value, 'Halber Satz')
})

test('"yes" lets the click go on and discards the text, so nothing asks again', () => {
  const { controller, asked, fields } = build({ answer: true, drafts: ['Halber Satz'] })
  const close = click('[data-lane-close]')
  controller.guard(close)
  assert.equal(close.prevented, false)
  assert.equal(fields[0].value, '')

  controller.guard(click('a[data-turbo-frame="ticket_pane"]'))
  assert.equal(asked.length, 1)
})

test('asks before a visit of the whole page, a status tab or a filter', () => {
  const { controller, asked } = build({ drafts: ['Text'] })
  const visit = event({ detail: { url: '/org/o/inbox?state_filters[]=unread' } })
  controller.visit(visit)

  assert.equal(asked.length, 1)
  assert.equal(visit.prevented, true)
})

test('owns Escape while the lane holds a draft, so the lane does not shut by itself', () => {
  assert.equal(build({ drafts: ['Text'] }).controller.ownsEscape(), true)
  assert.equal(build({ drafts: ['', ' '] }).controller.ownsEscape(), false)
})

test('asks on Escape: "no" keeps lane and text, "yes" discards the text and shuts the lane', () => {
  const kept = build({ answer: false, drafts: ['Text'] })
  kept.controller.escape(event({ key: 'Escape' }))
  assert.equal(kept.asked.length, 1)
  assert.equal(kept.fields[0].value, 'Text')
  assert.equal(kept.closed, 0)

  const shut = build({ answer: true, drafts: ['Text'] })
  shut.controller.escape(event({ key: 'Escape' }))
  assert.equal(shut.fields[0].value, '')
  assert.equal(shut.closed, 1)

  shut.controller.escape(event({ key: 'Enter' }))
  assert.equal(shut.asked.length, 1)
})

test('leaves Escape to a menu that is open', () => {
  const menu = build({ drafts: ['Text'], openMenu: true })
  menu.controller.escape(event({ key: 'Escape' }))
  assert.deepEqual(menu.asked, [])
})

test('does not ask about the visit a form sent from the lane proposes, and asks again once the lane loaded it', () => {
  const { controller, asked, timers } = build({ drafts: ['Text'] })
  controller.submitStart({ target: { matches: (selector) => selector.includes('advance') } })
  controller.visit(event())
  assert.deepEqual(asked, [])

  controller.frameLoad({ target: { id: 'ticket_pane' } })
  timers.at(-1)()
  controller.visit(event())
  assert.equal(asked.length, 1)
})

test('the reply field of a conversation sends without silencing the question', () => {
  const { controller, asked } = build({ drafts: ['Text'] })
  controller.submitStart({ target: { matches: () => false } })
  controller.visit(event())
  assert.equal(asked.length, 1)
})

test('asks nothing without a draft, and nothing for a click that leaves the lane alone', () => {
  const empty = build({ drafts: ['', ' '] })
  const rowClick = click('a[data-turbo-frame="ticket_pane"]')
  empty.controller.guard(rowClick)
  empty.controller.visit(event())
  assert.deepEqual(empty.asked, [])
  assert.equal(rowClick.prevented, false)

  const drafted = build({ drafts: ['Text'] })
  const elsewhere = click(null)
  drafted.controller.guard(elsewhere)
  assert.deepEqual(drafted.asked, [])
  assert.equal(elsewhere.prevented, false)
})
