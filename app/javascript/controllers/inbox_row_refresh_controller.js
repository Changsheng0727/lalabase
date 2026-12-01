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

  async refresh(event) {
    if (this.constructor.byItself(event?.detail?.id, document)) return
    if (!this.hasUrlValue || !this.urlValue) {
      this.dispatch("redraw")
      return
    }

    let response
    try {
      response = await fetch(this.address(), {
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
