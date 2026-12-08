import { Controller } from "@hotwired/stimulus"
import { inviteOffer, personShown, withAddress } from "conversation_invite"

// The field of "An" in the form that starts a conversation
// (organisations/conversations/_recipients_fields), inside the frame of the organisation's
// part of the form. What is typed narrows the list of the people one may write to (name
// or the address they show). A full address that matches nobody listed is offered as
// "… einladen, als Gast, ohne Projekte" (where the person may invite); taking the offer,
// by a click or Enter, turns it into a dashed chip "Einladung" that carries the address
// in conversation[invite_emails][]. The rules are lib/conversation_invite.js.
//
// The screen never says more than what the person typed: there is no lookup, an address
// is an invitation whatever account it may belong to. Enter in the field never sends the
// form. Every change of the chips says how many there are (conversation-invite:changed),
// for the sentence above "Senden" that the form owns (conversation-compose). Shown and
// hidden by the class `hidden`: the attribute loses against a display utility.
export default class extends Controller {
  static targets = ["field", "offer", "offerLabel", "chips", "template", "person", "full"]
  static values = { offer: String, remove: String, max: Number, maxLength: Number, own: Array }

  connect() {
    this.announce()
  }

  search() {
    const input = this.hasFieldTarget ? this.fieldTarget.value : ""
    for (const person of this.personTargets) {
      const box = person.querySelector('input[type="checkbox"]')
      const shown = personShown(input, { name: person.dataset.name, email: person.dataset.shownEmail, chosen: box?.checked })
      person.classList.toggle("hidden", !shown)
    }
    this.offered = this.offerFor(input)
    if (this.hasOfferTarget) {
      this.offerTarget.classList.toggle("hidden", this.offered.state !== "new")
      if (this.hasOfferLabelTarget) this.offerLabelTarget.textContent = withAddress(this.offerValue, this.offered.address)
    }
    if (this.hasFullTarget) this.fullTarget.classList.toggle("hidden", this.offered.state !== "full")
  }

  // Enter takes the offer and never sends the form from this field.
  enter(event) {
    event.preventDefault()
    if (this.offered?.state === "new") this.add()
  }

  add() {
    const offered = this.offerFor(this.hasFieldTarget ? this.fieldTarget.value : "")
    if (offered.state !== "new" || !this.hasTemplateTarget || !this.hasChipsTarget) return

    const chip = this.templateTarget.content.firstElementChild.cloneNode(true)
    chip.querySelector("[data-conversation-invite-address]").textContent = offered.address
    chip.querySelector('input[type="hidden"]').value = offered.address
    const button = chip.querySelector("button")
    const label = withAddress(this.removeValue, offered.address)
    button.setAttribute("aria-label", label)
    button.title = label
    this.chipsTarget.append(chip)
    this.fieldTarget.value = ""
    this.search()
    this.fieldTarget.focus()
    this.announce()
  }

  remove(event) {
    event.currentTarget.closest("[data-conversation-invite-chip]")?.remove()
    this.search()
    if (this.hasFieldTarget) this.fieldTarget.focus()
    this.announce()
  }

  invited() {
    if (!this.hasChipsTarget) return []
    return Array.from(this.chipsTarget.querySelectorAll('input[type="hidden"]'), (input) => input.value)
  }

  offerFor(input) {
    if (!this.hasOfferTarget) return { address: "", state: "none" }
    // The person's own addresses count as shown: the list leaves them out, and an
    // invitation to oneself is no invitation (the server drops it as well).
    const shown = [...this.personTargets.map((person) => person.dataset.shownEmail), ...this.ownValue].filter(Boolean)
    return inviteOffer(input, {
      shown,
      invited: this.invited(),
      max: this.hasMaxValue ? this.maxValue : Infinity,
      maxLength: this.hasMaxLengthValue ? this.maxLengthValue : Infinity
    })
  }

  announce() {
    this.dispatch("changed", { detail: { count: this.invited().length } })
  }
}
