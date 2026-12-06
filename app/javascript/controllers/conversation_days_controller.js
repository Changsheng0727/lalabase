import { Controller } from "@hotwired/stimulus"
import { drawDayLines } from "conversation_days"

// The day lines of an open conversation: the date stands once, above the first
// post of each day, and the posts below it show the clock alone
// (conversations/_post.html.erb, shared/_day_line).
//
// Mounted on the conversation, beside conversation-live: the posts below it
// come and go (older ones on top, a reply, a live load, a post that is put in
// by its position), and every one of them brings the line of its day. Whenever
// a post arrives or leaves, the lines are drawn again over all posts of the
// page (lib/conversation_days.js). Inside one answer the server has decided
// already, so a page whose script never ran shows a line too often at worst.
//
// ⚠️ In a microtask, not in a frame: Stimulus tells of a new target before the
// browser paints, and a line that stood for one frame above a post in the
// middle of its day would be a flicker with every reply.
export default class extends Controller {
  static targets = ["post"]

  postTargetConnected() {
    this.settle()
  }

  postTargetDisconnected() {
    this.settle()
  }

  // Once per burst: an answer brings a page of posts at a time.
  settle() {
    if (this.pending) return

    this.pending = true
    queueMicrotask(() => {
      this.pending = false
      drawDayLines(this.postTargets)
    })
  }
}
