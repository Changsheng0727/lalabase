import { Controller } from "@hotwired/stimulus"

// Keeps an open conversation up to date without a post ever travelling on a
// stream. The stream of the conversation carries one thing: a hidden element
// with an opaque stamp (the `signal` target, replaced by
// Conversations::LiveSignal after a post commits). The page holds the stamp of
// what it shows (the `drawn` target, written by the page and by every answer
// that adds posts). A signal with another stamp means "something came": the
// controller then asks for the posts behind the newest one on the page
// (timeline?after=), through the door every reader uses, where the server asks
// the read rule again. The answer is a Turbo stream that appends the posts; the
// reply field is never part of it, so a draft and the caret stay.
//
// A signal can be missed (a socket that was down, a tab that slept). So the
// page also asks when the stream connects, when the tab is looked at again and
// when the browser is back online. Asking for nothing new costs an empty answer.
//
// A 404 means this person does not read the conversation any more: the page
// leaves, and shows what the server shows for a conversation that is not there.
export default class extends Controller {
  static targets = ["signal", "drawn"]
  static values = { url: String }

  connect() {
    this.listening = true
    this.asked = null
    this.onVisibility = () => { if (document.visibilityState === "visible") this.load() }
    this.onOnline = () => this.load()
    document.addEventListener("visibilitychange", this.onVisibility)
    window.addEventListener("online", this.onOnline)
    this.cableObserver = new MutationObserver((changes) => {
      if (changes.some(({ target }) => target.matches("turbo-cable-stream-source[connected]"))) this.load()
    })
    this.cableObserver.observe(this.element, { subtree: true, attributes: true, attributeFilter: ["connected"] })
  }

  disconnect() {
    this.listening = false
    this.cableObserver?.disconnect()
    document.removeEventListener("visibilitychange", this.onVisibility)
    window.removeEventListener("online", this.onOnline)
  }

  // A broadcast replaced the signal element.
  signalTargetConnected(element) {
    if (!this.listening || !this.hasDrawnTarget) return

    const stamp = element.dataset.stamp
    if (!stamp || stamp === this.drawnTarget.dataset.stamp || stamp === this.asked) return

    this.asked = stamp
    this.load()
  }

  // One request at a time; a signal that arrives meanwhile asks once more after it.
  async load() {
    if (!this.listening || document.documentElement.hasAttribute("data-turbo-preview")) return
    if (this.loading) {
      this.again = true
      return
    }

    this.loading = true
    try {
      const url = new URL(this.urlValue, window.location.origin)
      url.searchParams.set("after", this.newestPosition())
      url.searchParams.set("live", "1")
      const response = await fetch(url, { credentials: "same-origin", headers: { Accept: "text/vnd.turbo-stream.html" } })
      if (response.status === 404) return this.leave()
      if (response.ok) window.Turbo.renderStreamMessage(await response.text())
    } catch {
      // Offline or interrupted: the next signal, or coming back online, asks again.
    } finally {
      this.loading = false
      if (this.again) {
        this.again = false
        this.load()
      }
    }
  }

  // The position of the newest post on the page, 0 for none.
  newestPosition() {
    const posts = this.element.querySelectorAll("[data-conversation-post]")
    return posts.length ? posts[posts.length - 1].dataset.position : "0"
  }

  leave() {
    this.listening = false
    window.Turbo.visit(window.location.href, { action: "replace" })
  }
}
