import { Controller } from "@hotwired/stimulus"

// The question before typed text is lost in the lane of an inbox (while conversations are
// switched on). A field of the lane marked [data-lane-draft] (the form that starts a
// conversation, the reply field of a conversation) holding text that was not sent is a
// draft. Before anything replaces or shuts the lane, the page asks (window.confirm, a
// translated sentence); "no" keeps the lane and the text as they are, "yes" discards the
// text and lets the action go on:
//
// - a click that loads another thing into the lane (a row, "+ Nachricht") or shuts it
//   (the ✕): heard in the capture phase on the page, before Turbo and the lane's own
//   controllers see the click;
// - every visit of a whole page (a status tab, a filter, the type chip, a row that leaves
//   for its full view, the way to the full view, the sidebar): turbo:before-visit;
// - Escape, which shuts the lane (layout-toggle): while the lane holds a draft, Escape is
//   this controller's (ownsEscape, lib/escape_owner.js), so the lane does not shut by
//   itself; this controller asks, and "yes" shuts the lane through its ✕. A menu or a
//   dialog that is open takes Escape first.
//
// Discarding empties the fields: the ✕ only hides the lane, and a hidden draft would ask
// again at the next click. A form sent from the lane is no loss: the address it leads to
// (the form's answer is a visit, turbo-action advance) is not asked about, until the lane
// has loaded that answer. Not covered, on purpose: Back, a reload and closing the tab.
export default class extends Controller {
  static values = { question: String }

  // What loads another thing into the lane or shuts it when clicked. Visits of a whole
  // page are heard as turbo:before-visit.
  static LEAVES = ['a[data-turbo-frame="ticket_pane"]', "[data-lane-close]"].join(", ")

  // How long a form sent from the lane may take before its visit is asked about again.
  static SENT_FOR_MS = 10000

  connect() {
    this.onVisit = this.visit.bind(this)
    this.onKeydown = this.escape.bind(this)
    this.onSubmitStart = this.submitStart.bind(this)
    this.onFrameLoad = this.frameLoad.bind(this)
    document.addEventListener("turbo:before-visit", this.onVisit)
    window.addEventListener("keydown", this.onKeydown, true)
    this.element.addEventListener("turbo:submit-start", this.onSubmitStart)
    this.element.addEventListener("turbo:frame-load", this.onFrameLoad)
  }

  disconnect() {
    document.removeEventListener("turbo:before-visit", this.onVisit)
    window.removeEventListener("keydown", this.onKeydown, true)
    this.element.removeEventListener("turbo:submit-start", this.onSubmitStart)
    this.element.removeEventListener("turbo:frame-load", this.onFrameLoad)
    clearTimeout(this.sentTimer)
  }

  // A form of the lane whose answer is a visit was sent (the form that starts a
  // conversation): that answer, and the visit it proposes, are no loss.
  submitStart(event) {
    if (!event.target?.matches?.('#ticket_pane form[data-turbo-action="advance"]')) return
    this.sent = true
    clearTimeout(this.sentTimer)
    this.sentTimer = setTimeout(() => { this.sent = false }, this.constructor.SENT_FOR_MS)
  }

  // The lane loaded the answer: from the next tick on, a visit is asked about again.
  frameLoad(event) {
    if (event.target?.id !== "ticket_pane" || !this.sent) return
    setTimeout(() => { this.sent = false }, 0)
  }

  guard(event) {
    const target = event.target
    if (!target || typeof target.closest !== "function" || !target.closest(this.constructor.LEAVES)) return
    this.stopUnlessDiscarded(event)
  }

  visit(event) {
    if (this.sent) return
    this.stopUnlessDiscarded(event)
  }

  // Escape belongs here while the lane holds a draft: the lane asks this before it shuts.
  ownsEscape() {
    return this.constructor.hasDraft(this.draftFields())
  }

  escape(event) {
    if (event.key !== "Escape" || this.otherEscapeOwner()) return
    const fields = this.draftFields()
    if (!this.constructor.hasDraft(fields) || !window.confirm(this.questionValue)) return

    this.constructor.discard(fields)
    this.element.querySelector("#ticket_pane [data-lane-close]")?.click()
  }

  // Asks when there is a draft. "Yes" empties the draft fields, "no" stops the event.
  stopUnlessDiscarded(event) {
    const fields = this.draftFields()
    if (!this.constructor.hasDraft(fields)) return
    if (window.confirm(this.questionValue)) {
      this.constructor.discard(fields)
      return
    }

    event.preventDefault()
    event.stopImmediatePropagation()
  }

  draftFields() {
    const lane = this.element.querySelector("#ticket_pane")
    return lane ? Array.from(lane.querySelectorAll("[data-lane-draft]")) : []
  }

  // An open menu or dialog closes on Escape first: the lane is not what Escape shuts then.
  otherEscapeOwner() {
    return Boolean(document.querySelector("details[open], dialog[open]"))
  }

  // Whether one of the fields holds text. Pure, for node:test.
  static hasDraft(fields) {
    return Array.from(fields).some((field) => String(field.value ?? "").trim() !== "")
  }

  static discard(fields) {
    for (const field of fields) field.value = ""
  }
}
