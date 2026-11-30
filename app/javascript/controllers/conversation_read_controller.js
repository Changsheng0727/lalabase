import { Controller } from "@hotwired/stimulus"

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
// announced as `conversation-read:read` (detail: id, position).
export default class extends Controller {
  static targets = ["post"]
  static values = { url: String, delay: { type: Number, default: 5000 }, read: String }

  connect() {
    this.inView = false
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
    if (post !== this.newest() || !this.shown()) return

    const id = post.dataset.postId
    const token = document.querySelector('meta[name="csrf-token"]')?.content
    const response = await fetch(this.urlValue, {
      method: "PATCH",
      credentials: "same-origin",
      headers: { "X-CSRF-Token": token || "", Accept: "text/vnd.turbo-stream.html" },
      body: new URLSearchParams({ up_to: id })
    })
    if (!response.ok) return

    this.readValue = id
    // The read is booked up to this post: what the page announced as new up to
    // here has been seen (conversation-live hides its line).
    this.dispatch("read", { detail: { id, position: Number(post.dataset.position) } })
    const stream = await response.text()
    if (stream && window.Turbo) window.Turbo.renderStreamMessage(stream)
  }
}
