import { Controller } from "@hotwired/stimulus"

// The question before typed text is lost in the lane of an inbox (while conversations are
// switched on): a click that replaces or shuts the lane — another row, "+ Nachricht", the
// ✕ of the lane, the way to the full view — asks first when a field of the lane marked
// [data-lane-draft] (the form that starts a conversation, the reply field of a
// conversation) holds text that was not sent. "No" keeps the lane and the text as they
// are; "yes" lets the click go on.
//
// It listens in the capture phase on the page, before Turbo and the lane's own controllers
// see the click: a click it stops reaches neither. A sent form needs no flag: its answer
// replaces the form, or empties the reply field. Not covered, on purpose: the sidebar,
// the browser's Back and closing the tab.
export default class extends Controller {
  static values = { question: String }

  // What replaces or shuts the lane when clicked.
  static LEAVES = [
    'a[data-turbo-frame="ticket_pane"]',
    "[data-lane-close]",
    "a.inbox-lane-actions__open",
    "a.inbox-lane-notice__link"
  ].join(", ")

  guard(event) {
    const target = event.target
    if (!target || typeof target.closest !== "function" || !target.closest(this.constructor.LEAVES)) return
    if (!this.constructor.hasDraft(this.lane()?.querySelectorAll("[data-lane-draft]") || [])) return
    if (window.confirm(this.questionValue)) return

    event.preventDefault()
    event.stopImmediatePropagation()
  }

  lane() {
    return this.element.querySelector("#ticket_pane")
  }

  // Whether one of the fields holds text. Pure, for node:test.
  static hasDraft(fields) {
    return Array.from(fields).some((field) => String(field.value ?? "").trim() !== "")
  }
}
