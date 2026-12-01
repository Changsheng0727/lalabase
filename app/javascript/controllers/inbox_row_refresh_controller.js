import { Controller } from "@hotwired/stimulus"
import { arrivedByItself } from "conversation_live"

// The row of a conversation in the list of an organisation's inbox follows the read the
// lane booked: on conversation-read:read (the conversation in the lane says its read was
// booked, after the server answered), it asks once for the row drawn again (GET of the
// row's own address, a stream that changes nothing on the server) and lets Turbo put it
// in place. Above the organisations the page's live signal redraws the list instead.
//
// Only after a read that follows the reader's own doing (opening the conversation,
// loading new messages, a reply). A read of a message that arrived by itself (a live
// answer drew it: the read says live=1) asks nothing: what an open conversation sends by
// itself is the page's, not the person's, and must neither keep the session alive nor
// count in the bucket of the address. The row then keeps its look until the next draw
// of the list.
//
// Asked as a script that follows no redirect, like the conversation's own requests: an
// answer that is no stream (an ended session, a row gone) is no answer, and the row stays
// as it is until the next load.
export default class extends Controller {
  static values = { url: String }

  async refresh(event) {
    if (!this.urlValue || this.constructor.byItself(event?.detail?.id, document)) return

    let response
    try {
      response = await fetch(this.urlValue, {
        credentials: "same-origin",
        redirect: "manual",
        headers: { Accept: "text/vnd.turbo-stream.html", "X-Requested-With": "XMLHttpRequest" }
      })
    } catch {
      return
    }
    if (!this.constructor.isStream(response)) return

    const stream = await response.text()
    if (stream && window.Turbo) window.Turbo.renderStreamMessage(stream)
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
