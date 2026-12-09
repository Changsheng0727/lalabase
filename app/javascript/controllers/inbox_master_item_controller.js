import { Controller } from "@hotwired/stimulus"

// Inbox master item: responsive click behavior.
//
// - Desktop (≥ lg = 1024px): click loads the ticket in the right pane via
//   data-turbo-frame="ticket_pane". We keep the URL in sync via
//   history.pushState — NOT via data-turbo-action="advance": that promotes
//   the frame load to a second drive visit, which immediately overwrites the
//   freshly loaded pane again with the placeholder (visible flicker).
//   pushState gives URL sync (reload/share/back) without this second visit.
//   The lane itself belongs to layout-toggle, as on the other list pages:
//   it opens here, and its ✕, Escape and Back close it there.
// - Mobile/tablet (< lg): the pane is hidden via CSS. If we let the
//   frame click run, it would be invisible. Instead: navigate to the
//   full view of the ticket (data-fullview-url).
// - A link whose own address is a page of its own (the settings behind "···":
//   a browser without a script follows it at every width) names the lane's
//   address apart (data-lane-url): on a wide screen the frame loads that one.
//
// See doc/inbox_feature_spec.md chapter 4.7.
export default class extends Controller {
  static values = { fullviewUrl: String, laneUrl: String }

  // Tailwind lg breakpoint per the default theme.
  static LG_BREAKPOINT = 1024

  // The open row carries the tint of the lane pages (.selected-row), and the
  // address says which row is open: a row a stream has just redrawn marks
  // itself, and one whose lane was shut meanwhile does not.
  connect() {
    // A middle click reaches no click listener: Chrome sends it as auxclick (and the right
    // button as well). Heard here rather than through data-action, so the markup of a row
    // stays what it was.
    this.onAuxclick = this.handleClick.bind(this)
    this.element.addEventListener("auxclick", this.onAuxclick)

    const row = this.row
    if (!row) return
    const open = new URLSearchParams(window.location.search).get("notification")
    row.classList.toggle("selected-row", open !== null && open === row.dataset.notificationId)
  }

  disconnect() {
    this.element.removeEventListener("auxclick", this.onAuxclick)
  }

  handleClick(event) {
    if (event.type === "auxclick" && event.button !== 1) return
    if (event.defaultPrevented || this.element.hasAttribute("download") ||
        (this.element.target && !["_self", "_top"].includes(this.element.target))) return
    // Another tab or window (a modified or a middle click): on a wide page the browser
    // opens the link (the lane's address), and this page keeps its lane, address,
    // selection and draft; Turbo ignores these clicks as well. A narrow page has no lane,
    // and the lane's address would show the list alone: the other tab gets the full view
    // instead.
    if (event.button > 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) {
      if (window.innerWidth >= this.constructor.LG_BREAKPOINT || !this.hasFullviewUrlValue || !this.fullviewUrlValue) return
      event.preventDefault()
      window.open(this.fullviewUrlValue, "_blank", "noopener")
      return
    }

    if (window.innerWidth >= this.constructor.LG_BREAKPOINT) {
      // Desktop: Turbo loads the pane frame; we mirror the URL (an entry of
      // the lane, like the ones layout-toggle writes), move the tint to this
      // row and open the lane, which is shut while nothing is chosen.
      const laneUrl = this.laneUrlValue || this.element.href
      if (laneUrl) {
        window.history.pushState({ lane: true }, "", laneUrl)
      }
      if (this.laneUrlValue) {
        event.preventDefault()
        Turbo.visit(this.laneUrlValue, { frame: this.element.dataset.turboFrame })
      }
      document.querySelectorAll(".inbox-row.selected-row").forEach((row) => row.classList.remove("selected-row"))
      this.row?.classList.add("selected-row")
      this.layoutToggle?.showContent()
      return
    }
    if (!this.hasFullviewUrlValue || !this.fullviewUrlValue) return
    event.preventDefault()
    // Top-level navigation to the full view instead of a frame load.
    Turbo.visit(this.fullviewUrlValue, { action: "advance" })
  }

  get row() {
    return this.element.closest(".inbox-row")
  }

  get layoutToggle() {
    const page = this.element.closest('[data-controller~="layout-toggle"]')
    return page ? this.application.getControllerForElementAndIdentifier(page, "layout-toggle") : null
  }
}
