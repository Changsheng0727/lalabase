import { Controller } from "@hotwired/stimulus"

// The form that starts a conversation (organisations/conversations/_compose), where "In"
// is a choice: above the organisations. Choosing the organisation
//
// - points the form at that organisation's own route (the option's data-create-url), so
//   the write leaves the session's organisation alone;
// - loads that organisation's part of the form (whom one may write to there, its
//   projects) into the frame conversation_recipients from its `recipients` route, with
//   the people chosen so far and the organisation they were chosen in (`from`, the one
//   whose part the frame shows: after two quick changes that is not the one chosen in
//   between, whose part never stood in the form): the answer keeps those who are
//   recipients there too and names the others as removed. The addresses invited so far
//   go along (invite_emails[]): the answer keeps them where the person may invite, and
//   names them as dropped where not;
// - lets "Senden" go once that part stands in the form (turbo:frame-load of the frame for
//   the address asked last), and hides the sentence that says why it waited. Until then
//   the frame still holds the people and the projects of the organisation chosen before,
//   and a quick "Senden" would send them to the new organisation's route.
//
// The message typed so far stays where it is: it is not part of the frame. Nothing is
// guessed: without a choice the form has no address and "Senden" stays off.
//
// The sentence above "Senden" that says an invitation makes a membership (inviteNote)
// shows while the part of the form holds an invitation (neo-people-field:changed, and the
// part's own fields once it loaded: a part without "An" has no field to say so).
export default class extends Controller {
  static targets = ["organisation", "recipients", "submit", "hint", "reason", "inviteNote"]

  // shown: the organisation whose part of the form the frame holds (drawn with the page, or
  // the last answer of its `recipients` route that was the one asked for).
  connect() {
    this.shown = this.hasOrganisationTarget ? this.organisationTarget.value || null : null
  }

  choose() {
    const option = this.organisationTarget.selectedOptions[0]
    const chosen = option && option.value ? option : null
    const from = this.shown

    this.element.action = chosen ? chosen.dataset.createUrl : ""
    this.loading = null
    if (this.hasSubmitTarget) this.submitTarget.disabled = !chosen || this.hasRecipientsTarget
    if (this.hasHintTarget) this.hintTarget.classList.toggle("hidden", Boolean(chosen))
    if (this.hasReasonTarget) this.reasonTarget.classList.toggle("hidden", Boolean(chosen))
    if (!this.hasRecipientsTarget) return

    if (!chosen) {
      this.recipientsTarget.removeAttribute("src")
      this.recipientsTarget.replaceChildren()
      this.shown = null
      this.invited({ detail: { addresses: [] } })
      return
    }
    this.loading = this.constructor.recipientsAddress(chosen.dataset.recipientsUrl, this.chosenIds(), from,
      this.invitedAddresses())
    this.loadingOrganisation = chosen.value
    this.recipientsTarget.src = this.loading
  }

  // The frame of the recipients loaded: "Senden" goes once it holds the part of the
  // organisation chosen last (an answer for one chosen before is not it).
  loaded(event) {
    if (!this.loading || event?.target !== this.recipientsTarget) return
    if (!this.constructor.sameAddress(this.recipientsTarget.src, this.loading)) return

    this.loading = null
    this.shown = this.loadingOrganisation
    if (this.hasSubmitTarget) this.submitTarget.disabled = false
    // A part without "An" (nobody to write to and no right to invite there) has no field
    // that says who stands in it: the sentence follows the part that loaded.
    this.invited({ detail: { addresses: this.invitedAddresses() } })
  }

  // The people field keeps a hidden field per chosen person (and per invited address).
  chosenIds() {
    const fields = this.recipientsTarget.querySelectorAll('input[name="conversation[recipient_ids][]"]')
    return Array.from(fields, (field) => field.value)
  }

  invitedAddresses() {
    const fields = this.recipientsTarget.querySelectorAll('input[name="conversation[invite_emails][]"]')
    return Array.from(fields, (field) => field.value)
  }

  // "An" says who stands in it (neo-people-field:changed): the sentence shows while an
  // invited address does.
  invited(event) {
    if (this.hasInviteNoteTarget) this.inviteNoteTarget.classList.toggle("hidden", !(event?.detail?.addresses?.length > 0))
  }

  // Whether the frame loaded the address that was asked for: the same path and every
  // parameter asked with the same values. The frame keeps the address of its answer, with
  // the host and what the page adds to every request (items). Pure, for node:test.
  static sameAddress(loaded, asked) {
    if (!loaded || !asked) return false
    const a = new URL(loaded, "http://lane.invalid")
    const b = new URL(asked, "http://lane.invalid")
    if (a.pathname !== b.pathname) return false
    return [...new Set(b.searchParams.keys())].every((key) =>
      a.searchParams.getAll(key).join("\u0000") === b.searchParams.getAll(key).join("\u0000"))
  }

  // The address of an organisation's part of the form, with the people chosen so far, the
  // addresses invited so far and the organisation they were chosen in. Pure, for node:test.
  static recipientsAddress(base, ids, from, emails = []) {
    const url = new URL(base, "http://lane.invalid")
    for (const id of ids) url.searchParams.append("recipient_ids[]", id)
    for (const email of emails) url.searchParams.append("invite_emails[]", email)
    if (from) url.searchParams.set("from", from)
    return `${url.pathname}${url.search}`
  }
}
