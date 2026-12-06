import { Controller } from "@hotwired/stimulus"
import { readAnswer } from "translate_draft"
import { nextStep, paragraphsOf } from "message_translation"

// "Übersetzen" at a message somebody else wrote, in a language that is not the
// reader's (the markup is conversations/_post.html.erb, which decides whether a
// message gets the link). Mounted on the conversation, beside conversation-read
// and conversation-live: the messages below it come and go (a reply, a live
// load, "load older"), and the texts of the page stand here once.
//
// A click shows the message in the reader's language in place of the original,
// and the same link gives the original back. Which of the two it does is the
// rule of lib/message_translation.js (nextStep).
//
// * A translation that is kept at the message comes with the page (data-kept
//   on the link): the click shows it and asks nobody.
// * Without one the page asks the door of that message. It sends no text and no
//   language: the server reads the message through the read rule and answers it
//   in the reader's own language, made by the organisation's AI and kept from
//   then on (Conversations::PostTranslation). What came back is remembered on
//   the link, so the next click asks nobody either.
// * Each uncached link carries the recipient disclosed when its row was
//   rendered. The server verifies that identity against the serving provider.
// * A translation is text a model wrote. It becomes paragraphs through
//   textContent, never through markup.
// * A refusal stands under the message as the server's own sentence; the
//   original stays.
export default class extends Controller {
  static targets = ["link"]
  static values = { labels: Object, translate: String, original: String, busy: String, failed: String, throttled: String }

  initialize() {
    this.requests = new Set()
  }

  disconnect() {
    this.requests.forEach((request) => request.abort())
    this.requests.clear()
  }

  linkTargetConnected(link) {
    // Turbo can restore a snapshot taken before disconnect aborted the request.
    if (link.dataset.busy === "true") this.finish(link)
  }

  async toggle(event) {
    const link = event.currentTarget
    const post = link.closest("[data-conversation-post]")
    if (!post) return

    const step = nextStep({ showing: this.showing(post), held: link.dataset.kept, busy: link.dataset.busy === "true" })
    if (step === "original") return this.show(post, link, false)
    if (step === "show") return this.show(post, link, true)
    if (step !== "ask") return

    this.start(post, link)
    let answer
    try {
      answer = await this.ask(link)
    } catch (error) {
      if (error.name === "AbortError") return

      answer = { kind: "failed" }
    }
    // The message left the page while the answer was on its way.
    if (!link.isConnected) return

    this.finish(link)
    if (answer.kind !== "translated") return this.refuse(post, answer)

    link.dataset.kept = answer.text
    const labels = this.labelsValue[answer.language]
    const holder = this.part(post, "translation")
    if (labels && holder) {
      holder.lang = answer.language
      this.part(post, "mark").textContent = labels.translated
      link.dataset.label = labels.action
    }
    this.part(post, "recipient")?.remove()
    link.removeAttribute("aria-describedby")
    this.show(post, link, true)
  }

  // As a script and without following a redirect: a session that ended answers
  // with the way to the sign-in, and its page is no translation.
  async ask(link) {
    const request = new AbortController()
    this.requests.add(request)
    try {
      const response = await fetch(link.dataset.url, {
        method: "POST",
        headers: {
          Accept: "application/json",
          "X-Requested-With": "XMLHttpRequest",
          "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.content || ""
        },
        body: new URLSearchParams({ recipient: link.dataset.recipient || "" }),
        credentials: "same-origin",
        redirect: "manual",
        signal: request.signal
      })

      let body = null
      if ((response.headers.get("Content-Type") || "").includes("application/json")) {
        try { body = await response.json() } catch { body = null }
      }
      const answer = readAnswer(response.status, body)
      if (answer.kind === "translated") answer.language = body.language
      return answer
    } finally {
      this.requests.delete(request)
    }
  }

  // --- the message -----------------------------------------------------------

  showing(post) {
    const translation = this.part(post, "translation")
    return Boolean(translation) && !translation.classList.contains("hidden")
  }

  // The translation in place of the original, or the original again.
  show(post, link, translated) {
    const translation = this.part(post, "translation")
    const original = post.querySelector("[data-conversation-post-body]")
    if (!translation || !original) return

    if (translated) this.write(translation, link.dataset.kept)
    translation.classList.toggle("hidden", !translated)
    original.classList.toggle("hidden", translated)
    this.part(post, "mark")?.classList.toggle("hidden", !translated)
    this.part(post, "error")?.classList.add("hidden")
    link.textContent = translated ? this.originalValue : this.translateValue
    link.title = translated ? this.originalValue : link.dataset.label
    link.dataset.showingTranslation = String(translated)
  }

  write(holder, text) {
    const paragraphs = paragraphsOf(text).map((lines) => {
      const paragraph = document.createElement("p")
      lines.forEach((line, index) => {
        if (index > 0) paragraph.append(document.createElement("br"))
        paragraph.append(document.createTextNode(line))
      })
      return paragraph
    })
    holder.replaceChildren(...paragraphs)
  }

  start(post, link) {
    link.dataset.busy = "true"
    link.setAttribute("aria-busy", "true")
    link.textContent = this.busyValue
    this.part(post, "error")?.classList.add("hidden")
  }

  finish(link) {
    delete link.dataset.busy
    link.removeAttribute("aria-busy")
    link.textContent = this.translateValue
  }

  refuse(post, answer) {
    const error = this.part(post, "error")
    if (!error) return

    error.textContent = answer.kind === "refused" ? answer.message : (answer.kind === "throttled" ? this.throttledValue : this.failedValue)
    error.classList.remove("hidden")
  }

  part(post, name) {
    return post.querySelector(`[data-conversation-translation="${name}"]`)
  }
}
