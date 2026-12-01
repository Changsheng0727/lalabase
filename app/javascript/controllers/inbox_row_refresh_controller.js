import { Controller } from "@hotwired/stimulus"

// The row of a conversation in the list of an organisation's inbox follows the read the
// lane booked: on conversation-read:read (the conversation in the lane says its read was
// booked, after the server answered), it asks once for the row drawn again (GET of the
// row's own address, a stream that changes nothing on the server) and lets Turbo put it
// in place. Above the organisations the page's live signal redraws the list instead.
//
// Asked as a script that follows no redirect, like the conversation's own requests: an
// answer that is no stream (an ended session, a row gone) is no answer, and the row stays
// as it is until the next load.
export default class extends Controller {
  static values = { url: String }

  async refresh() {
    if (!this.urlValue) return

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

  // A successful answer in the stream format. Pure, for node:test.
  static isStream(response) {
    if (!response || !response.ok || response.type === "opaqueredirect") return false
    return String(response.headers?.get?.("Content-Type") || "").includes("text/vnd.turbo-stream.html")
  }
}
