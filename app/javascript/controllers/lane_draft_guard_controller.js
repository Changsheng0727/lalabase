import { Controller } from "@hotwired/stimulus"
import { escapeOwned } from "escape_owner"

// The question before typed text is lost in the lane beside the list of the conversations
// (and in the lane of an inbox, which holds no such field since conversations are shown in
// their own list). A field of the lane marked [data-lane-draft] (the message and the title of
// the form that starts a conversation, the reply field of a conversation) holding text that
// was not sent is a draft. Before anything replaces or shuts the lane, the page asks
// (window.confirm, a translated sentence); "no" keeps the lane and the text as they are,
// "yes" discards the text and lets the action go on:
//
// - a click that loads another thing into the lane (a row, the "+" of the list), shuts it (the
//   ✕), loads the address the page stands on again (href="", the word of the banner that
//   announces new rows) or leaves the page past Turbo (target="_top", such as the way to
//   the full view, and data-turbo="false", such as the organisation switcher: Turbo does
//   not follow them, so no visit is announced): heard in the capture phase on the page,
//   before Turbo and the lane's own controllers see the click;
// - a form outside the lane that loads the list or the page (the search, a filter) or that
//   Turbo does not send (data-turbo="false", the global search): heard as its submit, in
//   the capture phase, before it is sent. After "no" a form that sends itself (a select of
//   the list, auto-submit) is put back to what the page shows: until 2026-12-05 the select
//   kept the choice that was not taken, above the rows and the draft of the other;
// - every visit of a whole page Turbo makes (a status tab, the type chip, a row that
//   leaves for its full view, the sidebar): turbo:before-visit;
// - Escape, which shuts the lane (layout-toggle): while the lane holds a draft, Escape is
//   this controller's (ownsEscape, lib/escape_owner.js), so the lane does not shut by
//   itself; this controller asks, and "yes" shuts the lane through its ✕. Another owner
//   (a menu, a dialog, the search, the assistant) takes Escape first.
//
// Discarding empties the fields: the ✕ only hides the lane, and a hidden draft would ask
// again at the next click. A form sent from the lane is no loss: the address it leads to
// (the form's answer is a visit, turbo-action advance) is not asked about, until the lane
// has loaded that answer, or the send failed (refused, an error of the server, the
// network, an answer without the lane): the text is still in the form then.
//
// An answer without the lane (the organisation picker of a membership that ended, the
// sign-in of a session that timed out, a page of the server's error), to the form that
// starts a conversation or to a reply in the conversation's frame: Turbo would write
// "Content missing" into the frame, and the form with the text would be gone. While a draft
// stands the frame keeps what it holds, and the answer is visited as a page: that visit
// asks like any other, "no" keeps lane and text, "yes" leaves, as a conversation's own page
// leaves on such an answer. (In the list of the conversations the form that starts one is
// sent to the whole page, data-turbo-frame="_top", not into the lane: its answer is a visit
// from the start and, as the answer of a form sent from the lane, is not asked about.)
//
// Not covered, on purpose: Back, a reload (a visit of the address the page stands on,
// which is also how a conversation whose participation ended leaves) and closing the tab.
export default class extends Controller {
  static values = { question: String }

  // What loads another thing into the lane, shuts it, or leaves the page past Turbo, when
  // clicked. Visits of a whole page that Turbo makes are heard as turbo:before-visit.
  static LEAVES = [
    'a[data-turbo-frame="ticket_pane"]', "[data-lane-close]", 'a[target="_top"]', 'a[href=""]',
    'a[data-turbo="false"]', '[data-turbo="false"] a[href]'
  ].join(", ")

  // How long a form sent from the lane may take before its visit is asked about again.
  static SENT_FOR_MS = 10000

  connect() {
    this.onVisit = this.visit.bind(this)
    this.onKeydown = this.escape.bind(this)
    this.onSubmitStart = this.submitStart.bind(this)
    this.onSubmitEnd = this.submitEnd.bind(this)
    this.onFrameLoad = this.frameLoad.bind(this)
    this.onFrameMissing = this.frameMissing.bind(this)
    this.onSubmit = this.submit.bind(this)
    this.onClick = this.guard.bind(this)
    document.addEventListener("turbo:before-visit", this.onVisit)
    window.addEventListener("keydown", this.onKeydown, true)
    this.element.addEventListener("turbo:submit-start", this.onSubmitStart)
    this.element.addEventListener("turbo:submit-end", this.onSubmitEnd)
    this.element.addEventListener("turbo:frame-load", this.onFrameLoad)
    this.element.addEventListener("turbo:frame-missing", this.onFrameMissing)
    document.addEventListener("submit", this.onSubmit, true)
    document.addEventListener("click", this.onClick, true)
  }

  disconnect() {
    document.removeEventListener("turbo:before-visit", this.onVisit)
    window.removeEventListener("keydown", this.onKeydown, true)
    this.element.removeEventListener("turbo:submit-start", this.onSubmitStart)
    this.element.removeEventListener("turbo:submit-end", this.onSubmitEnd)
    this.element.removeEventListener("turbo:frame-load", this.onFrameLoad)
    this.element.removeEventListener("turbo:frame-missing", this.onFrameMissing)
    document.removeEventListener("submit", this.onSubmit, true)
    document.removeEventListener("click", this.onClick, true)
    clearTimeout(this.sentTimer)
  }

  // A form of the lane whose answer is a visit was sent (the form that starts a
  // conversation): that answer, and the visit it proposes, are no loss.
  submitStart(event) {
    if (!this.constructor.sentFromLane(event.target)) return
    this.sent = true
    clearTimeout(this.sentTimer)
    this.sentTimer = setTimeout(() => { this.sent = false }, this.constructor.SENT_FOR_MS)
  }

  // The send failed (refused, an error of the server, the network): the text is still in
  // the form, so the next visit asks again at once. A refused form comes back in the lane,
  // and its answer proposes no visit.
  submitEnd(event) {
    if (!this.constructor.sentFromLane(event.target) || event.detail?.success) return
    this.unsent()
  }

  // The lane loaded the answer: from the next tick on, a visit is asked about again.
  frameLoad(event) {
    if (event.target?.id !== "ticket_pane" || !this.sent) return
    setTimeout(() => { this.sent = false }, 0)
  }

  // An answer in the lane, or in a frame inside it, has no such frame (a page of the
  // server's error, the organisation picker, the sign-in): nothing was sent that the lane
  // shows. With a draft, the frame keeps the form and its text, and the answer is visited
  // as a page, which asks (visit, below).
  frameMissing(event) {
    if (!this.constructor.inLane(event.target)) return
    this.unsent()
    if (!this.constructor.hasDraft(this.draftFields())) return

    event.preventDefault()
    event.detail?.visit?.(event.detail.response)
  }

  unsent() {
    this.sent = false
    clearTimeout(this.sentTimer)
  }

  guard(event) {
    if (event.defaultPrevented || event.button > 0) return
    const target = event.target
    if (!target || typeof target.closest !== "function" || !target.closest(this.constructor.LEAVES)) return
    const link = target.closest("a")
    if (link && (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey || link.hasAttribute("download") ||
        (link.target && !["_self", "_top"].includes(link.target)))) return
    this.stopUnlessDiscarded(event)
  }

  // A form outside the lane that loads the list or the page (method get) or that Turbo
  // does not send (data-turbo="false"): asked before it is sent, since what it loads is
  // drawn before Turbo announces a visit, or no visit is announced at all.
  submit(event) {
    const form = event.target
    if (!form || typeof form.closest !== "function" || form.closest("#ticket_pane")) return
    const loads = String(form.method || "").toLowerCase() === "get" || form.closest('[data-turbo="false"]')
    if (!loads) return
    if (this.stopUnlessDiscarded(event) && this.constructor.sendsItself(form)) form.reset()
  }

  visit(event) {
    if (this.sent || this.constructor.isReload(event.detail?.url, window.location.href)) return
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
  // Says whether it stopped the event.
  stopUnlessDiscarded(event) {
    const fields = this.draftFields()
    if (!this.constructor.hasDraft(fields)) return false
    if (window.confirm(this.questionValue)) {
      this.constructor.discard(fields)
      return false
    }

    event.preventDefault()
    event.stopImmediatePropagation()
    return true
  }

  draftFields() {
    const lane = this.element.querySelector("#ticket_pane")
    return lane ? Array.from(lane.querySelectorAll("[data-lane-draft]")) : []
  }

  // Another layer takes Escape first (lib/escape_owner.js): every other controller that
  // reacts to Escape answers ownsEscape(), an open dialog or a marked layer owns it too.
  otherEscapeOwner() {
    const others = (this.application?.controllers || []).filter((controller) => controller !== this)
    return escapeOwned(others, document)
  }

  // The lane's frame, or a frame inside it (the conversation's own).
  static inLane(frame) {
    return frame?.id === "ticket_pane" || Boolean(frame?.closest?.("#ticket_pane"))
  }

  // A form of the lane whose answer is a visit (the form that starts a conversation).
  static sentFromLane(form) {
    return Boolean(form?.matches?.('#ticket_pane form[data-turbo-action="advance"]'))
  }

  // A form whose controls send it by themselves (auto-submit: the select that narrows a
  // list). Such a control says what the list shows. A form the person sends (a search)
  // holds what they typed, and keeps it.
  static sendsItself(form) {
    return Boolean(form?.matches?.('[data-controller~="auto-submit"]'))
  }

  // Whether one of the fields holds text. Pure, for node:test.
  static hasDraft(fields) {
    return Array.from(fields).some((field) => String(field.value ?? "").trim() !== "")
  }

  static discard(fields) {
    for (const field of fields) field.value = ""
  }

  // A visit of the address the page stands on: a reload, not a way away from the lane.
  static isReload(url, current) {
    return Boolean(url) && String(url) === String(current)
  }
}
