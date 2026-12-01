import { Controller } from "@hotwired/stimulus"
import { announce, arrivals, markArrived, mergePosts, newestPost, noticeText, retryable, unseenAfter } from "conversation_live"

// Keeps an open conversation up to date without a post ever travelling on a
// stream. The stream of the conversation (Conversations::LiveChannel, which
// asks the read rule before it streams) carries one thing: a hidden element
// with an opaque stamp (the `signal` target, replaced by
// Conversations::LiveSignal after a post commits). Every post on the page
// carries the stamp of its own position, so the newest post is the stamp of
// what the page shows, whichever answer drew it. A signal with another stamp
// means "something came": the controller asks for the posts behind the newest
// one on the page (timeline?after=&live=1), through the door every reader
// uses, where the server asks the read rule again. The reply field is never
// part of the answer, so a draft and the caret stay.
//
// Rules (the pure ones live in lib/conversation_live.js):
// * One request at a time. It is aborted when the page goes, and its answer is
//   applied only to the page that asked, as a Turbo stream and not as anything
//   else. An answer computed from a page that has moved on meanwhile is
//   dropped and asked again.
// * The page asks as a script (X-Requested-With) and follows no redirect. A
//   session that ended is answered 401, and that is no answer: nothing is
//   drawn and nothing is asked again until the next signal. Followed, the way
//   to the sign-in page of an organisation host (session/start, then the main
//   host) ended as a cross-origin failure that looked like a network error,
//   and was asked again without end, each round with a new hand-off cookie.
// * A redirect is not drawn either, and it means this page is no longer what
//   the server shows here: the page leaves, as for a 404, and the visit takes
//   the redirect as a page does. A member who was deactivated is answered
//   that way (to the organisation picker, in front of every controller of an
//   organisation); until 2026-11-30 a redirect was "no answer", and such a
//   page kept its messages, its reply field and its stream.
// * Posts go into the list by position, from every answer (also a reply's and
//   "load new"): Turbo's append would put a late one behind newer posts.
// * While a reply is on its way, signals wait for its answer: the signal of
//   one's own post is its echo, and the answer draws it.
// * A signal can be missed (a socket that was down, a tab that slept), or lost
//   on its way (the server reports a broadcast that failed and sends nothing
//   more, Conversations::LiveSignal). So the page also asks, whatever the
//   stamps say, when the stream (re)connects, also when that happened before
//   this controller connected, when the browser is back online, and when the
//   tab is looked at again. A hidden tab asks nothing. After an answer that
//   refused (a session that ended), only a signal or a reconnect asks again.
// * A failed request is asked again with a growing pause (timeout, throttle,
//   server error, network); an answer that says more posts stand behind it
//   (X-Conversation-Newer) is followed until it has them. Back online, a pause
//   that the network grew ends, and the page asks at once; a pause that a
//   throttle or a server error grew holds. Only a failure of the network or
//   of the server is asked again: an error of this page's own code (drawing
//   an answer) is reported, and asking again would only repeat and hide it.
// * The line "n new messages" counts the messages of others that live answers
//   brought, across answers, and leads to the first of them. It shrinks once
//   the read is booked up to them (conversation-read:read). The count lives in
//   this controller alone, so a page that comes back (Turbo's cached snapshot
//   after Back, a preview) starts with the line empty, whatever it showed when
//   the snapshot was taken. A click scrolls (showArrived): the address stays.
// * What a live answer drew arrived by itself, and is marked so (markArrived).
//   The read of such a post is the page's, not the person's
//   (conversation_read_controller says live=1): it keeps no session alive.
//   Not the reply this page sent (its answer names it, X-Conversation-Sent):
//   a reply's answer stops after a page of posts, a live answer draws the
//   rest, and the reply among them is the person's own doing.
//
// A 404 means this person does not read the conversation any more: the page
// leaves, and shows what the server shows for a conversation that is not there.
const POSTS = "conversation_posts"
const STREAM = "text/vnd.turbo-stream.html"
const CONNECTED = "turbo-cable-stream-source[connected]"
const NEWER = "X-Conversation-Newer"
// On the answer to a reply: the id of the post it wrote.
const SENT = "X-Conversation-Sent"
const FIRST_RETRY_MS = 1000
const LAST_RETRY_MS = 30_000
// How long a sent reply holds signals back while its answer is on the way
const ANSWER_WAIT_MS = 3000
// The room a message keeps above itself when the line leads to it
const JUMP_GAP_PX = 8

// A request that failed on the network (fetch, or reading the body), as
// opposed to an error of this controller's own code.
class Unreachable extends Error {}

async function overTheNetwork(step) {
  try {
    return await step()
  } catch (error) {
    if (error?.name === "AbortError") throw error
    throw new Unreachable(String(error?.message || error), { cause: error })
  }
}

// How much of the top of the window the fixed head of the phone shell covers
// (layouts/_mobile_header, pinned there below 1024 px). Nothing on a desk,
// where that head is not drawn and has no box.
function coveredAbove() {
  const head = document.querySelector(".mobile-page-head")
  return head ? Math.max(head.getBoundingClientRect().bottom, 0) : 0
}

export default class extends Controller {
  static targets = ["signal", "notice"]
  static values = { url: String, emptyStamp: String, arrivedOne: String, arrivedOther: String }

  connect() {
    this.listening = true
    this.request = null
    this.retryTimer = null
    this.retryDelay = FIRST_RETRY_MS
    // What grew the pending pause ("network" or "answer"), and whether an
    // answer (a throttle, a server error) failed since the last success.
    this.pausedBy = null
    this.pushedBack = false
    this.stale = false
    this.asked = null
    this.replying = false
    this.refused = false
    // The posts this page sent whose answer did not draw them yet.
    this.sent = new Set()
    this.announced = []
    // The markup may come from a snapshot that still shows a count nobody holds.
    this.showNotice()
    this.onVisibility = () => this.lookedAt()
    this.onOnline = () => this.backOnline()
    this.onStreamRender = (event) => this.takeAppend(event)
    this.onSubmitStart = () => this.replyStarted()
    this.onSubmitEnd = (event) => this.replyEnded(event)
    document.addEventListener("visibilitychange", this.onVisibility)
    window.addEventListener("online", this.onOnline)
    document.addEventListener("turbo:before-stream-render", this.onStreamRender)
    this.element.addEventListener("turbo:submit-start", this.onSubmitStart)
    this.element.addEventListener("turbo:submit-end", this.onSubmitEnd)
    this.cableObserver = new MutationObserver((changes) => {
      if (changes.some(({ target }) => target.matches(CONNECTED))) this.reconcile()
    })
    this.cableObserver.observe(this.element, { subtree: true, attributes: true, attributeFilter: ["connected"] })
    // Subscribed before this controller connected (a module that loaded late):
    // that change was never observed, and a post may have come in between.
    if (this.element.querySelector(CONNECTED)) this.reconcile()
  }

  disconnect() {
    this.listening = false
    this.cancel()
    clearTimeout(this.replyTimer)
    this.cableObserver?.disconnect()
    document.removeEventListener("visibilitychange", this.onVisibility)
    window.removeEventListener("online", this.onOnline)
    document.removeEventListener("turbo:before-stream-render", this.onStreamRender)
    this.element.removeEventListener("turbo:submit-start", this.onSubmitStart)
    this.element.removeEventListener("turbo:submit-end", this.onSubmitEnd)
  }

  // A broadcast replaced the signal element.
  signalTargetConnected() {
    this.check()
  }

  // conversation-read booked the read up to a post: what was announced up to
  // there has been seen.
  read(event) {
    const position = Number(event.detail?.position)
    if (!Number.isFinite(position)) return

    this.announced = unseenAfter(this.announced, position)
    this.showNotice()
  }

  // Asks when the page is behind the signal, or when a missed signal is
  // possible (stale), and only when the page can take the answer.
  check() {
    if (!this.ready()) return
    if (this.request || this.retryTimer) return
    if (this.stale || this.behind()) this.load()
  }

  // A missed signal is possible: ask once, whatever the stamps say.
  reconcile() {
    this.stale = true
    this.check()
  }

  // The tab was shown or hidden. Looked at again, it asks once: a signal that
  // was lost on its way left the stamps equal, and only asking finds the post.
  // Not after an answer that refused (a session that ended): a person
  // switching tabs would ask again and again for the same 401.
  lookedAt() {
    if (document.visibilityState === "visible" && !this.refused) this.reconcile()
    else this.check()
  }

  // The browser is back online. A pause that a failure on the network grew
  // (up to 30 s) would still hold: it ends, and the page asks at once. A pause
  // that an answer grew (a throttle, a server error) holds: the network coming
  // back says nothing about the server, and asking at once would meet the
  // throttle again. Its length stays too, so a throttle met next waits as long
  // as the failures in a row say; after network failures alone it starts short.
  backOnline() {
    if (this.retryTimer && this.pausedBy === "network") {
      clearTimeout(this.retryTimer)
      this.retryTimer = null
      if (!this.pushedBack) this.retryDelay = FIRST_RETRY_MS
    }
    this.reconcile()
  }

  ready() {
    return this.listening && this.element.isConnected && !this.replying &&
      document.visibilityState !== "hidden" && !document.documentElement.hasAttribute("data-turbo-preview")
  }

  behind() {
    const signal = this.signalStamp()
    return Boolean(signal) && signal !== this.drawnStamp() && signal !== this.asked
  }

  async load() {
    const request = this.request = { abort: new AbortController(), after: this.newestPosition(), list: this.list() }
    this.stale = false
    this.asked = this.signalStamp()
    // What made the request fail, when it is worth asking again: "answer" or "network".
    let failed = null
    try {
      const url = new URL(this.urlValue, window.location.origin)
      url.searchParams.set("after", request.after)
      url.searchParams.set("live", "1")
      const response = await overTheNetwork(() => fetch(url, {
        signal: request.abort.signal, credentials: "same-origin", redirect: "manual",
        headers: { Accept: STREAM, "X-Requested-With": "XMLHttpRequest" }
      }))
      if (!this.current(request)) return
      // A redirect was not followed and is nothing to draw: the server shows
      // something else at this address now, so the page leaves. (A session
      // that ended answers 401 instead: not ok, no reason to leave, and not
      // asked again.)
      if (response.type === "opaqueredirect") return this.leave()
      if (response.status === 404) return this.leave()
      if (!response.ok) {
        failed = retryable(response.status) ? "answer" : null
        this.refused = !failed
        return
      }
      if (!(response.headers.get("Content-Type") || "").startsWith(STREAM)) {
        this.refused = true
        return
      }

      const html = await overTheNetwork(() => response.text())
      if (!this.current(request)) return
      // An answer to a page that has moved on (a reply's answer drew posts
      // meanwhile) would set the reply form back: ask again from where it stands.
      if (this.newestPosition() !== request.after) {
        this.stale = true
        return
      }

      const added = this.apply(html)
      this.refused = false
      this.retryDelay = FIRST_RETRY_MS
      this.pushedBack = false
      if (added > 0 && (response.headers.get(NEWER) === "1" || this.signalStamp() !== this.drawnStamp())) this.stale = true
    } catch (error) {
      if (error?.name === "AbortError") return
      // A bug of this page, not a failure on the way: asked again, it would
      // fail the same way on a growing pause for as long as the page is open,
      // in the person's request budget, and never show. It is reported, and
      // the next signal asks again.
      if (!(error instanceof Unreachable)) return reportError(error)
      if (!this.current(request)) return
      failed = "network"
    } finally {
      if (this.request === request) {
        this.request = null
        if (failed) this.retry(failed)
        else this.check()
      }
    }
  }

  // Whether the answer to `request` is still this page's to apply. An answer
  // for a list that was swapped meanwhile (a morph, a redraw) is dropped, and
  // the page asks again from the list it holds now: `asked` already names the
  // signal, so nothing else would ask, and the posts would stay missing until
  // somebody wrote again.
  current(request) {
    if (this.request !== request || !this.listening || !this.element.isConnected) return false
    if (this.list() === request.list) return true
    if (this.list()) this.stale = true
    return false
  }

  // Asks again after a pause that grows with every failure in a row. `cause`
  // says what grew it: "network" or "answer" (see backOnline).
  retry(cause) {
    this.asked = null
    this.stale = true
    this.pausedBy = cause
    if (cause === "answer") this.pushedBack = true
    this.retryTimer = setTimeout(() => {
      this.retryTimer = null
      this.check()
    }, this.retryDelay)
    this.retryDelay = Math.min(this.retryDelay * 2, LAST_RETRY_MS)
  }

  cancel() {
    this.request?.abort.abort()
    this.request = null
    clearTimeout(this.retryTimer)
    this.retryTimer = null
  }

  // Applies a live answer at once, inside this page: its posts by position,
  // its other replacements and removals as Turbo would. Returns the number of
  // posts that were new to the page.
  apply(html) {
    const template = document.createElement("template")
    template.innerHTML = html
    let added = []
    for (const stream of template.content.querySelectorAll("turbo-stream")) {
      const action = stream.getAttribute("action")
      const content = stream.querySelector("template")?.content
      for (const element of this.streamTargets(stream)) {
        if (action === "append" && element === this.list() && content) {
          added = added.concat(mergePosts(element, Array.from(content.children)))
        } else if (action === "remove") element.remove()
        else if (action === "replace" && content) element.replaceWith(content.cloneNode(true))
      }
    }
    // Nobody asked for these: the read of one is the page's (conversation-read).
    // The reply this page sent is no such post, whichever answer draws it.
    markArrived(added.filter((post) => !this.sent.delete(post.dataset.postId)))
    this.announced = announce(this.announced, arrivals(added))
    this.showNotice()
    return added.length
  }

  // Every append to the list, from any answer that Turbo renders (a reply's,
  // "load new"), goes in by position too.
  takeAppend(event) {
    const stream = event.target
    if (stream?.getAttribute?.("action") !== "append" || !this.streamTargets(stream).includes(this.list())) return

    event.detail.render = (element) => {
      // Turbo can queue this render across a lane replacement. Check ownership
      // again at rendering time, including when the same conversation reopened.
      if (!this.listening || !this.element.isConnected || !this.streamTargets(element).includes(this.list())) return
      const list = this.list()
      const drawn = list ? mergePosts(list, Array.from(element.templateContent.children)) : []
      // A reply this page sent that its own answer drew: nothing left to keep.
      for (const post of drawn) this.sent.delete(post.dataset.postId)
      this.drew()
    }
  }

  streamTargets(stream) {
    const selector = stream.getAttribute("targets")
    return selector ? Array.from(this.element.querySelectorAll(selector)) : []
  }

  // Posts were drawn by an answer Turbo rendered. A reply's answer ends the wait.
  drew() {
    if (this.replying === "answer") return this.replyDone()
    this.check()
  }

  replyStarted() {
    clearTimeout(this.replyTimer)
    this.replying = "sending"
  }

  replyEnded(event) {
    if (!event.detail?.success) return this.replyDone()

    // Drawn by a live answer after all (the reply's answer stopped short of
    // it), it is still not a post that arrived by itself.
    const sent = event.detail.fetchResponse?.header?.(SENT)
    if (sent) this.sent.add(sent)
    this.replying = "answer"
    clearTimeout(this.replyTimer)
    this.replyTimer = setTimeout(() => this.replyDone(), ANSWER_WAIT_MS)
  }

  replyDone() {
    clearTimeout(this.replyTimer)
    this.replying = false
    this.check()
  }

  showNotice() {
    if (!this.hasNoticeTarget) return

    const link = this.noticeTarget
    const first = this.announced[0]
    if (!first) {
      link.hidden = true
      link.textContent = ""
      return
    }
    link.textContent = noticeText(this.announced.length, { one: this.arrivedOneValue, other: this.arrivedOtherValue })
    link.setAttribute("href", `#${first.id}`)
    link.hidden = false
  }

  // A click on the line: to the first message it counts, by scrolling, and
  // the address stays as it is. As a plain link to "#conversation_post_<id>"
  // the jump stood in the history (Back then scrolled, and did not leave the
  // conversation), and the browser put the message at the very top of the
  // window, where the fixed head of the phone shell covered its first lines.
  showArrived(event) {
    event.preventDefault()
    const first = this.announced[0]
    const post = first ? document.getElementById(first.id) : null
    if (!post || !this.element.contains(post)) return

    post.style.scrollMarginTop = `${coveredAbove() + JUMP_GAP_PX}px`
    post.scrollIntoView({ block: "start" })
    // The keyboard and a screen reader go on from the message, as they did
    // from the target of the link. Focusable for this jump only: left in
    // place, the message would take the focus of every click inside it.
    if (!post.hasAttribute("tabindex")) {
      post.setAttribute("tabindex", "-1")
      post.addEventListener("blur", () => post.removeAttribute("tabindex"), { once: true })
    }
    post.focus({ preventScroll: true })
  }

  list() {
    const list = document.getElementById(POSTS)
    return list && this.element.contains(list) ? list : null
  }

  newest() {
    const list = this.list()
    return list ? newestPost(Array.from(list.children)) : null
  }

  // The position of the newest post on the page, "0" for none.
  newestPosition() {
    return this.newest()?.dataset.position || "0"
  }

  // The stamp of what the page shows: of its newest post, or of none.
  drawnStamp() {
    return this.newest()?.dataset.conversationLiveStamp || this.emptyStampValue
  }

  signalStamp() {
    return this.hasSignalTarget ? this.signalTarget.dataset.stamp : null
  }

  leave() {
    this.listening = false
    this.cancel()
    window.Turbo.visit(window.location.href, { action: "replace" })
  }
}
