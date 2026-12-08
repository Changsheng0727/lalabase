import { Controller } from "@hotwired/stimulus"
import { drawAfterSend } from "conversation_after_send"

// The line under the reader's own newest message of an open conversation:
// "Wer bis 11:34 nicht liest, wird nach seinen Einstellungen benachrichtigt."
// (organisations/conversations/_after_send, the rule in
// lib/conversation_after_send.js).
//
// Mounted on the conversation, beside conversation-days, with every post as its
// target: whenever a post arrives or leaves (a reply, a live load, older ones on
// top) the line is drawn again over all posts, and it is drawn again at the
// moment it stops being true. A page that comes back from Turbo's cache draws
// it again on connect, against the clock of then.
//
// ⚠️ In a microtask, like conversation-days: an answer brings several posts at
// a time, and a line that stood for one frame under a message that is no longer
// the newest would be read out by a screen reader.
export default class extends Controller {
  static targets = ["post"]

  disconnect() {
    clearTimeout(this.timer)
  }

  postTargetConnected() {
    this.settle()
  }

  postTargetDisconnected() {
    this.settle()
  }

  settle() {
    if (this.pending) return

    this.pending = true
    queueMicrotask(() => {
      this.pending = false
      this.draw()
    })
  }

  draw() {
    clearTimeout(this.timer)
    const left = drawAfterSend(this.postTargets, Date.now())
    if (left !== null) this.timer = setTimeout(() => this.draw(), left)
  }
}
