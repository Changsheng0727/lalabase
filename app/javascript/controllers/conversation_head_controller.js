import { Controller } from "@hotwired/stimulus"
import { jumpTo } from "jump_to"

// The head of an open conversation (organisations/conversations/_head_details):
// "Titel geben" and "Projekt zuordnen" in its "···" open a form below the
// people, and "Abbrechen" closes it again. The forms are drawn with the page,
// hidden; this only flips `hidden` and puts the caret into the field. The
// answer to a sent form draws the head again, with every form hidden, and the
// participants panel ("+ Person") comes as an answer of its own into `panel`,
// which "Schließen" empties. "Schließen" is a link to the conversation, for the
// panel on a page of its own; here it stays where it is.
//
// It sits on the whole opening of the conversation, not on the head alone: the
// notice above the reply field of a conversation nobody else reads
// (organisations/conversations/_alone) asks for the same panel ("Person
// hinzufügen", which also brings the head into view), and its frame says
// whether the reply field is locked (`alone` and `field`).
//
// Nothing is sent from here and nothing is stored: the forms are ordinary
// forms of the page, and what they change is asked of the server.
export default class extends Controller {
  static targets = ["form", "panel", "alone", "field"]

  // A menu item names its form (data-conversation-head-form-param). The menu
  // closes, the other forms and the panel go.
  open(event) {
    const name = event.params.form
    event.currentTarget.closest("details")?.removeAttribute("open")
    this.closePanel()
    this.formTargets.forEach((form) => {
      form.hidden = form.dataset.conversationHeadForm !== name
    })
    const shown = this.formTargets.find((form) => !form.hidden)
    shown?.querySelector("input:not([type=hidden]), select")?.focus()
  }

  cancel() {
    this.formTargets.forEach((form) => { form.hidden = true })
  }

  // "+ Person" asks for the panel; the forms make room for it. From the notice
  // at the foot (data-conversation-head-jump-param) the head comes into view,
  // where the panel is drawn.
  panelRequested(event) {
    this.cancel()
    if (event?.params?.jump && this.hasPanelTarget) jumpTo(this.panelTarget.closest("header") || this.panelTarget)
  }

  // Every answer that brings a change of the people draws the notice again
  // (_audience_updates, _head_updates), never the reply field, whose draft
  // stays: the field follows the state of the newest notice. The field the
  // server draws (the page, the answer to a reply) already stands in the
  // state it asked, so nothing is done when the field itself arrives.
  aloneTargetConnected(frame) {
    if (this.hasFieldTarget) this.fieldTarget.disabled = frame.dataset.aloneState === "alone"
  }

  closePanel(event) {
    event?.preventDefault()
    if (this.hasPanelTarget) this.panelTarget.replaceChildren()
  }
}
