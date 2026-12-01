import { Controller } from "@hotwired/stimulus"
import { arrivedByItself } from "conversation_live"
import { listActionAddress } from "inbox_live"

// The list of an inbox follows the read of a conversation the lane booked: on
// conversation-read:read (the conversation in the lane says its read was booked, after the
// server answered) the list is drawn again, so the row turns read, leaves a view of the
// unread, and the counts follow, without a reload.
//
// - In the inbox of an organisation (url: the row's `row` address) one GET of that
//   address, a stream that changes nothing on the server and redraws what the 5 s timer
//   of another row redraws (the list, the count at "Ungelesen", the head of the lane). It
//   asks with the list state the page's address names now (a search typed after the lane
//   opened, the pages the endless scroll loaded), on the row's path, as the head of the
//   lane does (listActionAddress).
// - Above the organisations (no url) the event inbox-row-refresh:redraw asks the page for
//   its own redraw (all-inboxes-live#refresh): the list is not moved by the live signal
//   alone, which only shows the banner.
//
// Only after a read that follows the reader's own doing (opening the conversation,
// loading new messages, a reply). A read of a message that arrived by itself (a live
// answer drew it: the read says live=1) asks nothing: what an open conversation sends by
// itself is the page's, not the person's, and must neither keep the session alive nor
// count in the bucket of the address. The row then keeps its look until the next draw
// of the list.
//
// Asked as a script that follows no redirect, like the conversation's own requests: an
// answer that is no stream (an ended session, a row gone) is no answer, and the list stays
// as it is until the next load.
export default class extends Controller {
  static values = { url: String }

  disconnect() {
    this.request?.abort.abort()
    this.request = null
  }

  async refresh(event) {
    if (this.constructor.byItself(event?.detail?.id, document)) return
    if (!this.hasUrlValue || !this.urlValue) {
      this.dispatch("redraw")
      return
    }

    this.disconnect()
    const request = this.request = {
      abort: new AbortController(), page: window.location.href,
      list: document.getElementById("inbox_master_list"), row: this.urlValue, address: this.address()
    }
    try {
      const response = await fetch(request.address, {
        signal: request.abort.signal,
        credentials: "same-origin",
        redirect: "manual",
        headers: { Accept: "text/vnd.turbo-stream.html", "X-Requested-With": "XMLHttpRequest" }
      })
      if (!this.current(request) || !this.constructor.isStream(response)) return

      const html = await response.text()
      if (!this.current(request)) return
      // Apply the checked batch synchronously: Turbo's render queue would
      // leave another window for a lane or filter change after this check.
      const template = document.createElement("template")
      template.innerHTML = html
      const streams = Array.from(template.content.querySelectorAll("turbo-stream"), stream => document.importNode(stream, true))
      if (streams.some(stream => stream.action !== "replace")) return
      for (const stream of streams) window.Turbo.StreamActions.replace.call(stream)
    } catch {
      return
    } finally {
      if (this.request === request) {
        this.request = null
        if (request.retry) await this.refresh()
      }
    }
  }

  current(request) {
    if (this.request !== request || !this.element.isConnected || this.urlValue !== request.row ||
        window.location.href !== request.page || document.getElementById("inbox_master_list") !== request.list) return false
    if (this.address() === request.address) return true

    // Endless scrolling advanced within the same lane and list. The read is
    // already booked and will emit no second event: ask for the new range.
    request.retry = true
    return false
  }

  // The row's address with the list state of the page as it stands now.
  address() {
    return listActionAddress(window.location.href, this.urlValue, document.getElementById("inbox_master_list"),
                             { keep: ["notification"] })
  }

  // Whether the post the read went up to arrived by itself (conversation-live marked it).
  static byItself(id, root) {
    if (!id) return false
    return arrivedByItself(root.getElementById(`conversation_post_${id}`))
  }

  // A successful answer in the stream format. Pure, for node:test.
  static isStream(response) {
    if (!response || !response.ok || response.type === "opaqueredirect") return false
    return String(response.headers?.get?.("Content-Type") || "").includes("text/vnd.turbo-stream.html")
  }
}
