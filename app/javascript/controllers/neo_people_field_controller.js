import { Controller } from "@hotwired/stimulus"
import { OFFER, filled, listFor, stepMark } from "people_field"

// A field that takes several people (Neo::PeopleFieldComponent): the chosen stand in the
// field as chips, typing opens the list of the people below it. "An" of the form that
// starts a conversation is its first user.
//
// - Focus or a click opens the list with everybody who is no chip yet; what is typed
//   narrows it by name and shown address. The rules are lib/people_field.js; nothing is
//   asked of the server, the people came with the page.
// - A click on a row, or Enter on the marked one, makes a chip with a hidden field of its
//   own; the row leaves the list, and the list closes until the next key or click (open,
//   it would lie over the field below). While something is typed, the first row is
//   marked, so Enter takes it. Enter never sends the form from this field.
// - Where the field takes addresses (the `offer` target stands), a full address that
//   matches nobody listed is offered as the last row and becomes a dashed chip.
// - A chip goes with its ✕, or with a press of Backspace in the empty field (not the
//   repeat of a held one that emptied it).
// - Escape closes the list. The field takes it (ownsEscape) only while the list stands on
//   screen and the focus is in the field; the focus on a chip's ✕ closes the list.
// - While an input method composes (Japanese, Chinese, Korean), its Enter finishes the
//   word and its arrow keys choose among its candidates: the field takes no key then.
// - Text that is no chip is not sent. So that a typed name or address is not lost
//   without a word, the field is invalid while it holds text: "Senden" stops there and
//   the browser says why (the `pending` text).
//
// The state is the page: the chips are the chosen, the field is the search. Every draw
// reads both again. Every change of the chips says who stands there
// (neo-people-field:changed, detail.people and detail.addresses). Shown and hidden by the
// class `hidden`: the attribute loses against a display utility.
export default class extends Controller {
  static targets = ["field", "chips", "dropdown", "list", "option", "offer", "offerLabel", "status", "personChip", "addressChip"]
  static values = {
    remove: String, placeholder: String, empty: String, chosen: String, pending: String,
    offer: String, addressRemove: String, full: String, max: Number, maxLength: Number, own: Array
  }

  connect() {
    this.isOpen = false
    this.listShown = false
    this.marked = null
    this.draw()
    this.announce()
  }

  show() {
    if (this.isOpen || this.quiet) return
    this.isOpen = true
    this.draw()
  }

  close() {
    if (!this.isOpen) return
    this.isOpen = false
    this.draw()
  }

  search() {
    this.isOpen = true
    this.draw()
  }

  focusField(event) {
    if (event.target.closest("button")) return
    this.fieldTarget.focus()
  }

  keepFocus(event) {
    event.preventDefault()
  }

  // The focus left the field: the list goes, also for a chip's ✕, where the Escape of the
  // field does not listen. A press in the list keeps the focus where it was (keepFocus),
  // so this is never the click on a row.
  left(event) {
    if (event.relatedTarget !== this.fieldTarget) this.close()
  }

  // Escape owner (lib/escape_owner.js): the lane behind stays open while this is true.
  // Its Escape listens on its own field, and closes only a list that stands on screen.
  ownsEscape() {
    return this.listShown && document.activeElement === this.fieldTarget
  }

  keydown(event) {
    // keyCode 229: Safari ends the composition before the keydown of its Enter.
    if (event.isComposing || event.keyCode === 229) return

    switch (event.key) {
      case "ArrowDown":
      case "ArrowUp":
        event.preventDefault()
        this.move(event.key === "ArrowDown" ? 1 : -1)
        break
      case "Enter":
        // Never sends the form: the field is a search, and a marked row is taken.
        event.preventDefault()
        if (this.isOpen) this.take(this.marked)
        break
      case "Escape":
        // A list with nothing to show is no list: the lane behind takes this Escape.
        if (!this.listShown) {
          this.isOpen = false
          return
        }
        event.preventDefault()
        this.close()
        break
      case "Backspace":
        // A press of its own: a held Backspace that emptied the field stops at its text.
        if (this.fieldTarget.value === "" && !event.repeat) this.dropLastChip()
        break
    }
  }

  // On a list that does not stand yet, the key opens it on the mark Enter would take (the
  // first or the last row where there is none); only on the open list does it move.
  move(delta) {
    const opening = !this.listShown
    this.isOpen = true
    const found = this.found()
    const order = [...found.people, ...(found.offer ? [OFFER] : [])]
    const current = this.isMarked(order) ? this.marked : null
    this.draw(opening && current !== null ? current : stepMark(order, current, delta))
    this.rowOf(this.marked)?.scrollIntoView({ block: "nearest" })
  }

  pick(event) {
    this.take(event.currentTarget.dataset.value)
  }

  pickOffer() {
    this.take(OFFER)
  }

  take(mark) {
    if (mark === OFFER) this.addAddress()
    else if (mark) this.addPerson(mark)
  }

  addPerson(id) {
    const row = this.optionTargets.find((option) => option.dataset.value === id)
    if (!row || this.chosenIds().includes(id) || !this.hasPersonChipTarget) return

    const chip = this.personChipTarget.content.firstElementChild.cloneNode(true)
    chip.dataset.value = id
    chip.querySelector("[data-people-field-person]").replaceWith(row.querySelector("[data-people-field-person]").cloneNode(true))
    chip.querySelector('input[type="hidden"]').value = id
    this.nameRemoval(chip, filled(this.removeValue, { name: row.dataset.fullName || row.dataset.name }))
    this.added(chip)
  }

  addAddress() {
    const { offer } = this.found()
    if (!offer || !this.hasAddressChipTarget) return

    const chip = this.addressChipTarget.content.firstElementChild.cloneNode(true)
    chip.dataset.value = offer
    chip.querySelector("[data-people-field-address]").textContent = offer
    chip.querySelector('input[type="hidden"]').value = offer
    this.nameRemoval(chip, filled(this.addressRemoveValue, { address: offer }))
    this.added(chip)
  }

  nameRemoval(chip, label) {
    const button = chip.querySelector("button")
    button.setAttribute("aria-label", label)
    button.title = label
  }

  // The chip stands, the search starts over and the list closes.
  added(chip) {
    this.chipsTarget.append(chip)
    this.fieldTarget.value = ""
    this.isOpen = false
    this.settle()
  }

  remove(event) {
    this.drop(event.currentTarget.closest("[data-people-field-chip]"))
  }

  dropLastChip() {
    this.drop(Array.from(this.chipsTarget.querySelectorAll("[data-people-field-chip]")).at(-1))
  }

  drop(chip) {
    if (!chip) return
    chip.remove()
    this.settle()
  }

  // After a change of the chips: the caret is in the field, without the focus opening
  // the list (a chip's ✕ takes the focus away, and giving it back is no wish to search).
  settle() {
    this.quiet = true
    this.fieldTarget.focus()
    this.quiet = false
    this.draw()
    this.announce()
  }

  chosenIds() {
    return this.valuesOf("person")
  }

  addresses() {
    return this.valuesOf("address")
  }

  valuesOf(kind) {
    const fields = this.chipsTarget.querySelectorAll(`[data-people-field-chip="${kind}"] input[type="hidden"]`)
    return Array.from(fields, (field) => field.value)
  }

  // What the list shows for the text in the field and the chips that stand.
  found() {
    return listFor(this.fieldTarget.value, {
      people: this.optionTargets.map((option) => ({
        id: option.dataset.value, name: option.dataset.name, fullName: option.dataset.fullName, email: option.dataset.shownEmail
      })),
      chosen: this.chosenIds(),
      addresses: this.hasOfferTarget ? {
        taken: this.addresses(), own: this.ownValue,
        max: this.hasMaxValue ? this.maxValue : Infinity, maxLength: this.hasMaxLengthValue ? this.maxLengthValue : Infinity
      } : null
    })
  }

  // The whole field from its two sources. `mark` is the row the arrow keys chose; without
  // one, the rules say what Enter takes.
  draw(mark) {
    const found = this.found()
    const order = [...found.people, ...(found.offer ? [OFFER] : [])]
    this.marked = mark !== undefined && order.includes(mark) ? mark : found.marked

    for (const option of this.optionTargets) option.classList.toggle("hidden", !found.people.includes(option.dataset.value))
    if (this.hasOfferTarget) {
      this.offerTarget.classList.toggle("hidden", !found.offer)
      this.offerLabelTarget.textContent = found.offer ? filled(this.offerValue, { address: found.offer }) : ""
    }
    const status = this.statusText(found.status)
    this.statusTarget.textContent = status
    this.statusTarget.classList.toggle("hidden", status === "")

    const shown = this.isOpen && (order.length > 0 || status !== "")
    this.listShown = shown
    this.dropdownTarget.classList.toggle("hidden", !shown)
    this.fieldTarget.setAttribute("aria-expanded", String(shown))
    this.drawMark(shown)

    const chips = this.chipsTarget.querySelector("[data-people-field-chip]")
    this.fieldTarget.placeholder = chips ? "" : this.placeholderValue
    this.fieldTarget.setCustomValidity(this.fieldTarget.value.trim() === "" ? "" : this.pendingValue)
  }

  // The focus stays in the field, so the field names the marked row and the row says so:
  // a screen reader hears what Enter takes.
  drawMark(shown) {
    const row = shown ? this.rowOf(this.marked) : null
    for (const each of [...this.optionTargets, ...this.offerTargets]) each.setAttribute("aria-selected", String(each === row))
    if (row) this.fieldTarget.setAttribute("aria-activedescendant", row.id)
    else this.fieldTarget.removeAttribute("aria-activedescendant")
  }

  rowOf(mark) {
    if (mark === OFFER) return this.hasOfferTarget ? this.offerTarget : null
    return this.optionTargets.find((option) => option.dataset.value === mark) || null
  }

  isMarked(order) {
    return this.marked !== null && order.includes(this.marked)
  }

  statusText(status) {
    return { empty: this.emptyValue, chosen: this.chosenValue, full: this.fullValue }[status] || ""
  }

  announce() {
    this.dispatch("changed", { detail: { people: this.chosenIds(), addresses: this.addresses() } })
  }
}
