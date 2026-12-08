// What the field of "An" in the form that starts a conversation makes of what is typed
// (conversation_invite_controller): which people of the list stay shown, and whether a
// full address that matches nobody the person may see is offered as an invitation.
//
// The address rule mirrors Conversations::GuestInvitation on the server (a deliberate
// copy: the server decides, this only keeps the form from offering what it refuses):
// text without the blanks around it, in lower case, the shape URI::MailTo::EMAIL_REGEXP
// accepts and a dot in the part behind the @, at most `maxLength` characters (the
// server's GuestInvitation::MAX_ADDRESS_LENGTH, which the form hands in). The list of
// people compares only the address each person SHOWS (User#shown_email), never a login
// address that is hidden: a typed address that belongs to such an account is offered as
// an invitation like any other, so the form says nothing about who has an account.

const SHAPE = /^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$/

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
//   invited  already a chip
//   full     the form holds the most invitations one write takes
//   new      offered as an invitation
// `shown` holds the addresses the listed people show, `invited` the chips' addresses,
// `max` the most chips one write takes and `maxLength` the longest address.
export function inviteOffer(input, { shown = [], invited = [], max = Infinity, maxLength = Infinity } = {}) {
  const address = normalizeAddress(input)
  if (!fullAddress(address, maxLength)) return { address, state: "none" }
  if (shown.some((each) => normalizeAddress(each) === address)) return { address, state: "known" }
  if (invited.includes(address)) return { address, state: "invited" }
  if (invited.length >= max) return { address, state: "full" }
  return { address, state: "new" }
}

// Whether a listed person stays shown for `input`: nothing typed, a part of their name
// or of the address they show, in any case. A chosen person always stays.
export function personShown(input, { name = "", email = "", chosen = false } = {}) {
  const query = normalizeAddress(input)
  if (chosen || query === "") return true
  return String(name).toLowerCase().includes(query) || String(email).toLowerCase().includes(query)
}

// A text with %{address} filled in, as typed: a replacement given as text would read
// $& $' $` and $$ in the address (characters the local part may hold) as patterns.
export function withAddress(text, address) {
  return String(text ?? "").replaceAll("%{address}", () => address)
}
