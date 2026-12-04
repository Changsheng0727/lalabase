import { Controller } from "@hotwired/stimulus"

// Keeps an element aligned with one of the two unread numbers of an
// organisation's navigation. The global `notifications:count-updated` event
// (notification-count-data) carries both: `count`, the notifications, and
// `messages`, the conversations with something unread. A mount follows the
// notifications unless its `follows` value names the other number, so
// "Mitteilungen" and "Nachrichten" never show each other's count.
//
// Targets, each optional:
//   label     - the words for the number (zero, one, other); `%{count}` in
//               them is the number
//   indicator - a pill that shows the number and hides at zero
//   dot       - a mark that only says "there is something": shown above zero,
//               never given a number
// An `aria-label` on the element itself follows the same words.
export default class extends Controller {
  static targets = ["label", "indicator", "dot"]

  static values = {
    count: Number,
    follows: { type: String, default: "count" },
    zeroLabel: String,
    oneLabel: String,
    otherLabel: String,
    includeCount: { type: Boolean, default: true },
  }

  connect() {
    this.applyCount(this.countValue ?? 0)
    this._handleUpdate = (event) => {
      const nextCount = event.detail?.[this.followsValue] ?? 0
      if (this.countValue !== nextCount) {
        this.countValue = nextCount
      } else {
        this.applyCount(nextCount)
      }
    }
    window.addEventListener("notifications:count-updated", this._handleUpdate)
  }

  disconnect() {
    window.removeEventListener("notifications:count-updated", this._handleUpdate)
  }

  countValueChanged() {
    this.applyCount(this.countValue ?? 0)
  }

  applyCount(count) {
    this.setLabel(count)
    this.toggleIndicator(count)
    this.toggleDot(count)
    this.updateAria(count)
  }

  setLabel(count) {
    if (!this.hasLabelTarget) return
    this.labelTarget.textContent = this.textFor(count)
  }

  toggleIndicator(count) {
    if (!this.hasIndicatorTarget) return
    this.indicatorTarget.classList.toggle("hidden", !(count > 0))
    this.indicatorTarget.textContent = count > 99 ? '99+' : count
  }

  toggleDot(count) {
    if (!this.hasDotTarget) return
    this.dotTarget.classList.toggle("hidden", !(count > 0))
  }

  updateAria(count) {
    if (this.element instanceof HTMLElement) {
      if (this.element.hasAttribute("aria-label")) {
        this.element.setAttribute("aria-label", this.textFor(count).trim())
      }
    }
  }

  // The words for a number, with the number behind them where the mount asks for it.
  textFor(count) {
    const base = this.labelFor(count)
    return this.includeCountValue && count > 0 ? `${base} (${count})` : base
  }

  labelFor(count) {
    return this.wordsFor(count).replaceAll("%{count}", count)
  }

  wordsFor(count) {
    if (count === 0) return this.zeroLabelValue || ""
    if (count === 1) return this.oneLabelValue || this.zeroLabelValue || ""
    return this.otherLabelValue || this.zeroLabelValue || ""
  }
}
