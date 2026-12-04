import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

// The navigation of an organisation shows two unread numbers: the notifications and
// the messages (one per conversation with something unread). The hidden data frame of
// a page says both in one event (notification-count-data), and every element that
// shows one of them follows the number its mount names (notification-count-listener).

function source(file, name) {
  return readFileSync(new URL(`../../../app/javascript/controllers/${file}`, import.meta.url), 'utf8')
    .replace(/^import .*\n/gm, '')
    .replace('export default class', `class ${name}`)
}

function page() {
  const listeners = new Map()
  const sent = []
  const window = {
    addEventListener(name, listener) { listeners.set(listener, name) },
    removeEventListener(name, listener) { listeners.delete(listener) },
    dispatchEvent(event) {
      sent.push(event)
      for (const [listener, name] of listeners) if (name === event.type) listener(event)
    }
  }
  class CustomEvent {
    constructor(type, init = {}) { this.type = type; this.detail = init.detail }
  }
  return { window, CustomEvent, sent, listeners }
}

function dataFrame({ count, messages }, world = page()) {
  const Data = runInNewContext(`${source('notification_count_data_controller.js', 'DataController')}\nDataController`, {
    Controller: class {}, window: world.window, CustomEvent: world.CustomEvent
  })
  const controller = new Data()
  controller.countValue = count
  controller.messagesValue = messages
  return { controller, world }
}

function classes(names = []) {
  const held = new Set(names)
  return { toggle(name, on) { on ? held.add(name) : held.delete(name) }, contains: (name) => held.has(name) }
}

// A mount of the listener, with the values a template gives it. Setting countValue runs
// the change callback, as Stimulus does.
function listener(values, { label = false, indicator = false, dot = false, ariaLabel = null } = {}, world = page()) {
  class HTMLElement {}
  const Listener = runInNewContext(`${source('notification_count_listener_controller.js', 'ListenerController')}\nListenerController`, {
    Controller: class {}, window: world.window, HTMLElement
  })
  const controller = new Listener()
  const attributes = new Map(ariaLabel === null ? [] : [['aria-label', ariaLabel]])
  controller.element = Object.assign(new HTMLElement(), {
    hasAttribute: (name) => attributes.has(name),
    setAttribute: (name, value) => attributes.set(name, value),
    getAttribute: (name) => attributes.get(name)
  })
  let count = values.count ?? 0
  Object.defineProperty(controller, 'countValue', {
    get: () => count,
    set(next) { count = next; controller.countValueChanged() }
  })
  Object.assign(controller, {
    followsValue: values.follows ?? 'count',
    zeroLabelValue: values.zero ?? '', oneLabelValue: values.one ?? '', otherLabelValue: values.other ?? '',
    includeCountValue: values.includeCount ?? true,
    hasLabelTarget: label, labelTarget: { textContent: '' },
    hasIndicatorTarget: indicator, indicatorTarget: { classList: classes(['hidden']), textContent: '' },
    hasDotTarget: dot, dotTarget: { classList: classes(['hidden']), textContent: '' }
  })
  controller.connect()
  return { controller, world }
}

const MESSAGES = {
  follows: 'messages', includeCount: false, zero: 'Nachrichten',
  one: 'Nachrichten, %{count} Unterhaltung mit ungelesenen Nachrichten',
  other: 'Nachrichten, %{count} Unterhaltungen mit ungelesenen Nachrichten'
}

test('the data frame says both numbers in one event, and count stays the notifications', () => {
  const { controller, world } = dataFrame({ count: 4, messages: 2 })
  controller.connect()

  assert.equal(world.sent.length, 1)
  assert.equal(world.sent[0].type, 'notifications:count-updated')
  assert.deepEqual({ ...world.sent[0].detail }, { count: 4, messages: 2 })
})

test('the data frame says the numbers again when either of them changes', () => {
  const { controller, world } = dataFrame({ count: 4, messages: 2 })
  controller.messagesValue = 3
  controller.messagesValueChanged()
  controller.countValue = 5
  controller.countValueChanged()

  assert.deepEqual(world.sent.map((event) => ({ ...event.detail })), [{ count: 4, messages: 3 }, { count: 5, messages: 3 }])
})

test('the data frame says zero for a number it was not given', () => {
  const { controller, world } = dataFrame({ count: Number.NaN, messages: undefined })
  controller.connect()

  assert.deepEqual({ ...world.sent[0].detail }, { count: 0, messages: 0 })
})

test('a listener follows the notifications unless its mount names another number', () => {
  const world = page()
  const { controller } = listener({ count: 1, zero: 'Mitteilungen', one: 'Mitteilungen', other: 'Mitteilungen', includeCount: false },
    { label: true, indicator: true }, world)
  dataFrame({ count: 7, messages: 2 }, world).controller.connect()

  assert.equal(controller.countValue, 7)
  assert.equal(controller.labelTarget.textContent, 'Mitteilungen')
  assert.equal(controller.indicatorTarget.textContent, 7)
  assert.equal(controller.indicatorTarget.classList.contains('hidden'), false)
})

test('a listener that follows the messages takes that number and never the notifications', () => {
  const world = page()
  const { controller } = listener({ ...MESSAGES, count: 0 }, { label: true, indicator: true }, world)
  assert.equal(controller.indicatorTarget.classList.contains('hidden'), true)
  assert.equal(controller.labelTarget.textContent, 'Nachrichten')

  dataFrame({ count: 7, messages: 2 }, world).controller.connect()

  assert.equal(controller.countValue, 2)
  assert.equal(controller.indicatorTarget.textContent, 2)
  assert.equal(controller.indicatorTarget.classList.contains('hidden'), false)
})

test('the words name the number they count', () => {
  const world = page()
  const { controller } = listener({ ...MESSAGES, count: 2 }, { label: true }, world)
  assert.equal(controller.labelTarget.textContent, 'Nachrichten, 2 Unterhaltungen mit ungelesenen Nachrichten')

  dataFrame({ count: 0, messages: 1 }, world).controller.connect()
  assert.equal(controller.labelTarget.textContent, 'Nachrichten, 1 Unterhaltung mit ungelesenen Nachrichten')

  dataFrame({ count: 9, messages: 0 }, world).controller.connect()
  assert.equal(controller.labelTarget.textContent, 'Nachrichten')
})

test('a dot shows while there is something and never holds a number', () => {
  const world = page()
  const { controller } = listener({ follows: 'messages', count: 0, includeCount: false, zero: 'Mehr', one: 'Mehr, ungelesene Nachrichten', other: 'Mehr, ungelesene Nachrichten' },
    { dot: true, ariaLabel: 'Mehr' }, world)
  assert.equal(controller.dotTarget.classList.contains('hidden'), true)

  dataFrame({ count: 0, messages: 3 }, world).controller.connect()
  assert.equal(controller.dotTarget.classList.contains('hidden'), false)
  assert.equal(controller.dotTarget.textContent, '')
  assert.equal(controller.element.getAttribute('aria-label'), 'Mehr, ungelesene Nachrichten')

  dataFrame({ count: 5, messages: 0 }, world).controller.connect()
  assert.equal(controller.dotTarget.classList.contains('hidden'), true)
  assert.equal(controller.element.getAttribute('aria-label'), 'Mehr')
})

test('a listener stops following once it leaves the page', () => {
  const world = page()
  const { controller } = listener({ ...MESSAGES, count: 1 }, { label: true }, world)
  controller.disconnect()

  dataFrame({ count: 0, messages: 6 }, world).controller.connect()

  assert.equal(controller.countValue, 1)
  assert.equal(world.listeners.size, 0)
})
