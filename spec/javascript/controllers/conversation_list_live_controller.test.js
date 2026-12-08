// What: the request lifecycle of conversation_list_live_controller: how it
//   asks, which answers it draws, what it does with the others, and that it
//   draws the list and nothing else.
// Type: node:test, the real controller in a vm with a fake page and a fetch
//   whose answers the test hands out. The pure rules have their own spec
//   (spec/javascript/lib/conversation_list_live.test.js); the browser spec
//   (spec/system/conversation_list_live_spec.rb) covers the real DOM, the
//   real count event and the lane beside the list.
// Why: the open list asks by itself. The live load of one conversation made
//   every mistake this can make before it was reviewed five times: an answer
//   drawn into the next page, a followed redirect to the sign-in page taken
//   for content and asked again without end, a redirect taken for "no
//   answer", a failure never asked again, an error of the page's own code
//   asked again as if it were the network.
import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { runInNewContext } from "node:vm"
import { setImmediate } from "node:timers/promises"
import * as rules from "../../../app/javascript/lib/conversation_list_live.js"

const source = readFileSync(new URL("../../../app/javascript/controllers/conversation_list_live_controller.js", import.meta.url), "utf8")
  .replace(/^import .*\n/gm, "")
  .replace("export default class", "class ListLiveController")

const ADDRESS = "/org/o/conversations?live=1&page=2"
const LIST = '[data-conversation-list-live-target~="list"]'

function events(attributes = {}) {
  const listeners = new Map()
  return {
    ...attributes,
    addEventListener(name, listener) { listeners.set(name, listener) },
    removeEventListener(name, listener) { if (listeners.get(name) === listener) listeners.delete(name) },
    emit(name, event = {}) { listeners.get(name)?.(event) },
    listening(name) { return listeners.has(name) }
  }
}

// What fetch hands back for a redirect it was told not to follow.
const REDIRECT = { status: 0, responseType: "opaqueredirect", type: null }

function respond(body, { status = 200, type = "text/html; charset=utf-8", responseType = "basic" } = {}) {
  return {
    ok: status >= 200 && status < 300, status, type: responseType,
    headers: { get: (name) => (name === "Content-Type" ? type : null) },
    text: async () => body
  }
}

async function fixture({ messages = 0, rows = ["a"], told = true } = {}) {
  const requests = [], timers = [], visits = [], reported = [], focused = []
  const page = { list: null, parts: ["head", null, "lane"], active: null }

  // A list element with its rows. replaceWith swaps it on the fake page.
  function listOf(...ids) {
    const list = {
      rows: ids.map((id) => ({
        id: `conversation_row_${id}`,
        link: { closest: (selector) => (selector === "[data-conversation-row]" ? { id: `conversation_row_${id}` } : null) },
        querySelector: () => ({ focus: (options) => focused.push({ id, options }) })
      })),
      contains(element) { return this.rows.some((row) => row.link === element) },
      replaceWith(other) {
        assert.equal(page.list, this, "replaced a list that is not on the page")
        page.list = other
        page.parts[1] = other
      }
    }
    return list
  }
  page.list = page.parts[1] = listOf(...rows)

  // The markup of an answer: the test hands the list it holds under a key.
  const answers = new Map()
  const document = events({
    visibilityState: "visible",
    documentElement: { hasAttribute: () => false },
    getElementById: (id) => page.list?.rows.find((row) => row.id === id) || null,
    createElement: (name) => {
      assert.equal(name, "template")
      return {
        content: { querySelector: () => null },
        set innerHTML(key) {
          this.content = { querySelector: (selector) => (selector === LIST ? answers.get(key) || null : null) }
        }
      }
    }
  })
  // Read at every use: events() copies plain values.
  Object.defineProperty(document, "activeElement", { get: () => page.active })
  const window = events({
    location: { href: "https://lalabase.test/org/o/conversations?page=2&conversation=c" },
    Turbo: { visit: (url, options) => visits.push({ url, options }) }
  })
  const Controller = runInNewContext(`${source}\nListLiveController`, {
    Controller: class {}, ...rules, AbortController, Number, Boolean, String, Error, document, window, console,
    reportError: (error) => reported.push(error),
    setTimeout(callback, delay) { const timer = { callback, delay }; timers.push(timer); return timer },
    clearTimeout(timer) { if (timer) timer.cancelled = true },
    fetch(url, options) {
      return new Promise((resolve, reject) => requests.push({ url, options, resolve, reject }))
    }
  })
  const controller = new Controller()
  controller.element = { isConnected: true, dataset: {} }
  controller.urlValue = ADDRESS
  controller.hasMessagesValue = told
  controller.messagesValue = messages
  Object.defineProperty(controller, "hasListTarget", { get: () => Boolean(page.list) })
  Object.defineProperty(controller, "listTarget", { get: () => page.list })
  controller.connect()
  return {
    controller, requests, timers, visits, reported, focused, answers, document, window, page, listOf,
    count(detail) { window.emit("notifications:count-updated", { detail }) },
    // A form of the page ended (turbo:submit-end). An answer that wrote a reply
    // names its post in the header X-Conversation-Sent; an answer to a change
    // from the head of a conversation says X-Conversation-Changed.
    submitted({ success = true, sent = null, changed = null, response = true } = {}) {
      // A method that reads its own object, as Turbo's FetchResponse#header does:
      // called without it, it throws.
      const fetchResponse = response ? {
        headers: { "X-Conversation-Sent": sent, "X-Conversation-Changed": changed },
        header(name) { return this.headers[name] ?? null }
      } : undefined
      document.emit("turbo:submit-end", { detail: { success, fetchResponse } })
    },
    // A read was booked from the lane beside the list (conversation-read:read).
    read() { document.emit("conversation-read:read", { detail: { id: "post", position: 1 } }) },
    hide() {
      document.visibilityState = "hidden"
      document.emit("visibilitychange")
    },
    show() {
      document.visibilityState = "visible"
      document.emit("visibilitychange")
    },
    async answer(index, response) {
      requests[index].resolve(response)
      await setImmediate()
      await setImmediate()
    },
    async fail(index, error = new TypeError("Failed to fetch")) {
      requests[index].reject(error)
      await setImmediate()
      await setImmediate()
    },
    shown() { return page.list.rows.map((row) => row.id.replace("conversation_row_", "")) }
  }
}

test("asks the address the server wrote, as a script that follows no redirect", async () => {
  const f = await fixture()

  f.count({ count: 3, messages: 1 })

  assert.equal(f.requests.length, 1)
  const { url, options } = f.requests[0]
  assert.equal(url, ADDRESS)
  assert.equal(options.redirect, "manual")
  assert.equal(options.credentials, "same-origin")
  assert.deepEqual({ ...options.headers }, { Accept: "text/html", "X-Requested-With": "XMLHttpRequest" })
  assert.equal(f.controller.element.dataset.conversationListLiveAsked, "1")
})

test("draws the list of the answer in the place of the one on the page, and nothing else", async () => {
  const f = await fixture()
  const fresh = f.listOf("b", "a")
  f.answers.set("answer", fresh)

  f.count({ count: 0, messages: 1 })
  await f.answer(0, respond("answer"))

  assert.deepEqual(f.shown(), ["b", "a"])
  assert.equal(f.page.list, fresh)
  assert.deepEqual(f.page.parts, ["head", fresh, "lane"])
  assert.equal(f.requests.length, 1, "the list is current: nothing more to ask")
  assert.equal(f.timers.length, 0, "and nothing is asked by the clock")
})

// The lane beside the list is no part of this controller's element: the reply
// form ends on the document. Only an answer that wrote a reply names a post.
test("a reply the server wrote asks once for the rows, and no other form does", async () => {
  const f = await fixture({ messages: 1 })

  f.submitted()
  f.submitted({ sent: "p1", success: false })
  f.submitted({ response: false })
  assert.equal(f.requests.length, 0, "a form that wrote no reply is not the list's business")

  f.submitted({ sent: "p1" })

  assert.equal(f.requests.length, 1)
  assert.equal(f.requests[0].url, ADDRESS)
  const fresh = f.listOf("a")
  f.answers.set("answer", fresh)
  await f.answer(0, respond("answer"))
  assert.equal(f.page.list, fresh)
  assert.equal(f.requests.length, 1, "once")
})

// A change from the head of the conversation in the lane (a title, the label,
// the archive, the people) is shown by its row as well.
test("a change of a conversation the server took asks once for the rows, a refused one does not", async () => {
  const f = await fixture({ messages: 1 })

  f.submitted({ changed: "1", success: false })
  assert.equal(f.requests.length, 0, "a refused change is no news to the list")

  f.submitted({ changed: "1" })

  assert.equal(f.requests.length, 1)
  assert.equal(f.requests[0].url, ADDRESS)
  const fresh = f.listOf("a")
  f.answers.set("answer", fresh)
  await f.answer(0, respond("answer"))
  assert.equal(f.page.list, fresh)
  assert.equal(f.requests.length, 1, "once")
})

// The reply goes through the gate every signal goes through. Asked beside a
// request under way, the earlier answer could be drawn over the later one;
// asked during a pause, a throttled page would ask on at every reply.
test("a reply while a request is under way asks once more after it, never beside it", async () => {
  const f = await fixture()
  f.count({ count: 0, messages: 1 })

  f.submitted({ sent: "p1" })
  f.submitted({ sent: "p2" })
  assert.equal(f.requests.length, 1, "none beside the one under way")

  f.answers.set("first", f.listOf("b", "a"))
  await f.answer(0, respond("first"))
  assert.equal(f.requests.length, 2, "once more after it")

  f.answers.set("second", f.listOf("a", "b"))
  await f.answer(1, respond("second"))
  assert.deepEqual(f.shown(), ["a", "b"])
  assert.equal(f.requests.length, 2)
})

test("a reply during a pause after a failure waits for it, and does not shorten the next one", async () => {
  const f = await fixture()
  f.count({ count: 0, messages: 1 })
  await f.answer(0, respond("slow down", { status: 429 }))
  assert.deepEqual(f.timers.map((timer) => timer.delay), [1000])

  f.submitted({ sent: "p1" })
  assert.equal(f.requests.length, 1, "the pause holds")

  f.timers[0].callback()
  assert.equal(f.requests.length, 2)
  await f.answer(1, respond("slow down", { status: 429 }))
  assert.deepEqual(f.timers.map((timer) => timer.delay), [1000, 2000])
})

test("an event that changes only the notifications asks nothing", async () => {
  const f = await fixture({ messages: 2 })

  f.count({ count: 9, messages: 2 })
  f.count({ count: 10, messages: 2 })
  f.count({ count: 10 })

  assert.equal(f.requests.length, 0)
  assert.equal(f.controller.element.dataset.conversationListLiveAsked, undefined)
})

test("a hidden tab asks nothing, and exactly once when it is shown again", async () => {
  const f = await fixture()
  f.hide()

  f.count({ count: 0, messages: 1 })
  f.count({ count: 0, messages: 2 })
  assert.equal(f.requests.length, 0)

  f.show()
  assert.equal(f.requests.length, 1)
  f.answers.set("answer", f.listOf("c", "b", "a"))
  await f.answer(0, respond("answer"))

  assert.deepEqual(f.shown(), ["c", "b", "a"])
  assert.equal(f.requests.length, 1)
  assert.equal(f.controller.element.dataset.conversationListLiveAsked, "1")
})

test("a tab looked at again asks once, also when it heard nothing", async () => {
  const f = await fixture()

  f.hide()
  f.show()

  assert.equal(f.requests.length, 1)
})

test("a preview from Turbo's cache asks nothing", async () => {
  const f = await fixture()
  f.document.documentElement.hasAttribute = (name) => name === "data-turbo-preview"

  f.count({ count: 0, messages: 1 })

  assert.equal(f.requests.length, 0)
})

test("one request at a time, and a signal that arrives meanwhile asks once more after it", async () => {
  const f = await fixture()
  f.count({ count: 0, messages: 1 })

  f.count({ count: 0, messages: 2 })
  f.count({ count: 0, messages: 3 })
  assert.equal(f.requests.length, 1)

  f.answers.set("first", f.listOf("b", "a"))
  await f.answer(0, respond("first"))
  assert.equal(f.requests.length, 2)

  f.answers.set("second", f.listOf("d", "c", "b", "a"))
  await f.answer(1, respond("second"))
  assert.deepEqual(f.shown(), ["d", "c", "b", "a"])
  assert.equal(f.requests.length, 2)
})

test("an answer that arrives after the page went is not drawn, and the request is aborted", async () => {
  const f = await fixture()
  f.count({ count: 0, messages: 1 })
  const request = f.requests[0]

  f.controller.disconnect()
  f.answers.set("answer", f.listOf("b", "a"))
  await f.answer(0, respond("answer"))

  assert.equal(request.options.signal.aborted, true)
  assert.deepEqual(f.shown(), ["a"])
  assert.equal(f.window.listening("notifications:count-updated"), false)
  assert.equal(f.document.listening("visibilitychange"), false)
  assert.equal(f.document.listening("turbo:submit-end"), false)
  f.submitted({ sent: "p9" })
  f.count({ count: 0, messages: 5 })
  assert.equal(f.requests.length, 1, "a page that went hears nothing")
})

// Stimulus disconnects and connects the same controller when its element is
// moved. The request of the first life ends (aborted) while the second life
// has one of its own under way.
test("a request that was aborted ends nothing of the request that came after it", async () => {
  const f = await fixture()
  f.count({ count: 0, messages: 1 })
  f.controller.disconnect()
  f.controller.connect()
  f.count({ count: 0, messages: 1 })
  assert.equal(f.requests.length, 2)

  await f.fail(0, Object.assign(new Error("aborted"), { name: "AbortError" }))
  f.answers.set("answer", f.listOf("b", "a"))
  await f.answer(1, respond("answer"))

  assert.deepEqual(f.shown(), ["b", "a"])
  assert.equal(f.requests.length, 2)
  assert.equal(f.reported.length, 0)
})

test("an answer for a list that was swapped meanwhile is dropped, and asked for again", async () => {
  const f = await fixture()
  f.count({ count: 0, messages: 1 })
  const swapped = f.page.list = f.page.parts[1] = f.listOf("x")

  f.answers.set("answer", f.listOf("b", "a"))
  await f.answer(0, respond("answer"))

  assert.equal(f.page.list, swapped, "the list that stands there now is left alone")
  assert.equal(f.requests.length, 2)
  f.answers.set("again", f.listOf("y", "x"))
  await f.answer(1, respond("again"))
  assert.deepEqual(f.shown(), ["y", "x"])
})

// A session that ended. Followed, the way to the sign-in page would end as a
// 200 of markup, or as a cross-origin failure that looks like the network.
test("a 401 is no answer: nothing is drawn, nothing is asked again until the next signal", async () => {
  const f = await fixture()
  f.count({ count: 0, messages: 1 })

  await f.answer(0, respond("sign in", { status: 401 }))

  assert.deepEqual(f.shown(), ["a"])
  assert.equal(f.timers.length, 0)
  f.hide()
  f.show()
  f.count({ count: 4, messages: 1 })
  assert.equal(f.requests.length, 1)

  f.count({ count: 4, messages: 2 })
  assert.equal(f.requests.length, 2)
})

test("a redirect is not drawn and makes the page leave, as a visit does", async () => {
  const f = await fixture()
  f.count({ count: 0, messages: 1 })

  await f.answer(0, respond("", REDIRECT))

  assert.deepEqual(f.shown(), ["a"])
  assert.deepEqual(f.visits.map((visit) => ({ url: visit.url, action: visit.options.action })),
    [{ url: "https://lalabase.test/org/o/conversations?page=2&conversation=c", action: "replace" }])
  f.count({ count: 0, messages: 2 })
  f.hide()
  f.show()
  assert.equal(f.requests.length, 1, "a page that leaves asks nothing more")
})

// Conversations were switched off, or the organisation the list was narrowed
// to left the person's reach. Until 2026-12-05 the asking ended and the rows
// stayed: titles and last lines of what the person may no longer read.
test("a 404 makes the page leave: the list is gone, and its rows must not stay", async () => {
  const f = await fixture()
  f.count({ count: 0, messages: 1 })

  await f.answer(0, respond("not found", { status: 404 }))

  assert.deepEqual(f.visits.map((visit) => ({ url: visit.url, action: visit.options.action })),
    [{ url: "https://lalabase.test/org/o/conversations?page=2&conversation=c", action: "replace" }])
  f.count({ count: 0, messages: 2 })
  f.hide()
  f.show()
  assert.equal(f.requests.length, 1, "a page that leaves asks nothing more")
  assert.equal(f.timers.length, 0)
})

// The answer of a read draws its row as it stands after the read. A list asked
// for before the read was booked still calls the row unread: arriving after
// it, it put the unread mark back (until 2026-12-05).
test("an answer that was under way when a read was booked is dropped, and asked for again", async () => {
  const f = await fixture()
  f.count({ count: 0, messages: 1 })
  const shown = f.page.list

  f.read()
  f.answers.set("before the read", f.listOf("unread"))
  await f.answer(0, respond("before the read"))

  assert.equal(f.page.list, shown, "the rows of before the read are not drawn")
  assert.equal(f.requests.length, 2)
  f.answers.set("after the read", f.listOf("read"))
  await f.answer(1, respond("after the read"))
  assert.deepEqual(f.shown(), ["read"])
  assert.equal(f.requests.length, 2)
})

// Above the organisations no number of the navigation follows a read, so the
// read itself asks. In an organisation the number does, and a read that asked
// as well would ask twice.
test("a read asks once where nobody says a number, and leaves the asking to the number where one does", async () => {
  const above = await fixture({ told: false })
  above.read()
  assert.equal(above.requests.length, 1)
  above.read()
  assert.equal(above.requests.length, 1, "one request at a time")

  const inOrganisation = await fixture({ messages: 2 })
  inOrganisation.read()
  assert.equal(inOrganisation.requests.length, 0)
  inOrganisation.count({ count: 0, messages: 1 })
  assert.equal(inOrganisation.requests.length, 1)
})

test("stops hearing reads when the page goes", async () => {
  const f = await fixture({ told: false })

  f.controller.disconnect()

  assert.equal(f.document.listening("conversation-read:read"), false)
})

test("an answer that is no markup, or holds no list, is not drawn and not asked again", async () => {
  for (const response of [respond("stream", { type: "text/vnd.turbo-stream.html" }), respond("a page without the list")]) {
    const f = await fixture()
    f.count({ count: 0, messages: 1 })

    await f.answer(0, response)

    assert.deepEqual(f.shown(), ["a"])
    assert.equal(f.requests.length, 1)
    assert.equal(f.timers.length, 0)
    assert.equal(f.reported.length, 0)
  }
})

test("a throttle, a server error and a failure of the network are asked again after a growing pause", async () => {
  const f = await fixture()
  f.count({ count: 0, messages: 1 })

  await f.answer(0, respond("slow down", { status: 429 }))
  assert.deepEqual(f.timers.map((timer) => timer.delay), [1000])
  assert.equal(f.requests.length, 1, "not before the pause is over")
  f.count({ count: 0, messages: 2 })
  assert.equal(f.requests.length, 1, "a signal during the pause waits for it")

  f.timers[0].callback()
  assert.equal(f.requests.length, 2)
  await f.answer(1, respond("down", { status: 503 }))
  assert.deepEqual(f.timers.map((timer) => timer.delay), [1000, 2000])

  f.timers[1].callback()
  await f.fail(2)
  assert.deepEqual(f.timers.map((timer) => timer.delay), [1000, 2000, 4000])
  assert.equal(f.reported.length, 0, "a failure on the way is no bug of the page")

  f.timers[2].callback()
  f.answers.set("answer", f.listOf("b", "a"))
  await f.answer(3, respond("answer"))
  assert.deepEqual(f.shown(), ["b", "a"])
  assert.equal(f.requests.length, 4)

  // The next failure starts short again.
  f.count({ count: 0, messages: 3 })
  await f.answer(4, respond("down", { status: 500 }))
  assert.equal(f.timers.at(-1).delay, 1000)
})

test("a pause that ends in a hidden tab asks nothing until the tab is shown", async () => {
  const f = await fixture()
  f.count({ count: 0, messages: 1 })
  await f.answer(0, respond("down", { status: 502 }))

  f.hide()
  f.timers[0].callback()
  assert.equal(f.requests.length, 1)

  f.show()
  assert.equal(f.requests.length, 2)
})

test("a body that breaks off on the way is a failure of the network, asked again", async () => {
  const f = await fixture()
  f.count({ count: 0, messages: 1 })

  await f.answer(0, { ...respond("answer"), text: async () => { throw new TypeError("network error") } })

  assert.deepEqual(f.timers.map((timer) => timer.delay), [1000])
  assert.equal(f.reported.length, 0)
})

// Asked again, it would fail the same way for as long as the page is open.
test("an error of the page's own code is reported and not asked again", async () => {
  const f = await fixture()
  const broken = new Error("cannot draw")
  f.count({ count: 0, messages: 1 })
  f.page.list.replaceWith = () => { throw broken }
  f.answers.set("answer", f.listOf("b", "a"))

  await f.answer(0, respond("answer"))

  assert.deepEqual(f.reported, [broken])
  assert.equal(f.timers.length, 0)
  assert.equal(f.requests.length, 1)
  f.count({ count: 0, messages: 2 })
  assert.equal(f.requests.length, 2, "the next signal asks again")
})

test("a pause is dropped when the page goes", async () => {
  const f = await fixture()
  f.count({ count: 0, messages: 1 })
  await f.answer(0, respond("down", { status: 500 }))

  f.controller.disconnect()

  assert.equal(f.timers[0].cancelled, true)
})

test("a row that had the focus has it again after the swap", async () => {
  const f = await fixture({ rows: ["a", "b"] })
  f.page.active = f.page.list.rows[1].link
  f.answers.set("answer", f.listOf("c", "b", "a"))

  f.count({ count: 0, messages: 1 })
  await f.answer(0, respond("answer"))

  assert.deepEqual(f.focused.map((entry) => entry.id), ["b"])
  assert.equal(f.focused[0].options.preventScroll, true)
})

test("a focus outside the list, in the lane, is left where it is", async () => {
  const f = await fixture()
  f.page.active = { closest: () => null }
  f.answers.set("answer", f.listOf("b", "a"))

  f.count({ count: 0, messages: 1 })
  await f.answer(0, respond("answer"))

  assert.deepEqual(f.focused, [])
})

test("a list nobody told its number takes the first number it hears as news", async () => {
  const f = await fixture({ told: false })

  f.count({ count: 0, messages: 0 })

  assert.equal(f.requests.length, 1)
})

test("counts every request it sent on its element", async () => {
  const f = await fixture()
  f.count({ count: 0, messages: 1 })
  f.answers.set("answer", f.listOf("b", "a"))
  await f.answer(0, respond("answer"))

  f.hide()
  f.show()

  assert.equal(f.controller.element.dataset.conversationListLiveAsked, "2")
})
