// What a starter question does once it reaches the assistant's lane
// (assistant_panel_controller#askQuestion; the questions stand on the overview and in the
// lane's empty state, Overview::StarterQuestionsComponent). Pure, so the rule is pinned
// without a browser (spec/javascript/lib/assistant_starter.test.js).
//
// A draft is never overwritten and never sent along: text in the field, a reference added
// to the coming message, or a message on its way. With one, the click only opens the lane
// ("open"). Without one the question starts a thread of its own: sent straight into the
// field when the lane already shows the form of a new thread ("send"), else after the lane
// has loaded that form ("new_thread").
export function starterStep({ fieldText = "", referenceCount = 0, submitting = false, composerIsNewChat = false } = {}) {
  if (submitting) return "open"
  if (fieldText.trim() !== "" || referenceCount > 0) return "open"

  return composerIsNewChat ? "send" : "new_thread"
}

// Turbo can finish rendering an earlier response after another request starts.
// Each click gets its own URL so even two successive new-thread responses are distinguishable.
export class StarterLoad {
  #sequence = 0
  #question = null
  #address = null
  #started = false

  arm(question, address) {
    const url = new URL(address)
    url.searchParams.set("starter", String(++this.#sequence))
    this.#question = question
    this.#address = url
    this.#started = false
    return url
  }

  get pending() {
    return this.#question !== null
  }

  // A request of the lane's frame begins (turbo:before-fetch-request), for `address`. The same
  // address again is still this click's load: a page visit moves the lane, and Turbo cancels the
  // frame's request on the way out and asks its src again on the way in. Until 2026-12-08 that
  // second start dropped the question, and the lane showed an empty new thread.
  started(address) {
    if (!this.pending) return
    if (this.#matches(address)) this.#started = true
    else this.forget()
  }

  failed(address) {
    if (this.#matches(address)) this.forget()
  }

  // turbo:frame-render carries the URL of the response whose form is now in the DOM.
  rendered(address) {
    if (!this.#matches(address)) return null
    const question = this.#started ? this.#question : null
    this.forget()
    return question
  }

  forget() {
    this.#question = null
    this.#address = null
    this.#started = false
  }

  #matches(address) {
    if (!this.pending) return false
    const url = new URL(address)
    // The global pagination listener can append items= to the request.
    return url.origin === this.#address.origin && url.pathname === this.#address.pathname &&
      url.searchParams.get("starter") === this.#address.searchParams.get("starter")
  }
}
