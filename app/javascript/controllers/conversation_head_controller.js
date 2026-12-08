import { Controller } from "@hotwired/stimulus"

// The head of an open conversation (organisations/conversations/_head_details):
// "Titel geben" and "Projekt zuordnen" in its "···" open a form below the
// people, and "Abbrechen" closes it again. The forms are drawn with the page,
// hidden; this only flips `hidden` and puts the caret into the field. The
// answer to a sent form draws the head again, with every form hidden, and the
// participants panel ("+ Person") comes as an answer of its own into `panel`,
// which "Schließen" empties. "Schließen" is a link to the conversation, for the
// panel on a page of its own; here it stays where it is.
//
// Nothing is sent from here and nothing is stored: the forms are ordinary
// forms of the page, and what they change is asked of the server.
export default class extends Controller {
  static targets = ["form", "panel"]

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

  // "+ Person" asks for the panel; the forms make room for it.
  panelRequested() {
    this.cancel()
  }

  closePanel(event) {
    event?.preventDefault()
    if (this.hasPanelTarget) this.panelTarget.replaceChildren()
  }
}
