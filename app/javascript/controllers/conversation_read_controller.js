import { Controller } from "@hotwired/stimulus"
import { arrivedByItself, retryable } from "conversation_live"

// Says what a page of a conversation showed. Opening a conversation reads
// nothing: the server books a read only up to the post this controller names
// (PATCH read with up_to), and it names the newest post on the page only after
// that post has stood on screen, in a visible tab, for `delay` milliseconds.
// So a page that was fetched but never looked at (a prefetch, a preview from
// the cache, a tab in the background) reads nothing, and a post below the fold
// is not read before somebody scrolls to it.
//
// The posts are the `post` targets, in the order of the page; the newest is the
// last one. When posts are added (a reply, "load new", older ones on top) the
// watch starts again for the post that is the newest then. `read` holds the id
// that was said last, so the same post is never said twice. A booked read is
// announced as `conversation-read:read` (detail: id, position), on the document
// when the conversation left the page meanwhile: the list beside the lane
// still has to hear it (conversation-list-live).
//
// The answer of a read draws the row of the conversation in the list beside
// the lane. The read says which list that is: the token the page wrote on the
// list it draws (data-conversation-list-scope, `list_scope`), read when the
// read is sent. The answer draws into the list with that token and into no
// other. Until 2026-12-05 it named the row by its id alone, and an answer that
// came after the reader had gone on to the other list of the conversations
// drew its row there, in the shape of the list it was asked from. A page
// without a list (the conversation's own page) names none and gets no row.
//
// The read of a post that arrived by itself (a live answer drew it,
// conversation_live_controller marks it) is the page's request, and says so
// in its address (live=1): the page showed the post, which does not say that
// anybody sat in front of it. The server books that read like every read, and
// leaves the session clock and the presence alone for it, and counts it per
// person instead of per address. Until 2026-11-30 it was an ordinary request:
// a conversation left open in a visible tab stayed signed in for as long as
// others wrote. The read of what the reader opened or asked for (the page, a
// reply's answer, "load new") is theirs, as before.
//
// A read that was not booked because the way failed (the network, a timeout,
// a throttle, a server error) is said again after a pause that grows, for as
// long as the post is the newest and stands on screen. Until 2026-11-30 it
// was said again only when the post moved in or out of view or the tab was
// switched: a reader who sat still in front of a message whose read met a
// full bucket kept it unread, and the line "n new messages" stayed. A session
// that ended (401), a redirect and every other refusal are not asked again
// that way: they would get the same answer.
const STREAM = "text/vnd.turbo-stream.html"
// The list of the conversations on the page, which names itself
// (ConversationsHelper#conversation_list_scope).
const LIST = "[data-conversation-list-scope]"
const FIRST_RETRY_MS = 1000
const LAST_RETRY_MS = 30_000

// Whether the server booked the read: its own answer, 2xx and a Turbo stream.
// The page asks as a script (X-Requested-With) and follows no redirect, as the
// live load does: a session that ended is answered 401, and a redirect (the
// way to the sign-in page, on an organisation host through the login hand-off)
// stays an answer that is not ok. Until 2026-11-30 the read followed it: on
// the main host the sign-in page came back 200, was taken for a booked read
// (the line "n new messages" went, nothing was booked) and was rendered into
// the page; on an organisation host every attempt began a new hand-off and
// ended in a cross-origin failure nothing caught. Not booked, the read is not
// remembered, and is said again the next time the post stands on screen.
function booked(response) {
  return response.ok && (response.headers.get("Content-Type") || "").startsWith(STREAM)
}

export default class extends Controller {
  static targets = ["post"]
  static values = { url: String, delay: { type: Number, default: 5000 }, read: String }

  connect() {
    this.inView = false
    this.saying = null
    this.retryDelay = FIRST_RETRY_MS
    this.observer = new IntersectionObserver((entries) => this.observed(entries), { threshold: [0, 0.25, 0.5, 0.75, 1] })
    this.visibilityChanged = () => this.arm()
    document.addEventListener("visibilitychange", this.visibilityChanged)
    this.watch()
  }

  disconnect() {
    clearTimeout(this.timer)
    this.observer?.disconnect()
    this.observer = null
    document.removeEventListener("visibilitychange", this.visibilityChanged)
  }

  postTargetConnected() {
    if (this.observer) this.watch()
  }

  // Watches the newest post, and only that one.
  watch() {
    clearTimeout(this.timer)
    this.retryDelay = FIRST_RETRY_MS
    this.observer.disconnect()
    this.inView = false
    const newest = this.newest()
    if (newest) this.observer.observe(newest)
  }

  newest() {
    return this.postTargets[this.postTargets.length - 1]
  }

  // On screen: half of the post, or, for a post taller than the window, half
  // a window of it.
  observed(entries) {
    this.inView = entries.some((entry) => entry.isIntersecting &&
      (entry.intersectionRatio >= 0.5 || entry.intersectionRect.height >= window.innerHeight / 2))
    this.arm()
  }

  // Starts the wait when the newest post is on screen in a visible tab and was
  // not said yet; anything else stops it.
  arm() {
    clearTimeout(this.timer)
    const newest = this.newest()
    if (!newest || !this.shown() || newest.dataset.postId === this.readValue) return

    this.timer = setTimeout(() => this.say(newest), this.delayValue)
  }

  shown() {
    return this.inView && document.visibilityState === "visible" &&
      !document.documentElement.hasAttribute("data-turbo-preview")
  }

  async say(post) {
    const id = post.dataset.postId
    if (post !== this.newest() || !this.shown() || id === this.readValue || this.saying === id) return

    const token = document.querySelector('meta[name="csrf-token"]')?.content
    const said = { up_to: id }
    const list = document.querySelector(LIST)?.dataset.conversationListScope
    if (list) said.list_scope = list
    let response
    this.saying = id
    try {
      response = await fetch(this.address(post), {
        method: "PATCH",
        credentials: "same-origin",
        redirect: "manual",
        headers: { "X-CSRF-Token": token || "", Accept: STREAM, "X-Requested-With": "XMLHttpRequest" },
        body: new URLSearchParams(said)
      })
    } catch {
      return this.again(post)
    } finally {
      this.saying = null
    }
    if (!booked(response)) {
      if (retryable(response.status)) this.again(post)
      return
    }

    this.retryDelay = FIRST_RETRY_MS
    this.readValue = id
    // The read is booked up to this post: what the page announced as new up to
    // here has been seen (conversation-live hides its line).
    this.dispatch("read", {
      target: this.element.isConnected ? this.element : document,
      detail: { id, position: Number(post.dataset.position) }
    })
    const stream = await response.text()
    if (stream && window.Turbo) window.Turbo.renderStreamMessage(stream)
  }

  // Says the read of `post` again after a pause that grows with every failure
  // in a row, while it is still the newest post on screen in a visible tab and
  // the controller is connected. A move in or out of view starts the wait
  // over (arm), and the pause keeps its length.
  again(post) {
    if (!this.observer || post !== this.newest() || !this.shown()) return

    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.say(post), this.retryDelay)
    this.retryDelay = Math.min(this.retryDelay * 2, LAST_RETRY_MS)
  }

  // Where the read up to this post is booked: the page's own request when the
  // post arrived by itself. In the address, not in the body: the throttle
  // reads it there without parsing anything.
  address(post) {
    const url = new URL(this.urlValue, window.location.origin)
    if (arrivedByItself(post)) url.searchParams.set("live", "1")
    return url
  }
}
