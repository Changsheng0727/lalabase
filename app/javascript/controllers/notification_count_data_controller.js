import { Controller } from "@hotwired/stimulus"

// Says the two unread numbers of an organisation's navigation to the page, in
// one global event, whenever either of them changes: `count` is the
// notifications, `messages` the conversations with something unread. Every
// element that shows one of them (notification-count-listener) stays in sync
// without a reload. It sits on the hidden frame notification_count_data, which
// every answer and broadcast that changes a number replaces.
export default class extends Controller {
  static values = {
    count: Number,
    messages: Number,
  }

  connect() {
    this.dispatchUpdate()
  }

  countValueChanged() {
    this.dispatchUpdate()
  }

  messagesValueChanged() {
    this.dispatchUpdate()
  }

  dispatchUpdate() {
    const detail = { count: this.numberOf(this.countValue), messages: this.numberOf(this.messagesValue) }
    window.dispatchEvent(new CustomEvent("notifications:count-updated", { detail }))
  }

  numberOf(value) {
    return Number.isFinite(value) ? value : 0
  }
}
