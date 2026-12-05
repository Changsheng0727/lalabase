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

function build({ answer = false, drafts = [], otherOwner = false, location = 'http://x.test/org/o/inbox?notification=n1' } = {}) {
  const asked = []
  const timers = []
  const window = {
    confirm: (question) => { asked.push(question); return answer },
    addEventListener() {},
    removeEventListener() {},
    location: { href: location }
  }
  const listeners = new Map()
  const document = {
    addEventListener(name, callback, capture) { listeners.set(name, { callback, capture }) },
    removeEventListener(name, callback, capture) {
      const registered = listeners.get(name)
      if (registered?.callback === callback && registered.capture === capture) listeners.delete(name)
    }
  }
  const escapeOwned = (controllers) => otherOwner && controllers.length > 0
  const setTimeout = (callback) => { timers.push(callback); return timers.length }
  const clearTimeout = () => {}
  const Controller = runInNewContext(`${source}\nLaneDraftGuardController`, {
    Controller: class {}, window, document, setTimeout, clearTimeout, Boolean, Array, String, escapeOwned
  })
  const fields = drafts.map((value) => ({ value }))
  const lane = { querySelectorAll: (selector) => (selector === '[data-lane-draft]' ? fields : []) }
  const state = { closed: 0 }
  const closeButton = { click: () => { state.closed += 1 } }
  const controller = new Controller()
  Object.assign(controller, {
    application: { controllers: [{ identifier: 'other' }] },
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
  return { controller, asked, fields, timers, Controller, listeners, get closed() { return state.closed } }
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

test('leaves Escape to another owner (a menu, the search, the assistant)', () => {
  const menu = build({ drafts: ['Text'], otherOwner: true })
  menu.controller.escape(event({ key: 'Escape' }))
  assert.deepEqual(menu.asked, [])
  assert.equal(menu.fields[0].value, 'Text')
  assert.equal(menu.closed, 0)
})

test('does not ask about the visit a form sent from the lane proposes, and asks again once the lane loaded it', () => {
  const { controller, asked, timers } = build({ drafts: ['Text'] })
  controller.submitStart({ target: { matches: (selector) => selector.includes('advance') } })
  controller.visit(event())
  assert.deepEqual(asked, [])

  const before = timers.length
  controller.frameLoad({ target: { id: 'ticket_pane' } })
  assert.equal(timers.length, before + 1)
  timers[before]()
  controller.visit(event())
  assert.equal(asked.length, 1)
})

test('asks before a link leaves past Turbo (target="_top", the way to the full view)', () => {
  const { controller, asked } = build({ drafts: ['Text'] })
  const full = click('a[target="_top"]')
  controller.guard(full)
  assert.equal(asked.length, 1)
  assert.equal(full.prevented, true)
})

test('asks before a form outside the lane loads the list or the page, and leaves other forms alone', () => {
  const form = (method, inLane = false) => ({ method, closest: (selector) => (inLane && selector === '#ticket_pane' ? {} : null) })
  const { controller, asked } = build({ drafts: ['Text'] })

  const search = event({ target: form('get') })
  controller.submit(search)
  assert.equal(asked.length, 1)
  assert.equal(search.prevented, true)

  controller.submit(event({ target: form('post') }))
  controller.submit(event({ target: form('get', true) }))
  assert.equal(asked.length, 1)
})

// A control that sends its form by itself (a select of a list, auto-submit) says what the
// list shows. After "no" the list is as it was, and so is the control: until 2026-12-05 the
// select kept the choice that was not taken, above rows and a draft of the other.
test('"no" puts a form that sends itself back to what the page shows, and leaves a form the person sends alone', () => {
  const form = (selfSending) => {
    const made = {
      method: 'get', resets: 0,
      closest: () => null,
      matches: (selector) => selfSending && selector === '[data-controller~="auto-submit"]',
      reset() { made.resets += 1 }
    }
    return made
  }
  const { controller, asked } = build({ drafts: ['Text'] })

  const select = form(true)
  const refused = event({ target: select })
  controller.submit(refused)
  assert.equal(asked.length, 1)
  assert.equal(refused.prevented, true)
  assert.equal(select.resets, 1)

  // A search the person typed and sent is theirs: the words stay in the field.
  const search = form(false)
  controller.submit(event({ target: search }))
  assert.equal(asked.length, 2)
  assert.equal(search.resets, 0)
})

test('"yes" sends a form that sends itself as it stands, and nothing is put back without a draft', () => {
  const form = () => {
    const made = { method: 'get', resets: 0, closest: () => null, matches: () => true, reset() { made.resets += 1 } }
    return made
  }
  const yes = build({ answer: true, drafts: ['Text'] })
  const taken = form()
  const sent = event({ target: taken })
  yes.controller.submit(sent)
  assert.equal(sent.prevented, false)
  assert.equal(taken.resets, 0)

  const none = build({ drafts: [] })
  const free = form()
  none.controller.submit(event({ target: free }))
  assert.equal(none.asked.length, 0)
  assert.equal(free.resets, 0)
})

test('a "yes" to a filter discards, so the visit it leads to asks no second time', () => {
  const { controller, asked } = build({ answer: true, drafts: ['Text'] })
  controller.submit(event({ target: { method: 'get', closest: () => null } }))
  controller.visit(event({ detail: { url: 'http://x.test/org/o/inbox?period=week' } }))
  assert.equal(asked.length, 1)
})

test('a visit of the address the page stands on is a reload, not asked about (a conversation that leaves)', () => {
  const { controller, asked } = build({ drafts: ['Text'], location: 'http://x.test/org/o/inbox?notification=n1' })
  controller.visit(event({ detail: { url: 'http://x.test/org/o/inbox?notification=n1' } }))
  assert.deepEqual(asked, [])
  controller.visit(event({ detail: { url: 'http://x.test/org/o/inbox?state_filters%5B%5D=unread' } }))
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

test('asks before a link reloads the address (href="", the banner) or leaves past Turbo (data-turbo="false")', () => {
  for (const selector of ['a[href=""]', 'a[data-turbo="false"]', '[data-turbo="false"] a[href]']) {
    const { controller, asked } = build({ drafts: ['Text'] })
    const away = click(selector)
    controller.guard(away)
    assert.equal(asked.length, 1, selector)
    assert.equal(away.prevented, true, selector)
  }
})

test('asks before a form that Turbo does not send, whatever its method', () => {
  const { controller, asked } = build({ drafts: ['Text'] })
  const search = event({ target: { method: 'post', closest: (selector) => (selector === '[data-turbo="false"]' ? {} : null) } })
  controller.submit(search)
  assert.equal(asked.length, 1)
  assert.equal(search.prevented, true)
})

// Review of PR 308 (finding 12): a send that failed keeps its text in the form, so the next
// visit asks again at once, not only after the pause of a send.
test('asks again at once when the form sent from the lane failed or found no lane in its answer', () => {
  const advance = { matches: (selector) => selector.includes('advance') }

  const refused = build({ drafts: ['Text'] })
  refused.controller.submitStart({ target: advance })
  refused.controller.submitEnd({ target: advance, detail: { success: false } })
  refused.controller.visit(event())
  assert.equal(refused.asked.length, 1)

  const missing = build({ drafts: ['Text'] })
  missing.controller.submitStart({ target: advance })
  missing.controller.frameMissing(event({ target: { id: 'ticket_pane' }, detail: { response: {}, visit: () => {} } }))
  missing.controller.visit(event())
  assert.equal(missing.asked.length, 1)

  const sent = build({ drafts: ['Text'] })
  sent.controller.submitStart({ target: advance })
  sent.controller.submitEnd({ target: advance, detail: { success: true } })
  sent.controller.visit(event())
  assert.deepEqual(sent.asked, [])

  const reply = build({ drafts: ['Text'] })
  reply.controller.submitStart({ target: advance })
  reply.controller.submitEnd({ target: { matches: () => false }, detail: { success: false } })
  reply.controller.visit(event())
  assert.deepEqual(reply.asked, [])
})


test('captures outside clicks and form submissions on document and cleans both listeners up', () => {
  const f = build({ drafts: ['Text'] })
  for (const name of ['click', 'submit']) assert.equal(f.listeners.get(name).capture, true)
  const away = click('a[data-turbo="false"]')
  f.listeners.get('click').callback(away)
  assert.equal(away.prevented, true)
  const search = event({ target: { method: 'post', closest: (selector) => selector === '[data-turbo="false"]' ? {} : null } })
  f.listeners.get('submit').callback(search)
  assert.equal(search.prevented, true)
  assert.equal(f.fields[0].value, 'Text')
  f.controller.disconnect()
  assert.equal(f.listeners.size, 0)
})

test('leaves a draft alone when a link opens elsewhere or downloads', () => {
  for (const options of [{ ctrlKey: true }, { metaKey: true }, { shiftKey: true }, { button: 1 }, { target: '_blank' }, { download: true }]) {
    const f = build({ drafts: ['Text'] })
    const link = { target: options.target || '', hasAttribute: (name) => name === 'download' && options.download }
    const clicked = event({ ...options, target: { closest: () => link } })
    f.controller.guard(clicked)
    assert.equal(clicked.prevented, false)
    assert.equal(f.asked.length, 0)
    assert.equal(f.fields[0].value, 'Text')
  }
})

test('a modifier on the close button still asks before discarding the draft', () => {
  const f = build({ drafts: ['Text'] })
  const close = click('[data-lane-close]')
  close.shiftKey = true
  f.controller.guard(close)
  assert.equal(close.prevented, true)
  assert.equal(f.fields[0].value, 'Text')
})

// Review round 6 (finding 1): an answer without the lane (the organisation picker of a
// membership that ended, the sign-in of a session that timed out, a page of the server's
// error) made Turbo write "Content missing" into the frame, and the form with the typed
// text was gone without the question. While a draft stands the frame keeps what it holds,
// and the answer is visited as a page: that visit asks (turbo:before-visit), "no" keeps
// lane and text, "yes" leaves, as the conversation's own page leaves on such an answer.
test('keeps the lane and its draft when an answer has no lane, and visits the answer as a page', () => {
  const inLane = (selector) => (selector === '#ticket_pane' ? {} : null)
  for (const frame of [{ id: 'ticket_pane', closest: inLane }, { id: 'ticket_display_frame', closest: inLane }]) {
    const f = build({ drafts: ['Text'] })
    const visited = []
    const response = { url: 'http://x.test/organisations' }
    const missing = event({ target: frame, detail: { response, visit: (location) => visited.push(location) } })
    f.controller.frameMissing(missing)
    assert.equal(missing.prevented, true)
    assert.deepEqual(visited, [response])
    assert.deepEqual(f.asked, [])
    assert.equal(f.fields[0].value, 'Text')
  }

  // Nothing typed, or a frame outside the lane: Turbo's own answer, as before.
  for (const [drafts, frame] of [[[''], { id: 'ticket_pane', closest: inLane }], [['Text'], { id: 'elsewhere', closest: () => null }]]) {
    const f = build({ drafts })
    const visited = []
    const missing = event({ target: frame, detail: { response: {}, visit: (location) => visited.push(location) } })
    f.controller.frameMissing(missing)
    assert.equal(missing.prevented, false)
    assert.deepEqual(visited, [])
  }
})
