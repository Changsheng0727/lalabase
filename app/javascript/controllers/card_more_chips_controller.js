import { Controller } from "@hotwired/stimulus"

// The line of organisation chips on the card above the organisations
// (all_people/_card): "+N" is the summary of a <details>, and CSS shows the
// other chips while it is open, one after another (card-chip-in).
//
// Opening needs nothing from here. Closing does: a <details> closes at once,
// and the chips would vanish in the same frame. So a click that would close it
// marks the line as closing (the chips fade out, card-chip-out) and closes the
// <details> once that has played. Without motion it closes at once.
const CLOSE_MS = 120

export default class extends Controller {
  static targets = ["details"]

  toggle(event) {
    const details = this.detailsTarget
    if (!details.open || this.element.hasAttribute("data-closing")) return
    if (window.matchMedia("(prefers-reduced-motion: reduce)").matches) return

    event.preventDefault()
    this.element.setAttribute("data-closing", "")
    this.timer = setTimeout(() => this.close(), CLOSE_MS)
  }

  disconnect() {
    clearTimeout(this.timer)
  }

  close() {
    this.detailsTarget.open = false
    this.element.removeAttribute("data-closing")
  }
}
