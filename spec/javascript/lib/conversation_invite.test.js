// What: the field of "An" in the form that starts a conversation.
// Type: node:test unit spec, no browser.
// Why: a full address that matches nobody the person may see is offered as an
//   invitation, never one the server refuses, never twice and never past the
//   most one write takes; an address a listed person shows is that person, and
//   the list narrows by name and shown address, keeping whoever is chosen.
import { test } from "node:test"
import assert from "node:assert/strict"
import {
  fullAddress, inviteOffer, normalizeAddress, personShown, withAddress
} from "../../../app/javascript/lib/conversation_invite.js"

test("spells an address the way the server stores it", () => {
  assert.equal(normalizeAddress("  Gast@Example.COM "), "gast@example.com")
  assert.equal(normalizeAddress(undefined), "")
})

test("takes only a full address: the server's shape, a dot behind the @, at most the length handed in", () => {
  assert.equal(fullAddress("gast@example.com"), true)
  assert.equal(fullAddress("gast@example"), false)
  assert.equal(fullAddress("gast@"), false)
  assert.equal(fullAddress("gast example@example.com"), false)
  assert.equal(fullAddress(`${"a".repeat(244)}@example.com`, 255), false)
  assert.equal(fullAddress(`${"a".repeat(243)}@example.com`, 255), true)
})

test("offers no address longer than the server takes", () => {
  assert.equal(inviteOffer("gast@example.com", { maxLength: 15 }).state, "none")
  assert.equal(inviteOffer("gast@example.com", { maxLength: 16 }).state, "new")
})

test("offers nothing until the address is full", () => {
  assert.deepEqual(inviteOffer("", {}), { address: "", state: "none" })
  assert.deepEqual(inviteOffer("gast@exa", {}), { address: "gast@exa", state: "none" })
  assert.deepEqual(inviteOffer("Ben", {}), { address: "ben", state: "none" })
})

test("offers a new invitation for an address nobody listed shows", () => {
  assert.deepEqual(inviteOffer(" Gast@Example.com ", { shown: ["ben@example.com"] }),
    { address: "gast@example.com", state: "new" })
})

test("leaves an address a listed person shows to that person", () => {
  assert.equal(inviteOffer("Ben@Example.com", { shown: ["ben@example.com"] }).state, "known")
})

test("offers an address once, and none past the most one write takes", () => {
  assert.equal(inviteOffer("gast@example.com", { invited: ["gast@example.com"] }).state, "invited")
  assert.equal(inviteOffer("neu@example.com", { invited: ["a@example.com", "b@example.com"], max: 2 }).state, "full")
  assert.equal(inviteOffer("neu@example.com", { invited: ["a@example.com"], max: 2 }).state, "new")
})

test("narrows the list by a part of the name or the shown address, and keeps the chosen", () => {
  const ben = { name: "Ben Schreiber", email: "ben@example.com" }
  assert.equal(personShown("", ben), true)
  assert.equal(personShown("schrei", ben), true)
  assert.equal(personShown("BEN@", ben), true)
  assert.equal(personShown("clara", ben), false)
  assert.equal(personShown("clara", { ...ben, chosen: true }), true)
  assert.equal(personShown("ben@", { name: "Ben", email: "" }), false)
})

test("fills the address into a text", () => {
  assert.equal(withAddress("%{address} einladen", "gast@example.com"), "gast@example.com einladen")
})

// The local part of an address may hold $ & ' and `, which a replacement text reads as
// patterns ($& the match, $' and $` the text around it): the address stands as typed.
test("fills in an address with dollar signs as it was typed", () => {
  for (const address of ["a$&b@example.com", "a$'b@example.com", "a$`b@example.com", "a$$b@example.com"]) {
    assert.equal(withAddress("Einladung an %{address} entfernen", address), `Einladung an ${address} entfernen`)
  }
})
