import { Controller } from "@hotwired/stimulus"

// The page of the notification settings (organisations/notifications/preferences).
// On a wide screen the settings stand in the lane of the inbox (?settings=1, F56 of the
// Belegungstabelle), and a link that leads to this page (a mail, the page after
// unsubscribing) lands there: the page replaces its own entry with the inbox, so Back
// does not lead to it again. Below lg the inbox has no lane, and this page is where the
// settings are; the same width as the row click of the inbox (inbox-master-item).
// Without JavaScript the page stays, with the same sections and a button each.
export default class extends Controller {
  static values = { laneUrl: String }

  // Tailwind lg breakpoint, as in inbox_master_item_controller.js.
  static LG_BREAKPOINT = 1024

  connect() {
    if (!this.laneUrlValue || window.innerWidth < this.constructor.LG_BREAKPOINT) return

    window.Turbo.visit(this.laneUrlValue, { action: "replace" })
  }
}
