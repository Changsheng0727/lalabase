import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

// A row of the inbox list. On a wide page a click opens the ticket in the
// lane: the frame load is Turbo's, the address, the tint of the open row and
// the lane itself (layout-toggle) are this controller's. On a narrow page
// there is no lane, and the click visits the ticket's full view.

const source = readFileSync(new URL('../../../app/javascript/controllers/inbox_master_item_controller.js', import.meta.url), 'utf8')
  .replace(/^import .*\n/gm, '')
  .replace('export default class', 'class InboxMasterItemController')

function classList(initial = []) {
  const set = new Set(initial)
  return {
    add(name) { set.add(name) },
    remove(name) { set.delete(name) },
    toggle(name, force) { if (force) set.add(name); else set.delete(name) },
    has(name) { return set.has(name) }
  }
}

function build({ search = '', width = 1280, rowId = 'n1', rowClasses = [], otherRows = [], href } = {}) {
  const pushed = []
  const visited = []
  const shown = []
  const opened = []
  const row = { dataset: { notificationId: rowId }, classList: classList(rowClasses) }
  const page = {}
  const window = {
    innerWidth: width,
    location: { search },
    history: { pushState: (state, _title, url) => pushed.push({ state, url }) },
    open: (url, target, features) => opened.push({ url, target, features })
  }
  const document = { querySelectorAll: () => [row, ...otherRows].filter((r) => r.classList.has('selected-row')) }
  const Turbo = { visit: (url, options) => visited.push({ url, options }) }
  const Controller = runInNewContext(`${source}\nInboxMasterItemController`, {
    Controller: class {}, window, document, Turbo, URLSearchParams
  })
  const controller = new Controller()
  const listeners = {}
  controller.element = {
    href: href ?? `https://inbox.example/org/acme/inbox?notification=${rowId}`,
    hasAttribute: () => false,
    closest: (selector) => (selector === '.inbox-row' ? row : page),
    addEventListener: (type, listener) => { listeners[type] = listener },
    removeEventListener: (type, listener) => { if (listeners[type] === listener) delete listeners[type] }
  }
  controller.application = { getControllerForElementAndIdentifier: () => ({ showContent: () => shown.push(true) }) }
  controller.hasFullviewUrlValue = true
  controller.fullviewUrlValue = '/org/acme/projects/p/tickets/t'
  return { controller, row, pushed, visited, shown, opened, listeners }
}

test('the row the address names marks itself as open', () => {
  const { controller, row } = build({ search: '?state_filters%5B%5D=unread&notification=n1' })
  controller.connect()

  assert.equal(row.classList.has('selected-row'), true)
})

test('a row redrawn as open after the lane was shut takes the mark off', () => {
  const { controller, row } = build({ search: '?state_filters%5B%5D=unread', rowClasses: ['selected-row'] })
  controller.connect()

  assert.equal(row.classList.has('selected-row'), false)
})

test('a click on a wide page pushes the address, moves the mark and opens the lane, and lets the frame load', () => {
  const other = { dataset: { notificationId: 'n0' }, classList: classList(['selected-row']) }
  const { controller, row, pushed, visited, shown } = build({ otherRows: [other] })
  let prevented = false

  controller.handleClick({ preventDefault: () => { prevented = true } })

  assert.equal(pushed.length, 1)
  assert.equal(pushed[0].url, 'https://inbox.example/org/acme/inbox?notification=n1')
  assert.equal(pushed[0].state.lane, true)
  assert.equal(other.classList.has('selected-row'), false)
  assert.equal(row.classList.has('selected-row'), true)
  assert.equal(shown.length, 1)
  assert.equal(prevented, false)
  assert.equal(visited.length, 0)
})

test('a click on a narrow page visits the full view of the ticket instead', () => {
  const { controller, pushed, visited, shown } = build({ width: 800 })
  let prevented = false

  controller.handleClick({ preventDefault: () => { prevented = true } })

  assert.equal(prevented, true)
  assert.equal(visited.length, 1)
  assert.equal(visited[0].url, '/org/acme/projects/p/tickets/t')
  assert.equal(pushed.length, 0)
  assert.equal(shown.length, 0)
})

test('modified clicks leave the current lane, address and selection intact on wide and narrow pages', () => {
  for (const width of [1280, 800]) {
    for (const modifiers of [{ ctrlKey: true }, { metaKey: true }, { shiftKey: true }, { altKey: true }, { button: 1 }, { defaultPrevented: true }]) {
      // A narrow page sends a modified click to the full view in another tab (next test).
      if (width < 1024 && !modifiers.defaultPrevented) continue
      const other = { dataset: { notificationId: 'n0' }, classList: classList(['selected-row']) }
      const f = build({ width, otherRows: [other] })
      let prevented = false
      f.controller.handleClick({ ...modifiers, preventDefault: () => { prevented = true } })
      assert.deepEqual(f.pushed, [])
      assert.deepEqual(f.visited, [])
      assert.deepEqual(f.shown, [])
      assert.equal(other.classList.has('selected-row'), true)
      assert.equal(f.row.classList.has('selected-row'), false)
      assert.equal(prevented, false)
    }
  }
})

// The inbox above the organisations opens a ticket row in its own lane since S3, the
// same way: the address of the page above goes into the bar.
test('a row of the inbox above the organisations opens the lane the same way', () => {
  const href = 'https://inbox.example/inbox?state_filters%5B%5D=unread&notification=n1'
  const { controller, row, pushed, visited, shown } = build({ href })
  let prevented = false

  controller.handleClick({ preventDefault: () => { prevented = true } })

  assert.equal(prevented, false)
  assert.equal(pushed[0].url, href)
  assert.equal(row.classList.has('selected-row'), true)
  assert.equal(shown.length, 1)
  assert.equal(visited.length, 0)
})

// A narrow page has no lane: the lane's address would show the list alone in the other
// tab, so a modified click opens the full view there, and this page stays as it is.
test('a modified click on a narrow page opens the full view in another tab and leaves this page alone', () => {
  for (const modifiers of [{ ctrlKey: true }, { metaKey: true }, { shiftKey: true }, { altKey: true }, { button: 1 }]) {
    const f = build({ width: 800 })
    let prevented = false
    f.controller.handleClick({ ...modifiers, preventDefault: () => { prevented = true } })
    assert.equal(prevented, true)
    assert.deepEqual(f.opened, [{ url: '/org/acme/projects/p/tickets/t', target: '_blank', features: 'noopener' }])
    assert.deepEqual(f.visited, [])
    assert.deepEqual(f.pushed, [])
  }
  const wide = build({ width: 1280 })
  wide.controller.handleClick({ metaKey: true, preventDefault: () => {} })
  assert.deepEqual(wide.opened, [])
})

// Review round 5 (finding 2): Chrome sends a middle click as auxclick, never as click, and
// the right button as auxclick too. The controller hears auxclick itself (no data-action:
// the markup stays what it was), and only the middle button counts.
test('a middle click (auxclick) on a narrow page opens the full view in another tab, the right button nothing', () => {
  const f = build({ width: 800 })
  f.controller.connect()
  assert.equal(typeof f.listeners.auxclick, 'function')

  let prevented = false
  f.listeners.auxclick({ type: 'auxclick', button: 2, preventDefault: () => { prevented = true } })
  assert.equal(prevented, false)
  assert.deepEqual(f.opened, [])

  f.listeners.auxclick({ type: 'auxclick', button: 1, preventDefault: () => { prevented = true } })
  assert.equal(prevented, true)
  assert.deepEqual(f.opened, [{ url: '/org/acme/projects/p/tickets/t', target: '_blank', features: 'noopener' }])
  assert.deepEqual(f.visited, [])
  assert.deepEqual(f.pushed, [])

  // A wide page leaves the middle click to the browser: the other tab opens the lane.
  const wide = build({ width: 1280 })
  wide.controller.connect()
  let widePrevented = false
  wide.listeners.auxclick({ type: 'auxclick', button: 1, preventDefault: () => { widePrevented = true } })
  assert.equal(widePrevented, false)
  assert.deepEqual(wide.opened, [])
  assert.deepEqual(wide.pushed, [])

  f.controller.disconnect()
  assert.equal(f.listeners.auxclick, undefined)
})
