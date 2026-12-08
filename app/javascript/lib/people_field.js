// What a people field (Neo::PeopleFieldComponent, neo_people_field_controller) makes of
// what is typed: which people its list shows, whether a full address that matches nobody
// listed is offered as an entry of its own, what Enter takes and what the arrow keys mark.
//
// The address rule mirrors Conversations::GuestInvitation on the server (a deliberate
// copy: the server decides, this only keeps the field from offering what it refuses):
// text without the blanks around it, in lower case, the shape URI::MailTo::EMAIL_REGEXP
// accepts and a dot in the part behind the @, at most `maxLength` characters (the
// server's GuestInvitation::MAX_ADDRESS_LENGTH, which the form hands in). The list of
// people compares only the address each person SHOWS (User#shown_email), never a login
// address that is hidden: a typed address that belongs to such an account is offered as
// an invitation like any other, so the field says nothing about who has an account.

const SHAPE = /^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$/

// The name of the offered address among the marks: no id of a person reads like it.
export const OFFER = "offer"

export function normalizeAddress(input) {
  return String(input ?? "").trim().toLowerCase()
}

export function fullAddress(address, maxLength = Infinity) {
  if (address.length > maxLength || !SHAPE.test(address)) return false
  return address.slice(address.indexOf("@") + 1).includes(".")
}

// What the field offers for `input`:
//   none     nothing typed, or no full address yet
//   known    the address one of the listed people shows: the list shows them
//   taken    already a chip
//   full     the field holds the most addresses one write takes
//   new      offered as an entry
// `shown` holds the addresses the listed people show, `taken` the chips' addresses,
// `max` the most chips one write takes and `maxLength` the longest address.
export function addressOffer(input, { shown = [], taken = [], max = Infinity, maxLength = Infinity } = {}) {
  const address = normalizeAddress(input)
  if (!fullAddress(address, maxLength)) return { address, state: "none" }
  if (shown.some((each) => normalizeAddress(each) === address)) return { address, state: "known" }
  if (taken.includes(address)) return { address, state: "taken" }
  if (taken.length >= max) return { address, state: "full" }
  return { address, state: "new" }
}

// Whether a person belongs to what is typed: nothing typed, or a part of the name as the
// reader sees it, of the whole name (the reader's spelling may shorten it) or of the
// address the person shows, in any case.
export function personMatches(input, { name = "", fullName = "", email = "" } = {}) {
  const query = normalizeAddress(input)
  if (query === "") return true
  return [name, fullName, email].some((text) => String(text ?? "").toLowerCase().includes(query))
}

// What the list shows for `input`.
//   people   the ids listed, in the order handed in: whoever matches and is no chip yet
//   offer    the address offered as an entry of its own, or null
//   marked   what Enter takes: "offer" for an offered address; for any other full
//            address, also in a field that takes none, the listed person who shows it,
//            else nothing (a full address is typed to be taken, never lost to a person a
//            part of it happens to find); else the first person while something is
//            typed, else nothing
//   status   why the list offers nothing for what is typed: "" (it does, or nothing is
//            typed), "full" (no room for another address), "chosen" (what is typed stands
//            in the field already: as an address, or as the person who shows it),
//            "empty" (nobody matches). For a full address the first two are said beside
//            the people a part of it finds.
// `people` are { id, name, fullName, email }, `chosen` the ids that are chips, and
// `addresses` is null for a field that takes none, else { taken, own, max, maxLength }:
// the chips' addresses, the reader's own (never offered) and the two limits.
export function listFor(input, { people = [], chosen = [], addresses = null } = {}) {
  const typed = normalizeAddress(input) !== ""
  const matching = people.filter((person) => personMatches(input, person))
  const listed = matching.filter((person) => !chosen.includes(person.id)).map((person) => person.id)
  const offered = addresses ? addressOffer(input, {
    shown: [...people.map((person) => person.email), ...(addresses.own ?? [])].filter(Boolean),
    taken: addresses.taken ?? [],
    max: addresses.max ?? Infinity,
    maxLength: addresses.maxLength ?? Infinity
  }) : { address: "", state: "none" }
  const offer = offered.state === "new" ? offered.address : null
  const showing = showingAddress(input, people)

  return {
    people: listed, offer, marked: markFor(typed, listed, offer, showing),
    status: statusFor({ typed, listed, offer, matching, offered, showing, chosen })
  }
}

// For a typed full address the ids of the people who show it (none, one, or more), whether
// the field takes addresses or not; else null. Only the shape counts here, not the length
// the server takes: an address too long to invite still names nobody but its owner.
function showingAddress(input, people) {
  const address = normalizeAddress(input)
  if (!fullAddress(address)) return null
  return people.filter((person) => normalizeAddress(person.email) === address).map((person) => person.id)
}

function markFor(typed, listed, offer, showing) {
  if (offer) return OFFER
  if (!typed || listed.length === 0) return null
  if (showing === null) return listed[0]
  return listed.find((id) => showing.includes(id)) ?? null
}

function statusFor({ typed, listed, offer, matching, offered, showing, chosen }) {
  if (!typed || offer) return ""
  if (offered.state === "full") return "full"
  if (offered.state === "taken" || showing?.some((id) => chosen.includes(id))) return "chosen"
  if (listed.length > 0) return ""
  return matching.length > 0 ? "chosen" : "empty"
}

// What the arrow keys mark next: `order` is what the list shows from top to bottom,
// `current` the mark (null: none), `delta` +1 down or -1 up. It wraps around; a mark
// that left the list counts as none.
export function stepMark(order, current, delta) {
  if (order.length === 0) return null
  const index = order.indexOf(current)
  if (index === -1) return delta > 0 ? order[0] : order[order.length - 1]
  return order[(index + delta + order.length) % order.length]
}

// A text with its %{key} places filled in, as typed: a replacement given as text would
// read $& $' $` and $$ in an address (characters the local part may hold) as patterns.
export function filled(text, values = {}) {
  return Object.entries(values).reduce(
    (result, [key, value]) => result.replaceAll(`%{${key}}`, () => String(value ?? "")),
    String(text ?? "")
  )
}
