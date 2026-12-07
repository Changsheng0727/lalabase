// What: the request lifecycle of conversation_live_controller: which answers it
//   applies, when it asks (again), and the line "n new messages".
// Type: node:test, the real controller in a vm with a fake page and a fetch
//   whose answers the test hands out in any order. The browser spec
//   (spec/system/conversations_spec.rb) covers the real DOM and Turbo.
// Why: the review of the live signal found answers applied to the next page,
//   a sign-in page taken for a stream, a failure never asked again, a long gap
//   loaded one page only, a reply's own echo fetched, and a line that counted
//   the last answer only. A second review found a redirect that was followed
//   to another host and asked again without end, and a line that came back
//   from Turbo's cache with a count the controller no longer held. A third
//   found a redirect taken for "no answer" (a deactivated member kept the
//   page), a line that jumped under the phone's fixed head and into the
//   history, and the read of an arrived post booked as the person's own. A
//   fourth found a lost signal that a tab looked at again did not find, a
//   pause that outlasted the network's return, an answer for a swapped list
//   never asked again, and the page's own reply marked as arrived by itself.
//   A fifth found an error of the page's own code asked again as if it were
//   the network, and a pause a throttle had grown cut short by "online".
import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { runInNewContext } from "node:vm"
import { setImmediate } from "node:timers/promises"
import * as rules from "../../../app/javascript/lib/conversation_live.js"
import { jumpTo } from "../../../app/javascript/lib/jump_to.js"

const source = readFileSync(new URL("../../../app/javascript/controllers/conversation_live_controller.js", import.meta.url), "utf8")
  .replace(/^import .*\n/gm, "")
  .replace("export default class", "class LiveController")

const STREAM = "text/vnd.turbo-stream.html"
const POSTS_TARGET = "[data-conversation-id='c'][data-conversation-view='opening'] #conversation_posts"

// An object the controller made inside the vm, as one of this realm (deepEqual
// compares prototypes, and the vm has its own Object).
const plain = (value) => JSON.parse(JSON.stringify(value))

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

function post(position, { own = false } = {}) {
  const dataset = { conversationPost: "message", position: String(position), conversationLiveStamp: `s${position}`, postId: `p${position}` }
  if (own) dataset.conversationPostOwn = "true"
  const attributes = {}
  return {
    id: `conversation_post_${position}`, dataset, style: {}, attributes, jumps: [], focused: [],
    replaceWith(other) {
      const siblings = this.parent.children
      siblings.splice(siblings.indexOf(this), 1, other)
      other.parent = this.parent
    },
    scrollIntoView(options) { this.jumps.push(options) },
    hasAttribute(name) { return name in attributes },
    setAttribute(name, value) { attributes[name] = value },
    removeAttribute(name) { delete attributes[name] },
    addEventListener(name, listener) { this[`on${name}`] = listener },
    focus(options) { this.focused.push(options) }
  }
}

function postList(...posts) {
  const list = {
    id: "conversation_posts", children: [],
    insertBefore(child, before) {
      this.children.splice(before ? this.children.indexOf(before) : this.children.length, 0, child)
      child.parent = this
    }
  }
  posts.forEach((item) => list.insertBefore(item, null))
  return list
}

// A live answer as the fake template reads it: the posts to append.
const answer = (...posts) => ({ posts })

// What fetch hands back for a redirect it was told not to follow.
const REDIRECT = { status: 0, responseType: "opaqueredirect" }

function respond(body, { status = 200, type = STREAM, responseType = "basic", newer = false } = {}) {
  return {
    ok: status >= 200 && status < 300, status, type: responseType,
    headers: { get: (name) => ({ "Content-Type": type, "X-Conversation-Newer": newer ? "1" : null })[name] ?? null },
    text: async () => body
  }
}

async function fixture({ connected = false, posts = [post(1)], signal = "s1", notice: shown = {}, head = null } = {}) {
  const requests = [], timers = [], visits = [], reported = [], answers = new Map()
  let list = postList(...posts)
  const document = events({
    visibilityState: "visible",
    documentElement: { hasAttribute: () => false },
    getElementById: (id) => (id === "conversation_posts" ? list : list.children.find((item) => item.id === id) || null),
    // The fixed head of the phone shell, when the fixture has one.
    querySelector: (selector) => (selector === ".mobile-page-head" ? head : null),
    createElement: () => ({
      content: { querySelectorAll: () => [] },
      set innerHTML(key) {
        const found = answers.get(key) || { posts: [] }
        const stream = {
          getAttribute: (name) => ({ action: "append", targets: POSTS_TARGET })[name],
          querySelector: () => ({ content: { children: found.posts } })
        }
        this.content = { querySelectorAll: () => [stream] }
      }
    })
  })
  const window = events({
    location: { href: "https://lalabase.test/org/o/conversations/c", origin: "https://lalabase.test" },
    Turbo: { visit: (url, options) => visits.push({ url, options }) }
  })
  const Controller = runInNewContext(`${source}\nLiveController`, {
    Controller: class {}, ...rules, AbortController, URL, Number, Array, Boolean, Map, String, document, window, console,
    // The real jump (lib/jump_to.js), measuring the fake page's head.
    jumpTo: (target, options) => jumpTo(target, { ...options, doc: document }),
    reportError: (error) => reported.push(error),
    setTimeout(callback, delay) { const timer = { callback, delay }; timers.push(timer); return timer },
    clearTimeout(timer) { if (timer) timer.cancelled = true },
    MutationObserver: class {
      constructor(callback) { this.callback = callback }
      observe() {}
      disconnect() { this.disconnected = true }
    },
    fetch(url, options) {
      return new Promise((resolve, reject) => requests.push({ url: new URL(url), options, resolve, reject }))
    }
  })
  const controller = new Controller()
  const notice = {
    hidden: true, textContent: "", attributes: {}, setAttribute(name, value) { this.attributes[name] = value }, ...shown
  }
  controller.element = events({
    isConnected: true,
    contains: (element) => element === list || list.children.includes(element),
    querySelector: () => (connected ? {} : null),
    querySelectorAll: (selector) => selector === POSTS_TARGET ? [list] : []
  })
  controller.urlValue = "/org/o/conversations/c/timeline"
  controller.emptyStampValue = "s0"
  controller.arrivedOneValue = "%{count} neue Nachricht"
  controller.arrivedOtherValue = "%{count} neue Nachrichten"
  controller.hasSignalTarget = true
  controller.signalTarget = { dataset: { stamp: signal } }
  controller.hasNoticeTarget = true
  controller.noticeTarget = notice
  controller.connect()
  return {
    controller, requests, timers, visits, reported, answers, document, window, notice,
    get list() { return list },
    set list(value) { list = value },
    signal(stamp) {
      controller.signalTarget.dataset.stamp = stamp
      controller.signalTargetConnected()
    },
    async answer(index, response) {
      requests[index].resolve(response)
      await setImmediate()
      await setImmediate()
    },
    shown() { return list.children.map((item) => item.dataset.position) }
  }
}

test("asks for what came since the newest post on the page when the signal changes", async () => {
  const f = await fixture()

  f.signal("s2")

  assert.equal(f.requests.length, 1)
  assert.equal(f.requests[0].url.searchParams.get("after"), "1")
  assert.equal(f.requests[0].url.searchParams.get("live"), "1")
  f.answers.set("two", answer(post(2)))
  await f.answer(0, respond("two"))
  assert.deepEqual(f.shown(), ["1", "2"])
  assert.equal(f.requests.length, 1, "the page is current: nothing more to ask")
})

test("a signal the page already shows asks nothing", async () => {
  const f = await fixture()

  f.signal("s1")

  assert.equal(f.requests.length, 0)
})

// Finding: an answer that came after the reader moved on was drawn into the next page.
test("an answer that arrives after the page went is not applied, and the request is aborted", async () => {
  const f = await fixture()
  f.signal("s2")
  const request = f.requests[0]

  f.controller.disconnect()
  f.answers.set("two", answer(post(2)))
  await f.answer(0, respond("two"))

  assert.equal(request.options.signal.aborted, true)
  assert.deepEqual(f.shown(), ["1"])
})

// Finding (fourth review): the answer was dropped, and nothing asked again:
// `asked` already named the signal, so the posts stayed missing until somebody
// wrote again.
test("an answer for a list that was swapped is not applied, and the page asks again from the list it holds now", async () => {
  const f = await fixture()
  f.signal("s2")
  const before = f.list

  f.list = postList(post(7))
  f.answers.set("two", answer(post(2)))
  await f.answer(0, respond("two"))

  assert.deepEqual(before.children.map((item) => item.dataset.position), ["1"])
  assert.deepEqual(f.shown(), ["7"])
  assert.equal(f.requests.length, 2)
  assert.equal(f.requests[1].url.searchParams.get("after"), "7")
})

// Finding: a sign-in page after a redirect was rendered as a stream.
test("an answer that is no Turbo stream is not applied", async () => {
  const f = await fixture()
  f.answers.set("two", answer(post(2)))

  f.signal("s2")
  await f.answer(0, respond("two", { type: "text/html; charset=utf-8" }))

  assert.deepEqual(f.shown(), ["1"])
  assert.equal(f.timers.length, 0, "and it is not asked again on its own")
  assert.equal(f.visits.length, 0)
})

// Finding: a member who was deactivated while their page was open is answered
// with the way to the organisation picker, not with a 404. Taken for "no
// answer", the page stayed: its messages, its reply field and its stream.
test("a redirect is neither followed nor drawn: the page leaves, and asks nothing more", async () => {
  const f = await fixture()
  f.answers.set("two", answer(post(2)))

  f.signal("s2")
  await f.answer(0, respond("two", REDIRECT))

  assert.deepEqual(f.shown(), ["1"])
  assert.equal(f.visits.length, 1)
  assert.equal(f.visits[0].url, "https://lalabase.test/org/o/conversations/c")
  assert.equal(f.visits[0].options.action, "replace")
  assert.equal(f.timers.length, 0, "no pause runs: this is no failure of the network")

  f.signal("s3")
  f.document.emit("visibilitychange")
  assert.equal(f.requests.length, 1, "a page that is leaving asks nothing more")
})

// Finding: on an organisation host the sign-in redirect of an ended session
// leads to another host. Followed, it failed like the network does, and the
// page asked again every 1 to 30 seconds, for good.
test("asks as a script and follows no redirect", async () => {
  const f = await fixture()

  f.signal("s2")

  assert.equal(f.requests[0].options.redirect, "manual")
  assert.equal(f.requests[0].options.headers["X-Requested-With"], "XMLHttpRequest")
  assert.equal(f.requests[0].options.headers.Accept, STREAM)
})

test("a session that ended is no answer, and is not asked again until the next signal", async () => {
  const f = await fixture()
  f.signal("s2")

  await f.answer(0, respond("", { status: 401, type: STREAM }))
  f.document.emit("visibilitychange")

  assert.deepEqual(f.shown(), ["1"])
  assert.equal(f.timers.length, 0, "no pause runs: this is no failure of the network")
  assert.equal(f.requests.length, 1)
  assert.equal(f.visits.length, 0, "and the page stays")

  f.signal("s3")
  assert.equal(f.requests.length, 2, "the next signal asks once more")
})

test("a 404 leaves the page", async () => {
  const f = await fixture()
  f.signal("s2")

  await f.answer(0, respond("", { status: 404 }))

  assert.equal(f.visits.length, 1)
  assert.equal(f.visits[0].options.action, "replace")
})

// Finding: a stream that connected before the controller did was never noticed.
test("asks once on connect when the stream is already connected", async () => {
  const f = await fixture({ connected: true })

  assert.equal(f.requests.length, 1)
  assert.equal(f.requests[0].url.searchParams.get("after"), "1")
})

test("asks nothing on connect while the stream is not connected yet", async () => {
  const f = await fixture()

  assert.equal(f.requests.length, 0)
})

// Finding: a failed load left `asked` on the signal and was never asked again.
test("a server error is asked again after a pause that grows", async () => {
  const f = await fixture()
  f.signal("s2")

  await f.answer(0, respond("", { status: 503 }))
  assert.equal(f.requests.length, 1)
  assert.equal(f.timers.at(-1).delay, 1000)

  f.signal("s2")
  assert.equal(f.requests.length, 1, "the pause holds while it runs")

  f.timers.at(-1).callback()
  assert.equal(f.requests.length, 2)
  await f.answer(1, respond("", { status: 502 }))
  assert.equal(f.timers.at(-1).delay, 2000)

  f.timers.at(-1).callback()
  f.answers.set("two", answer(post(2)))
  await f.answer(2, respond("two"))
  assert.deepEqual(f.shown(), ["1", "2"])
})

// Finding (fourth review): back online, the page waited for a pause the
// failures had grown to 30 s before it asked.
test("back online, a pause the network grew ends and the page asks at once", async () => {
  const f = await fixture()
  f.signal("s2")
  for (let index = 0; index < 3; index++) {
    f.requests[index].reject(new TypeError("Failed to fetch"))
    await setImmediate()
    await setImmediate()
    if (index < 2) f.timers.at(-1).callback()
  }
  const pause = f.timers.at(-1)
  assert.equal(pause.delay, 4000)
  assert.equal(f.requests.length, 3)

  f.window.emit("online")

  assert.equal(pause.cancelled, true)
  assert.equal(f.requests.length, 4)
  f.requests[3].reject(new TypeError("Failed to fetch"))
  await setImmediate()
  await setImmediate()
  assert.equal(f.timers.at(-1).delay, 1000, "the next pause starts short again")
})

// Finding (review of #295): "online" cancelled any pause, also one that 429
// answers had grown, and the page met the throttle again at once.
test("back online, a pause that a throttle grew holds", async () => {
  const f = await fixture()
  f.signal("s2")
  await f.answer(0, respond("", { status: 429 }))
  const pause = f.timers.at(-1)
  assert.equal(pause.delay, 1000)

  f.window.emit("online")

  assert.equal(pause.cancelled, undefined)
  assert.equal(f.requests.length, 1, "nothing is asked before the pause ends")
  pause.callback()
  assert.equal(f.requests.length, 2)
})

test("back online after a throttle and then the network, the page asks at once, and the next throttle waits as long as the row says", async () => {
  const f = await fixture()
  f.signal("s2")
  await f.answer(0, respond("", { status: 429 }))
  f.timers.at(-1).callback()
  f.requests[1].reject(new TypeError("Failed to fetch"))
  await setImmediate()
  await setImmediate()
  const pause = f.timers.at(-1)
  assert.equal(pause.delay, 2000)

  f.window.emit("online")

  assert.equal(pause.cancelled, true)
  assert.equal(f.requests.length, 3)
  await f.answer(2, respond("", { status: 429 }))
  assert.equal(f.timers.at(-1).delay, 4000)
})

// Finding (review of #295): every exception counted as the network, an error
// in drawing an answer included: it was asked again on a growing pause for as
// long as the page stayed open, and never showed.
test("an error of the page's own code is reported and not asked again; the next signal asks", async () => {
  const f = await fixture()
  const bug = new Error("drawing failed")
  f.controller.apply = () => { throw bug }
  f.signal("s2")

  await f.answer(0, respond("two"))

  assert.equal(f.reported.length, 1)
  assert.equal(f.reported[0], bug)
  assert.equal(f.timers.length, 0, "no pause: nothing is asked again")
  assert.equal(f.controller.request, null)

  f.signal("s3")
  assert.equal(f.requests.length, 2)
})

test("a body that breaks off on the network is asked again, and nothing is reported", async () => {
  const f = await fixture()
  f.signal("s2")
  const broken = respond("two")
  broken.text = async () => { throw new TypeError("network error") }

  await f.answer(0, broken)

  assert.equal(f.timers.at(-1)?.delay, 1000)
  assert.deepEqual(f.reported, [])
})

test("a network error is asked again; a refusal is not", async () => {
  const f = await fixture()
  f.signal("s2")

  f.requests[0].reject(new TypeError("Failed to fetch"))
  await setImmediate()
  await setImmediate()
  assert.equal(f.timers.at(-1)?.delay, 1000)

  f.timers.at(-1).callback()
  await f.answer(1, respond("", { status: 403 }))
  assert.equal(f.timers.length, 1)
  assert.equal(f.requests.length, 2)
})

// Finding: a tab that slept through more than one page of posts got one page.
test("follows an answer that says more posts stand behind it", async () => {
  const f = await fixture()
  f.signal("s4")
  f.answers.set("first", answer(post(2), post(3)))
  f.answers.set("rest", answer(post(4)))

  await f.answer(0, respond("first", { newer: true }))
  assert.equal(f.requests.length, 2)
  assert.equal(f.requests[1].url.searchParams.get("after"), "3")
  await f.answer(1, respond("rest"))

  assert.deepEqual(f.shown(), ["1", "2", "3", "4"])
  assert.equal(f.requests.length, 2)
})

// The signal the page holds can be older than the conversation (signals missed
// while the stream was down): then only the answer knows that more remain.
test("follows the answer's word that more remain, also when the page has caught up with its signal", async () => {
  const f = await fixture()
  f.signal("s3")
  f.answers.set("first", answer(post(2), post(3)))

  await f.answer(0, respond("first", { newer: true }))

  assert.equal(f.requests.length, 2)
  assert.equal(f.requests[1].url.searchParams.get("after"), "3")
})

test("an answer that added nothing ends the asking, whatever the stamps say", async () => {
  const f = await fixture()
  f.signal("s9")

  await f.answer(0, respond("nothing"))

  assert.equal(f.requests.length, 1)
})

// Finding: the page asked for the echo of its own reply.
test("the signal of one's own reply asks nothing once the reply's answer drew it", async () => {
  const f = await fixture()

  f.controller.element.emit("turbo:submit-start")
  f.signal("s2")
  assert.equal(f.requests.length, 0, "the signal waits while the reply is on its way")
  f.controller.element.emit("turbo:submit-end", { detail: { success: true } })
  assert.equal(f.requests.length, 0, "and while its answer is drawn")

  // Turbo renders the reply's answer; the controller puts the post in.
  const event = { target: { getAttribute: (name) => ({ action: "append", targets: POSTS_TARGET })[name] }, detail: {} }
  f.document.emit("turbo:before-stream-render", event)
  event.detail.render({ ...event.target, templateContent: { children: [post(2, { own: true })] } })

  assert.deepEqual(f.shown(), ["1", "2"])
  assert.equal(f.requests.length, 0)
})

test("a refused reply lets a waiting signal ask at once", async () => {
  const f = await fixture()

  f.controller.element.emit("turbo:submit-start")
  f.signal("s2")
  f.controller.element.emit("turbo:submit-end", { detail: { success: false } })

  assert.equal(f.requests.length, 1)
})

test("a reply whose answer never draws a post stops holding signals back", async () => {
  const f = await fixture()

  f.controller.element.emit("turbo:submit-start")
  f.signal("s2")
  f.controller.element.emit("turbo:submit-end", { detail: { success: true } })
  f.timers.at(-1).callback()

  assert.equal(f.requests.length, 1)
})

// Finding: a late answer moved posts behind newer ones and set the page back.
test("an answer computed for a page that has moved on is dropped and asked again from there", async () => {
  const f = await fixture()
  f.signal("s3")
  f.list.insertBefore(post(2, { own: true }), null)
  f.list.insertBefore(post(3), null)
  f.answers.set("late", answer(post(3)))

  await f.answer(0, respond("late"))

  assert.deepEqual(f.shown(), ["1", "2", "3"])
  assert.equal(f.requests.length, 2)
  assert.equal(f.requests[1].url.searchParams.get("after"), "3")
})

// Finding (fourth review): a signal the server failed to send (reported, and
// nothing more) left the stamps equal, and a tab looked at again asked
// nothing: the post stayed missing until somebody wrote again.
test("a tab that is looked at again asks once, whatever the stamps say", async () => {
  const f = await fixture()

  f.document.visibilityState = "hidden"
  f.document.emit("visibilitychange")
  assert.equal(f.requests.length, 0, "a hidden tab asks nothing")

  f.document.visibilityState = "visible"
  f.document.emit("visibilitychange")
  assert.equal(f.requests.length, 1)
  assert.equal(f.requests[0].url.searchParams.get("after"), "1")
  f.answers.set("lost", answer(post(2)))
  await f.answer(0, respond("lost"))
  assert.deepEqual(f.shown(), ["1", "2"])

  // The signal still names the older state, so the page makes sure nothing
  // more stands behind; an answer that adds nothing ends the asking.
  assert.equal(f.requests.length, 2)
  assert.equal(f.requests[1].url.searchParams.get("after"), "2")
  await f.answer(1, respond("nothing"))
  assert.equal(f.requests.length, 2)
})

test("a hidden tab asks nothing and catches up when it is looked at again", async () => {
  const f = await fixture()
  f.document.visibilityState = "hidden"

  f.signal("s2")
  assert.equal(f.requests.length, 0)

  f.document.visibilityState = "visible"
  f.document.emit("visibilitychange")
  assert.equal(f.requests.length, 1)
})

// Finding: the line counted the last answer only, and stayed after the read.
test("the line counts the messages of others across answers and goes with the read", async () => {
  const f = await fixture()
  f.signal("s2")
  f.answers.set("two", answer(post(2)))
  await f.answer(0, respond("two"))
  assert.equal(f.notice.hidden, false)
  assert.equal(f.notice.textContent, "1 neue Nachricht")
  assert.equal(f.notice.attributes.href, "#conversation_post_2")

  f.signal("s4")
  f.answers.set("three", answer(post(3, { own: true }), post(4)))
  await f.answer(1, respond("three"))
  assert.equal(f.notice.textContent, "2 neue Nachrichten")
  assert.equal(f.notice.attributes.href, "#conversation_post_2")

  f.controller.read({ detail: { position: 3 } })
  assert.equal(f.notice.textContent, "1 neue Nachricht")
  assert.equal(f.notice.attributes.href, "#conversation_post_4")

  f.controller.read({ detail: { position: 4 } })
  assert.equal(f.notice.hidden, true)
})

// Finding: the line was a plain link to "#conversation_post_<id>". The browser
// put the message at the very top of the window, under the fixed head of the
// phone shell, and the jump stood in the history: Back only scrolled.
test("a click on the line scrolls to the first new message, below the fixed head, and leaves the address alone", async () => {
  const f = await fixture({ head: { getBoundingClientRect: () => ({ bottom: 88 }) } })
  f.signal("s3")
  f.answers.set("two", answer(post(2), post(3)))
  await f.answer(0, respond("two"))
  const [, first, second] = f.list.children
  let prevented = 0

  f.controller.showArrived({ preventDefault() { prevented += 1 } })

  assert.equal(prevented, 1, "the link is not followed: no entry in the history, no hash")
  assert.deepEqual(plain(first.jumps), [{ block: "start" }])
  assert.equal(first.style.scrollMarginTop, "96px", "the head's 88 px and a gap")
  assert.deepEqual(plain(first.focused), [{ preventScroll: true }], "the keyboard goes on from the message")
  assert.equal(first.attributes.tabindex, "-1")
  first.onblur()
  assert.equal("tabindex" in first.attributes, false, "focusable for this jump only")
  assert.deepEqual(second.jumps, [])
})

test("on a desk nothing covers the top: the jump keeps its gap alone", async () => {
  const f = await fixture()
  f.signal("s2")
  f.answers.set("two", answer(post(2)))
  await f.answer(0, respond("two"))

  f.controller.showArrived({ preventDefault() {} })

  assert.equal(f.list.children[1].style.scrollMarginTop, "8px")
  assert.deepEqual(plain(f.list.children[1].jumps), [{ block: "start" }])
})

test("a click on a line that counts nothing goes nowhere", async () => {
  const f = await fixture()
  let prevented = 0

  f.controller.showArrived({ preventDefault() { prevented += 1 } })

  assert.equal(prevented, 1)
  assert.deepEqual(f.list.children[0].jumps, [])
})

// Finding: the read of a post that only arrived was an ordinary request. It
// kept the session of a page nobody sat at alive, and counted by address.
// The page marks what arrived by itself; conversation_read_controller says so.
test("a post a live answer drew is marked as arrived by itself, and a post an answer of the reader drew is not", async () => {
  const f = await fixture()
  f.signal("s3")
  f.answers.set("two", answer(post(2), post(3, { own: true })))
  await f.answer(0, respond("two"))

  assert.deepEqual(f.list.children.map((item) => rules.arrivedByItself(item)), [false, true, true])

  // Turbo renders the answer to a click on "load new" or to a reply.
  const event = { target: { getAttribute: (name) => ({ action: "append", targets: POSTS_TARGET })[name] }, detail: {} }
  f.document.emit("turbo:before-stream-render", event)
  event.detail.render({ ...event.target, templateContent: { children: [post(4)] } })

  assert.deepEqual(f.shown(), ["1", "2", "3", "4"])
  assert.equal(rules.arrivedByItself(f.list.children[3]), false, "the reader asked for this one")
})

// Finding (fourth review): a reply's answer stops after a page of posts. After
// a long gap the live answer that drew the rest drew the reply too, and marked
// it: the read of the reader's own reply went out as the page's.
test("the reply this page sent is not marked as arrived when a live answer draws it", async () => {
  const f = await fixture()
  f.controller.element.emit("turbo:submit-start")
  const fetchResponse = { header: (name) => (name === "X-Conversation-Sent" ? "p4" : null) }
  f.controller.element.emit("turbo:submit-end", { detail: { success: true, fetchResponse } })
  // The reply's answer draws a page of posts, without the reply.
  const event = { target: { getAttribute: (name) => ({ action: "append", targets: POSTS_TARGET })[name] }, detail: {} }
  f.document.emit("turbo:before-stream-render", event)
  event.detail.render({ ...event.target, templateContent: { children: [post(2)] } })

  f.signal("s4")
  f.answers.set("rest", answer(post(3), post(4, { own: true })))
  await f.answer(0, respond("rest"))

  assert.deepEqual(f.shown(), ["1", "2", "3", "4"])
  assert.deepEqual(f.list.children.map((item) => rules.arrivedByItself(item)), [false, false, true, false])
  assert.equal(f.notice.textContent, "1 neue Nachricht")
})

// A post can come twice: with the signal, and with an answer of the reader's
// own. What the reader's own answer draws is theirs, wherever it stood before.
test("a post that arrived and is then drawn again by an answer of the reader is no longer marked", async () => {
  const f = await fixture()
  f.signal("s2")
  f.answers.set("two", answer(post(2)))
  await f.answer(0, respond("two"))
  assert.equal(rules.arrivedByItself(f.list.children[1]), true)

  const event = { target: { getAttribute: (name) => ({ action: "append", targets: POSTS_TARGET })[name] }, detail: {} }
  f.document.emit("turbo:before-stream-render", event)
  event.detail.render({ ...event.target, templateContent: { children: [post(2)] } })

  assert.deepEqual(f.shown(), ["1", "2"])
  assert.equal(rules.arrivedByItself(f.list.children[1]), false)
})

// Finding: after Back, Turbo's snapshot showed "3 new messages" while the
// controller that had counted them was gone; the next arrival made it "1".
test("a page that comes back from the cache starts with the line empty", async () => {
  const f = await fixture({ notice: { hidden: false, textContent: "3 neue Nachrichten" } })

  assert.equal(f.notice.hidden, true)
  assert.equal(f.notice.textContent, "")

  f.signal("s2")
  f.answers.set("two", answer(post(2)))
  await f.answer(0, respond("two"))
  assert.equal(f.notice.textContent, "1 neue Nachricht")
})

test("an answer with only one's own post leaves the line as it was", async () => {
  const f = await fixture()
  f.signal("s2")
  f.answers.set("two", answer(post(2)))
  await f.answer(0, respond("two"))

  f.signal("s3")
  f.answers.set("own", answer(post(3, { own: true })))
  await f.answer(1, respond("own"))

  assert.equal(f.notice.textContent, "1 neue Nachricht")
})

test("disconnect lets go of every listener", async () => {
  const f = await fixture()

  f.controller.disconnect()

  for (const name of ["visibilitychange", "turbo:before-stream-render"]) assert.equal(f.document.listening(name), false, name)
  assert.equal(f.window.listening("online"), false)
  assert.equal(f.controller.element.listening("turbo:submit-start"), false)
})


test("an append for another conversation or an earlier opening never reaches this timeline", async () => {
  const f = await fixture()
  for (const selector of [POSTS_TARGET.replace("'c'", "'other'"), POSTS_TARGET.replace("'opening'", "'previous'"), null]) {
    const event = { target: { getAttribute: (name) => ({ action: "append", targets: selector })[name] }, detail: {} }
    f.document.emit("turbo:before-stream-render", event)
    assert.equal(event.detail.render, undefined)
    assert.deepEqual(f.shown(), ["1"])
  }
})

test("an append queued before the conversation disconnects cannot draw afterward", async () => {
  const f = await fixture()
  const event = { target: { getAttribute: (name) => ({ action: "append", targets: POSTS_TARGET })[name] }, detail: {} }
  f.document.emit("turbo:before-stream-render", event)
  assert.equal(typeof event.detail.render, "function")
  f.controller.disconnect()
  event.detail.render({ ...event.target, templateContent: { children: [post(2)] } })
  assert.deepEqual(f.shown(), ["1"])
})
