import { Controller } from "@hotwired/stimulus"

// The form that starts a conversation (organisations/conversations/_compose), where "In"
// is a choice: above the organisations. Choosing the organisation
//
// - points the form at that organisation's own route (the option's data-create-url), so
//   the write leaves the session's organisation alone;
// - loads that organisation's part of the form (whom one may write to there, its
//   projects) into the frame conversation_recipients from its `recipients` route, with
//   the people chosen so far and the organisation they were chosen in (`from`): the
//   answer keeps those who are recipients there too and names the others as removed;
// - lets "Senden" go and hides the sentence that says why it waited.
//
// The message typed so far stays where it is: it is not part of the frame. Nothing is
// guessed: without a choice the form has no address and "Senden" stays off.
export default class extends Controller {
  static targets = ["organisation", "recipients", "submit", "hint", "reason"]

  connect() {
    this.current = this.hasOrganisationTarget ? this.organisationTarget.value || null : null
  }

  choose() {
    const option = this.organisationTarget.selectedOptions[0]
    const chosen = option && option.value ? option : null
    const from = this.current
    this.current = chosen ? chosen.value : null

    this.element.action = chosen ? chosen.dataset.createUrl : ""
    if (this.hasSubmitTarget) this.submitTarget.disabled = !chosen
    if (this.hasHintTarget) this.hintTarget.classList.toggle("hidden", Boolean(chosen))
    if (this.hasReasonTarget) this.reasonTarget.classList.toggle("hidden", Boolean(chosen))
    if (!this.hasRecipientsTarget) return

    if (!chosen) {
      this.recipientsTarget.removeAttribute("src")
      this.recipientsTarget.replaceChildren()
      return
    }
    this.recipientsTarget.src = this.constructor.recipientsAddress(chosen.dataset.recipientsUrl, this.chosenIds(), from)
  }

  chosenIds() {
    const boxes = this.recipientsTarget.querySelectorAll('input[name="conversation[recipient_ids][]"]:checked')
    return Array.from(boxes, (box) => box.value)
  }

  // The address of an organisation's part of the form, with the people chosen so far and
  // the organisation they were chosen in. Pure, for node:test.
  static recipientsAddress(base, ids, from) {
    const url = new URL(base, "http://lane.invalid")
    for (const id of ids) url.searchParams.append("recipient_ids[]", id)
    if (from) url.searchParams.set("from", from)
    return `${url.pathname}${url.search}`
  }
}
