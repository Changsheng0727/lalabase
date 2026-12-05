// What: how conversation_read_controller says what a page showed: which post,
//   when, and whether the read is the reader's own or the page's.
// Type: node:test, the real controller in a vm with a fake page, a fake
//   IntersectionObserver and a fetch that records. The browser spec
//   (spec/system/conversations_spec.rb) covers the real observer and the server.
// Why: a post that arrives in an open conversation is booked as read once it
//   stood on screen. That request was an ordinary one: it moved the session
//   clock and the presence of a person who may not be there, so a page nobody
//   sat at stayed signed in for as long as others wrote, and it counted in the
//   request budget of the address. The page now says when the post it names
//   arrived by itself (live=1), and the server treats that read as the page's.
//   A later review found the read following the sign-in redirect of an ended
//   session and taking the sign-in page for a booked read. Another found a read
//   that failed on the way (the network, a full bucket) never said again while
//   the reader sat still in front of the post.
import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { runInNewContext } from "node:vm"
import { setImmediate } from "node:timers/promises"
import * as rules from "../../../app/javascript/lib/conversation_live.js"

const source = readFileSync(new URL("../../../app/javascript/controllers/conversation_read_controller.js", import.meta.url), "utf8")
  .replace(/^import .*\n/gm, "")
  .replace("export default class", "class ReadController")

const ON_SCREEN = [{ isIntersecting: true, intersectionRatio: 1, intersectionRect: { height: 40 } }]

// An object the controller made inside the vm, as one of this realm (deepEqual
// compares prototypes, and the vm has its own Object).
const plain = (value) => JSON.parse(JSON.stringify(value))

function post(position) {
  return { dataset: { postId: `post-${position}`, position: String(position), conversationPost: "message" } }
}

const STREAM = "text/vnd.turbo-stream.html"

// What fetch hands back: by default the server's answer to a booked read.
function respond({ status = 200, type = STREAM, responseType = "basic" } = {}) {
  return {
    ok: status >= 200 && status < 300, status, type: responseType,
    headers: { get: (name) => (name === "Content-Type" ? type : null) },
    text: async () => "<turbo-stream></turbo-stream>"
  }
}

// What fetch hands back for a redirect it was told not to follow.
const REDIRECT = { status: 0, type: null, responseType: "opaqueredirect" }

// `answer` is what every request gets, or a list handed out in order (the
// last one for every request after it).
// `list` is the token of the list of the conversations the page draws (none: a
// page without a list), `onPage` whether the conversation still stands on it.
function fixture({ posts = [post(1)], read = "", answer = respond(), list = null, onPage = true } = {}) {
  const answers = [answer].flat()
  const requests = [], timers = [], said = [], heardOn = [], rendered = []
  const element = { isConnected: onPage }
  const document = {
    visibilityState: "visible",
    documentElement: { hasAttribute: () => false },
    querySelector(selector) {
      if (selector === 'meta[name="csrf-token"]') return { content: "csrf-1" }
      if (selector === "[data-conversation-list-scope]" && list) return { dataset: { conversationListScope: list } }
      return null
    },
    addEventListener() {},
    removeEventListener() {}
  }
  const window = {
    innerHeight: 800,
    location: { origin: "https://lalabase.test" },
    Turbo: { renderStreamMessage: (stream) => rendered.push(stream) }
  }
  const Controller = runInNewContext(`${source}\nReadController`, {
    Controller: class {}, ...rules, URL, URLSearchParams, Number, document, window,
    setTimeout(callback, delay) {
      const timer = { delay, callback() { timer.fired = true; return callback() } }
      timers.push(timer)
      return timer
    },
    clearTimeout(timer) { if (timer) timer.cancelled = true },
    IntersectionObserver: class {
      constructor(callback) { this.callback = callback; this.watched = [] }
      observe(element) { this.watched.push(element) }
      disconnect() { this.watched = [] }
    },
    async fetch(url, options) {
      requests.push({ url: new URL(String(url), window.location.origin), options })
      const next = answers.length > 1 ? answers.shift() : answers[0]
      if (next instanceof Error) throw next
      return next
    }
  })
  const controller = new Controller()
  controller.postTargets = posts
  controller.urlValue = "/org/o/conversations/c/read"
  controller.delayValue = 5000
  controller.readValue = read
  controller.element = element
  controller.dispatch = (name, { target, ...options }) => {
    said.push({ name, ...options })
    heardOn.push(target === document ? "document" : target === element ? "element" : target)
  }
  controller.connect()
  return {
    controller, requests, timers, said, heardOn, rendered, posts, element,
    // The newest post stands on screen, and the wait has passed.
    async shown() {
      controller.observed(ON_SCREEN)
      await this.wait()
    },
    // The wait that is pending now has passed. Returns it.
    async wait() {
      const timer = this.pending()
      timer?.callback()
      await setImmediate()
      await setImmediate()
      return timer
    },
    pending() { return timers.filter((each) => !each.cancelled && !each.fired).at(-1) }
  }
}

test("says the newest post of a page somebody opened as their own read", async () => {
  const f = fixture({ posts: [post(1), post(2)] })

  await f.shown()

  assert.equal(f.requests.length, 1)
  const [{ url, options }] = f.requests
  assert.equal(url.pathname, "/org/o/conversations/c/read")
  assert.equal(url.search, "", "nothing says the page sent this by itself")
  assert.equal(options.method, "PATCH")
  assert.equal(options.body.get("up_to"), "post-2")
  assert.equal(options.headers["X-CSRF-Token"], "csrf-1")
  assert.equal(f.controller.readValue, "post-2")
  assert.deepEqual(plain(f.said), [{ name: "read", detail: { id: "post-2", position: 2 } }])
  assert.equal(f.rendered.length, 1)
})

// Finding: both lists of the conversations draw a row under one id. The answer
// of a read drew its row into whichever list stood on the page when it came,
// in the shape of the list the read was sent from.
test("says which list the page draws, so the answer draws its row there and nowhere else", async () => {
  const f = fixture({ list: "0123456789abcdef0123456789abcdef" })

  await f.shown()

  assert.equal(f.requests.length, 1)
  assert.equal(f.requests[0].options.body.get("list_scope"), "0123456789abcdef0123456789abcdef")
  assert.equal(f.requests[0].options.body.get("up_to"), "post-1")
})

test("names no list on a page that draws none", async () => {
  const f = fixture()

  await f.shown()

  assert.equal(f.requests.length, 1)
  assert.equal(f.requests[0].options.body.has("list_scope"), false)
})

// The list beside the lane hears a booked read (conversation-list-live). When
// the conversation left the page while its read was on the way, an event on its
// element reaches nobody.
test("announces a booked read on its element, and on the document once the conversation left the page", async () => {
  const f = fixture()
  await f.shown()
  assert.deepEqual(f.heardOn, ["element"])

  const gone = fixture()
  gone.element.isConnected = false
  await gone.shown()
  assert.deepEqual(plain(gone.said), [{ name: "read", detail: { id: "post-1", position: 1 } }])
  assert.deepEqual(gone.heardOn, ["document"])
})

// Finding: this read was an ordinary request, and kept the session of a page
// nobody sat at alive for as long as others wrote.
test("says a post that arrived by itself as the page's read", async () => {
  const arrived = rules.markArrived([post(2)])[0]
  const f = fixture({ posts: [post(1), arrived], read: "post-1" })

  await f.shown()

  assert.equal(f.requests.length, 1)
  const [{ url, options }] = f.requests
  assert.equal(url.pathname, "/org/o/conversations/c/read")
  assert.equal(url.searchParams.get("live"), "1")
  assert.equal(options.method, "PATCH")
  assert.equal(options.body.get("up_to"), "post-2")
  assert.equal(options.body.has("live"), false, "in the address, where the throttle reads it without parsing a body")
  assert.deepEqual(plain(f.said), [{ name: "read", detail: { id: "post-2", position: 2 } }])
})

// What decides is the post the read names, the newest: a reply of the reader
// behind an arrived post is theirs, and so is the read up to it.
test("the read is the reader's own again once the newest post is one their own request drew", async () => {
  const arrived = rules.markArrived([post(2)])[0]
  const f = fixture({ posts: [post(1), arrived, post(3)], read: "post-1" })

  await f.shown()

  assert.equal(f.requests[0].url.search, "")
  assert.equal(f.requests[0].options.body.get("up_to"), "post-3")
})

test("says nothing for a post it said already, and nothing while the post is not on screen", async () => {
  const said = fixture({ posts: [post(1)], read: "post-1" })
  await said.shown()
  assert.equal(said.requests.length, 0)

  const below = fixture({ posts: [post(1)] })
  below.controller.observed([{ isIntersecting: false, intersectionRatio: 0, intersectionRect: { height: 0 } }])
  assert.equal(below.timers.filter((each) => !each.cancelled).length, 0)
  assert.equal(below.requests.length, 0)
})

test("a read the server refused is not remembered, so it is said again", async () => {
  const f = fixture({ answer: respond({ status: 422 }) })

  await f.shown()

  assert.equal(f.requests.length, 1)
  assert.equal(f.controller.readValue, "")
  assert.deepEqual(f.said, [])
})

// Finding: the read followed the sign-in redirect of a session that had ended.
// The sign-in page came back 200 and was taken for a booked read: the line
// "n new messages" went, the page got the sign-in markup, nothing was booked.
// On an organisation host each attempt began a new login hand-off.
test("asks as a script and follows no redirect, like the live load", async () => {
  const f = fixture()

  await f.shown()

  const [{ options }] = f.requests
  assert.equal(options.redirect, "manual")
  assert.equal(options.headers["X-Requested-With"], "XMLHttpRequest")
  assert.equal(options.headers.Accept, STREAM)
})

for (const [name, answer] of [
  ["a redirect it did not follow", respond(REDIRECT)],
  ["a session that ended (401)", respond({ status: 401 })],
  ["a page that is no Turbo stream", respond({ type: "text/html; charset=utf-8" })]
]) {
  test(`${name} is no booked read: nothing is remembered, announced or drawn`, async () => {
    const arrived = rules.markArrived([post(2)])[0]
    const f = fixture({ posts: [post(1), arrived], read: "post-1", answer })

    await f.shown()

    assert.equal(f.requests.length, 1)
    assert.equal(f.controller.readValue, "post-1")
    assert.deepEqual(f.said, [], "the line of new messages stays")
    assert.deepEqual(f.rendered, [])
  })
}

test("a read that failed on the network is no booked read, and throws nothing", async () => {
  const f = fixture({ answer: new TypeError("Failed to fetch") })

  await f.shown()

  assert.equal(f.requests.length, 1)
  assert.equal(f.controller.readValue, "")
  assert.deepEqual(f.said, [])
})

// Finding (review of #295): a read that failed on the way was said again only
// when the post moved in or out of view or the tab was switched. A reader who
// sat still kept the message unread, and the line "n new messages" stayed.
test("a read that failed on the network is said again after a pause that grows, until it is booked", async () => {
  const failed = new TypeError("Failed to fetch")
  const f = fixture({ answer: [failed, respond({ status: 429 }), respond({ status: 503 }), respond()] })

  await f.shown()
  assert.equal(f.requests.length, 1)
  assert.equal(f.pending()?.delay, 1000)

  await f.wait()
  assert.equal(f.requests.length, 2, "said again after the pause")
  assert.equal(f.pending()?.delay, 2000, "a throttle is asked again, later")

  await f.wait()
  assert.equal(f.requests.length, 3)
  assert.equal(f.pending()?.delay, 4000, "a server error is asked again, later")

  await f.wait()
  assert.equal(f.requests.length, 4)
  assert.equal(f.controller.readValue, "post-1")
  assert.deepEqual(plain(f.said), [{ name: "read", detail: { id: "post-1", position: 1 } }])
  assert.equal(f.pending(), undefined, "nothing more to say")
  for (const request of f.requests) assert.equal(request.options.body.get("up_to"), "post-1")
})

for (const [name, answer] of [
  ["a session that ended (401)", respond({ status: 401 })],
  ["a redirect it did not follow", respond(REDIRECT)],
  ["a refusal (422)", respond({ status: 422 })],
  ["a page that is no Turbo stream", respond({ type: "text/html; charset=utf-8" })]
]) {
  test(`${name} is not said again by itself: it would get the same answer`, async () => {
    const f = fixture({ answer })

    await f.shown()

    assert.equal(f.requests.length, 1)
    assert.equal(f.pending(), undefined)
  })
}

test("a failed read is not said again once the post left the screen, the tab is hidden or a newer post came", async () => {
  const left = fixture({ answer: new TypeError("Failed to fetch") })
  await left.shown()
  left.controller.observed([{ isIntersecting: false, intersectionRatio: 0, intersectionRect: { height: 0 } }])
  assert.equal(left.pending(), undefined)

  const newer = fixture({ answer: new TypeError("Failed to fetch") })
  await newer.shown()
  newer.posts.push(post(2))
  await newer.wait()
  assert.equal(newer.requests.length, 1, "the pause ends with nothing said for a post that is no longer the newest")

  const gone = fixture({ answer: new TypeError("Failed to fetch") })
  await gone.shown()
  gone.controller.disconnect()
  assert.equal(gone.pending(), undefined)
})

test("a read on its way is not said a second time for the same post", async () => {
  const f = fixture()
  f.controller.observed(ON_SCREEN)
  f.pending().callback()
  // The post moves in view again while its read is on its way.
  f.controller.arm()
  f.pending().callback()
  await setImmediate()
  await setImmediate()

  assert.equal(f.requests.length, 1)
  assert.equal(f.controller.readValue, "post-1")
})
