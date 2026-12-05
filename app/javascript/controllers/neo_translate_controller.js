import { Controller } from "@hotwired/stimulus"
import {
  afterEdit, afterTranslation, emptyDraft, hasOriginal, readAnswer, sourceFor, sourceText, startLanguage
} from "translate_draft"

// The translate button of a field somebody writes to others in (a message; the
// markup is Neo::Translate::ControlComponent, PanelComponent and SourceComponent).
// Mounted on the FORM, beside the form's own controller: it needs the field,
// the button and the form's submit.
//
// A click sends what stands in the field to the organisation's translation door
// and puts the answer into the field, in place. The line under the field then
// says what happened and gives the original back with one click. What is sent
// and what "restore" gives back are the rules of lib/translate_draft.js.
//
// * The SOURCE says whose AI translates: its organisation, the door's address,
//   whether the AI of that organisation can translate, the line that names the
//   provider and, if it cannot, the notice that says why. It is a target, not
//   a value: in the form that starts a conversation above the organisations it
//   stands in the frame that is loaded again when the organisation is chosen.
// * Where the form has a CHOICE of the organisation (the `choice` target, "In"
//   of that form), a click asks the source of the organisation chosen and no
//   other (lib: sourceFor). The organisation's part of the form arrives a
//   moment after the choice, and until then the form still holds the part of
//   the organisation chosen before: for that long the button is off and the
//   line names nobody. Until 2026-12-05 a click in that moment sent a draft
//   written for one organisation to the provider of the other. A draft goes
//   to a provider only after the line named it.
// * Where the AI cannot translate, the button is there all the same (owner,
//   2026-12-04): a click opens the notice instead of sending anything.
// * While the answer is on its way the field is read-only and the form does not
//   submit: Enter sends in the reply field, and a message sent meanwhile would
//   go out untranslated while the page puts its translation into a new field.
// * The field is written through insertText, so the browser's own undo works
//   after a translation as after any edit.
// * The language chosen last is kept in this browser: a conversation with one
//   client is in one language, and every reply draws a new field.
const LANGUAGE_KEY = "lalabase.translate.language"

export default class extends Controller {
  static targets = ["field", "button", "icon", "trigger", "language", "option",
                    "line", "recipient", "status", "statusText", "message", "notice", "source", "choice"]

  initialize() {
    this.draft = emptyDraft()
    this.busy = false
    this.writing = false
  }

  connect() {
    const offered = this.optionTargets.map((option) => option.dataset.code)
    this.markLanguage(startLanguage(this.rememberedLanguage(), offered, this.currentLanguage()))
    this.showSource()
  }

  disconnect() {
    this.request?.abort()
  }

  // The organisation's part of the form arrived or left, or another
  // organisation was chosen: the line, the notice and whether the button can
  // be pressed are that organisation's.
  sourceTargetConnected() {
    this.showSource()
  }

  sourceTargetDisconnected() {
    this.showSource()
  }

  choiceChanged() {
    this.showSource()
  }

  showSource() {
    this.closeNotice()
    if (this.busy) return

    this.showRest()
    this.showButton()
  }

  async translate() {
    if (this.busy) return

    this.closeMenu()
    const { kind, source } = await this.currentSource()
    // The part of the organisation chosen is on its way: nothing is sent and
    // nothing is said, the button is off until the line names the provider.
    if (kind === "waiting") return
    if (!source) return this.showMessage(this.text("missingSource"))
    if (source.dataset.available !== "true") return this.toggleNotice(source)

    const value = this.fieldTarget.value
    if (value.trim() === "") return this.showMessage(this.text("empty"))

    const sent = sourceText(this.draft, value)
    const language = this.currentLanguage()
    this.start()
    let answer
    try {
      answer = await this.ask(source.dataset.url, sent, language)
    } catch (error) {
      if (error.name === "AbortError") return

      answer = { kind: "failed" }
    } finally {
      this.finish()
    }

    if (answer.kind !== "translated") return this.showMessage(this.refusal(answer))

    this.write(answer.text)
    this.draft = afterTranslation(sent, answer.text, language)
    this.showRest()
  }

  // A language of the list: it is the button's language from now on, and what
  // stands in the field is translated into it at once.
  choose(event) {
    const code = event.currentTarget.dataset.code
    this.markLanguage(code)
    this.rememberLanguage(code)
    this.closeMenu()
    if (this.fieldTarget.value.trim() !== "") this.translate()
  }

  restore() {
    if (this.busy || !hasOriginal(this.draft)) return

    const original = this.draft.original
    this.draft = emptyDraft()
    this.write(original)
    this.showRest()
  }

  // The writer changed the field.
  edited() {
    if (this.writing) return

    this.draft = afterEdit(this.draft, this.fieldTarget.value)
    this.showRest()
  }

  holdSubmit(event) {
    if (this.busy) event.preventDefault()
  }

  // --- the request ---------------------------------------------------------

  // As a script and without following a redirect: a session that ended answers
  // with the way to the sign-in, and its page is no translation.
  async ask(url, text, target) {
    this.request = new AbortController()
    const response = await fetch(url, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Accept: "application/json",
        "X-Requested-With": "XMLHttpRequest",
        "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.content || ""
      },
      body: JSON.stringify({ text, target }),
      credentials: "same-origin",
      redirect: "manual",
      signal: this.request.signal
    })

    let body = null
    if ((response.headers.get("Content-Type") || "").includes("application/json")) {
      try { body = await response.json() } catch { body = null }
    }
    return readAnswer(response.status, body)
  }

  // Whose AI a click asks now (lib: sourceFor), with the source itself when
  // there is one. The organisation chosen is read from the choice at every
  // use: nothing remembers it beside the form.
  sourceState() {
    const chosen = this.hasChoiceTarget ? this.choiceTarget.value : undefined
    const sources = this.sourceTargets
    const state = sourceFor(chosen, sources.map((source) => source.dataset.organisation || ""))
    return { kind: state.kind, source: state.kind === "ready" ? sources[state.index] : null }
  }

  // The source of the form. In a form of one organisation a frame that is
  // still loading brings it: wait for that instead of saying that no
  // organisation is chosen.
  async currentSource() {
    let state = this.sourceState()
    if (state.kind !== "missing") return state

    const frame = this.element.querySelector("turbo-frame[busy]")
    if (frame) {
      try { await frame.loaded } catch { /* the frame says so itself */ }
      state = this.sourceState()
    }
    return state
  }

  refusal(answer) {
    if (answer.kind === "refused") return answer.message
    return this.text(answer.kind === "throttled" ? "throttled" : "failed")
  }

  // --- the field -----------------------------------------------------------

  start() {
    this.busy = true
    this.closeNotice()
    this.fieldTarget.readOnly = true
    this.fieldTarget.setAttribute("aria-busy", "true")
    this.buttonTarget.disabled = true
    this.spin(true)
    this.showMessage(this.text("busy"), { error: false })
  }

  finish() {
    this.busy = false
    if (!this.hasFieldTarget) return

    this.fieldTarget.readOnly = false
    this.fieldTarget.removeAttribute("aria-busy")
    this.showButton()
    this.spin(false)
  }

  // Off while an answer is on its way, and while the part of the organisation
  // chosen is: there is nobody to ask yet.
  showButton() {
    if (this.hasButtonTarget) this.buttonTarget.disabled = this.busy || this.sourceState().kind === "waiting"
  }

  write(text) {
    const field = this.fieldTarget
    this.writing = true
    try {
      field.focus()
      field.select()
      const typed = typeof document.execCommand === "function" && document.execCommand("insertText", false, text)
      if (!typed || field.value !== text) {
        field.value = text
        field.dispatchEvent(new Event("input", { bubbles: true }))
      }
    } finally {
      this.writing = false
    }
  }

  spin(on) {
    this.buttonTarget.querySelector('[data-neo-button-target="spinner"]')?.classList.toggle("hidden", !on)
    if (this.hasIconTarget) this.iconTarget.classList.toggle("hidden", on)
  }

  // --- the language --------------------------------------------------------

  currentLanguage() {
    return this.optionTargets.find((option) => option.getAttribute("aria-checked") === "true")?.dataset.code
  }

  labelOf(code) {
    return this.optionTargets.find((option) => option.dataset.code === code)?.dataset.label || code
  }

  markLanguage(code) {
    if (!code) return

    this.optionTargets.forEach((option) => option.setAttribute("aria-checked", String(option.dataset.code === code)))
    // The button shows the code (two letters, whatever the language); its name
    // and its tooltip say the language in full.
    if (this.hasLanguageTarget) this.languageTarget.textContent = code.toUpperCase()
    if (this.hasButtonTarget) {
      const name = this.fill(this.buttonTarget.dataset.labelTemplate, this.labelOf(code))
      this.buttonTarget.setAttribute("aria-label", name)
      this.buttonTarget.title = name
    }
  }

  // Storage can be shut (private mode, a policy): the page's default stays then.
  rememberedLanguage() {
    try { return window.localStorage.getItem(LANGUAGE_KEY) } catch { return null }
  }

  rememberLanguage(code) {
    try { window.localStorage.setItem(LANGUAGE_KEY, code) } catch { /* see above */ }
  }

  closeMenu() {
    if (!this.hasTriggerTarget) return

    const holder = this.triggerTarget.closest('[data-controller~="dropdown"]')
    if (holder) this.application.getControllerForElementAndIdentifier(holder, "dropdown")?.close()
  }

  // --- the line under the field ---------------------------------------------

  // At rest the line says the one thing that is true now: the translation in
  // the field and the way back, or where a translation would be sent.
  showRest() {
    if (!this.hasLineTarget) return

    if (hasOriginal(this.draft)) {
      this.statusTextTarget.textContent = this.fill(this.lineTarget.dataset.translatedTemplate, this.labelOf(this.draft.language))
      this.showOnly(this.statusTarget)
    } else {
      this.recipientTarget.textContent = this.sourceState().source?.dataset.recipient || ""
      this.showOnly(this.recipientTarget)
    }
  }

  showMessage(text, { error = true } = {}) {
    if (!this.hasLineTarget) return

    this.messageTarget.textContent = text
    this.messageTarget.classList.toggle("text-red-700", error)
    this.showOnly(this.messageTarget)
  }

  showOnly(part) {
    [this.recipientTarget, this.statusTarget, this.messageTarget].forEach((each) => {
      each.classList.toggle("hidden", each !== part)
    })
  }

  // --- the notice where the AI cannot translate ------------------------------

  toggleNotice(source) {
    if (!this.hasNoticeTarget) return
    if (!this.noticeTarget.classList.contains("hidden")) return this.closeNotice()

    const template = source.querySelector("template")
    this.noticeTarget.replaceChildren(template ? template.content.cloneNode(true) : "")
    this.noticeTarget.classList.remove("hidden")
    this.buttonTarget.setAttribute("aria-expanded", "true")
    // The reply field stands at the foot of the page: the notice opens below
    // it, where a click that seems to do nothing is all somebody would see.
    this.noticeTarget.scrollIntoView({ block: "nearest" })
  }

  closeNotice() {
    if (!this.hasNoticeTarget) return

    this.noticeTarget.classList.add("hidden")
    this.noticeTarget.replaceChildren()
    if (this.hasButtonTarget) this.buttonTarget.removeAttribute("aria-expanded")
  }

  // --- texts of the page -----------------------------------------------------

  text(name) {
    return this.hasLineTarget ? this.lineTarget.dataset[`${name}Text`] || "" : ""
  }

  fill(template, language) {
    return (template || "").replace("{language}", language)
  }
}
