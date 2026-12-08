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
//
// ⚠️ Nothing is drawn while disconnected. Stimulus calls disconnect() before it
// disconnects the targets, so every post that leaves with the conversation asks
// for one more drawing after the timer was cleared; drawn, it would start a
// timer of up to an hour on posts no longer on the page
// (spec/javascript/controllers/conversation_after_send_controller.test.js).
export default class extends Controller {
  static targets = ["post"]

  connect() {
    this.disconnected = false
  }

  disconnect() {
    this.disconnected = true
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
    if (this.disconnected) return

    const left = drawAfterSend(this.postTargets, Date.now())
    if (left !== null) this.timer = setTimeout(() => this.draw(), left)
  }
}
