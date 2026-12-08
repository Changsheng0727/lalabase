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

// The question of a "new_thread" step waits for ONE load of the lane: the load the click
// started (askQuestion arms it, then points the frame at the form of a new thread). Any other
// outcome forgets it, never keeps it for a later load:
//
//   * another load of the lane starts, before or after the click's own has begun (the person
//     clicked "Neuer Chat", a thread of the history, or asked another question),
//   * the click's load fails: no network (turbo:fetch-request-error) or an answer without the
//     lane (turbo:frame-missing, a sign-in or an error page), and the controller calls forget(),
//   * the lane loads without the click's request having started.
//
// Until 2026-12-08 the question waited for whichever load came next, so after a load that failed
// a click on "Neuer Chat" sent it without anybody asking.
export class StarterLoad {
  #question = null
  #address = null
  #started = false

  // The question waits for a load of `address`.
  arm(question, address) {
    this.#question = question
    this.#address = String(address)
    this.#started = false
  }

  get pending() {
    return this.#question !== null
  }

  // A request of the lane's frame begins (turbo:before-fetch-request), for `address`.
  started(address) {
    if (!this.pending) return
    if (!this.#started && sameAddress(address, this.#address)) this.#started = true
    else this.forget()
  }

  // The lane loaded (turbo:frame-load): the question to send, or null. Spent either way.
  loaded() {
    const question = this.#started ? this.#question : null
    this.forget()
    return question
  }

  forget() {
    this.#question = null
    this.#address = null
    this.#started = false
  }
}

// Turbo rebuilds the query of a frame's request, so the parameters are compared, not the text.
function sameAddress(one, other) {
  const [a, b] = [one, other].map((address) => {
    const url = new URL(String(address), "http://localhost")
    url.searchParams.sort()
    return url
  })
  return a.origin === b.origin && a.pathname === b.pathname && a.search === b.search
}
