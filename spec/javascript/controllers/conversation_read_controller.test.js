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
//   session and taking the sign-in page for a booked read.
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

function fixture({ posts = [post(1)], read = "", answer = respond() } = {}) {
  const requests = [], timers = [], said = [], rendered = []
  const document = {
    visibilityState: "visible",
    documentElement: { hasAttribute: () => false },
    querySelector: () => ({ content: "csrf-1" }),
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
    setTimeout(callback, delay) { const timer = { callback, delay }; timers.push(timer); return timer },
    clearTimeout(timer) { if (timer) timer.cancelled = true },
    IntersectionObserver: class {
      constructor(callback) { this.callback = callback; this.watched = [] }
      observe(element) { this.watched.push(element) }
      disconnect() { this.watched = [] }
    },
    async fetch(url, options) {
      requests.push({ url: new URL(String(url), window.location.origin), options })
      if (answer instanceof Error) throw answer
      return answer
    }
  })
  const controller = new Controller()
  controller.postTargets = posts
  controller.urlValue = "/org/o/conversations/c/read"
  controller.delayValue = 5000
  controller.readValue = read
  controller.dispatch = (name, options) => said.push({ name, ...options })
  controller.connect()
  return {
    controller, requests, timers, said, rendered, posts,
    // The newest post stands on screen, and the wait has passed.
    async shown() {
      controller.observed(ON_SCREEN)
      const timer = timers.filter((each) => !each.cancelled).at(-1)
      timer?.callback()
      await setImmediate()
      await setImmediate()
    }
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
