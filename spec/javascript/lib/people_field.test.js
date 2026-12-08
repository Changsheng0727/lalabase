// What: the rules of a people field ("An" of the form that starts a conversation).
// Type: node:test unit spec, no browser.
// Why: the list shows whoever matches what is typed and is no chip yet; a full address
//   that matches nobody the person may see is offered as an entry of its own, never one
//   the server refuses, never twice and never past the most one write takes; an address
//   a listed person shows is that person; Enter takes what the field marks, and a typed
//   address is never lost to a person a part of it happens to find.
import { test } from "node:test"
import assert from "node:assert/strict"
import {
  OFFER, addressOffer, filled, fullAddress, listFor, normalizeAddress, personMatches, stepMark
} from "../../../app/javascript/lib/people_field.js"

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
  assert.equal(addressOffer("gast@example.com", { maxLength: 15 }).state, "none")
  assert.equal(addressOffer("gast@example.com", { maxLength: 16 }).state, "new")
})

test("offers nothing until the address is full", () => {
  assert.deepEqual(addressOffer("", {}), { address: "", state: "none" })
  assert.deepEqual(addressOffer("gast@exa", {}), { address: "gast@exa", state: "none" })
  assert.deepEqual(addressOffer("Ben", {}), { address: "ben", state: "none" })
})

test("offers a new entry for an address nobody listed shows", () => {
  assert.deepEqual(addressOffer(" Gast@Example.com ", { shown: ["ben@example.com"] }),
    { address: "gast@example.com", state: "new" })
})

test("leaves an address a listed person shows to that person", () => {
  assert.equal(addressOffer("Ben@Example.com", { shown: ["ben@example.com"] }).state, "known")
})

test("offers an address once, and none past the most one write takes", () => {
  assert.equal(addressOffer("gast@example.com", { taken: ["gast@example.com"] }).state, "taken")
  assert.equal(addressOffer("neu@example.com", { taken: ["a@example.com", "b@example.com"], max: 2 }).state, "full")
  assert.equal(addressOffer("neu@example.com", { taken: ["a@example.com"], max: 2 }).state, "new")
})

test("finds a person by a part of the name, of the whole name or of the shown address", () => {
  const ben = { name: "B. Schreiber", fullName: "Ben Schreiber", email: "ben@example.com" }
  assert.equal(personMatches("", ben), true)
  assert.equal(personMatches("schrei", ben), true)
  assert.equal(personMatches("BEN@", ben), true)
  assert.equal(personMatches("clara", ben), false)
  assert.equal(personMatches("ben@", { name: "Ben", email: "" }), false)
  // The reader's spelling shortens the first name; the whole name still finds the person.
  assert.equal(personMatches("ben s", ben), true)
  assert.equal(personMatches("x", { name: "Ben", fullName: null, email: null }), false)
})

const ada = { id: "a", name: "Ada Autorin", fullName: "Ada Autorin", email: "ada@example.com" }
const ben = { id: "b", name: "Ben Leser", fullName: "Ben Leser", email: "" }
const bea = { id: "c", name: "Bea Beispiel", fullName: "Bea Beispiel", email: "bea@example.com" }
const people = [ada, ben, bea]
const takesAddresses = { taken: [], own: ["ich@example.com"], max: 2, maxLength: 255 }

test("lists everybody while nothing is typed, and marks nobody", () => {
  assert.deepEqual(listFor("", { people }), { people: ["a", "b", "c"], offer: null, marked: null, status: "" })
  assert.deepEqual(listFor("   ", { people }).people, ["a", "b", "c"])
})

test("lists whoever matches in the order handed in, and marks the first for Enter", () => {
  assert.deepEqual(listFor("be", { people }), { people: ["b", "c"], offer: null, marked: "b", status: "" })
})

test("leaves a person out who is a chip already", () => {
  assert.deepEqual(listFor("", { people, chosen: ["b"] }).people, ["a", "c"])
  assert.deepEqual(listFor("be", { people, chosen: ["b"] }), { people: ["c"], offer: null, marked: "c", status: "" })
})

test("says why the list is empty: nobody matches, or the match stands in the field", () => {
  assert.equal(listFor("zoe", { people }).status, "empty")
  assert.equal(listFor("ben", { people, chosen: ["b"] }).status, "chosen")
  // Nothing typed and everybody chosen: nothing to say.
  assert.deepEqual(listFor("", { people, chosen: ["a", "b", "c"] }), { people: [], offer: null, marked: null, status: "" })
})

test("offers no address in a field that takes none", () => {
  assert.deepEqual(listFor("gast@example.com", { people }), { people: [], offer: null, marked: null, status: "empty" })
})

test("offers a full address nobody listed shows, and Enter takes it", () => {
  assert.deepEqual(listFor(" Gast@Example.com ", { people, addresses: takesAddresses }),
    { people: [], offer: "gast@example.com", marked: OFFER, status: "" })
})

test("shows the person for the address they show, and offers nothing", () => {
  assert.deepEqual(listFor("ADA@example.com", { people, addresses: takesAddresses }),
    { people: ["a"], offer: null, marked: "a", status: "" })
})

// "a@example.com" is a part of the addresses Ada and Bea show. A full address is typed
// to be taken, so Enter takes the offer, not a person it also finds.
test("marks the offer where a part of a full address also finds a person", () => {
  const found = listFor("a@example.com", { people, addresses: takesAddresses })
  assert.deepEqual(found.people, ["a", "c"])
  assert.equal(found.offer, "a@example.com")
  assert.equal(found.marked, OFFER)
})

// A full address that cannot be offered (the field holds the most addresses, or it stands
// there already) is still typed to be taken: Enter takes nobody a part of it finds, and the
// list says why it offers nothing.
test("takes no person a part of a full address finds where the address cannot be offered", () => {
  const full = listFor("a@example.com", { people, addresses: { ...takesAddresses, taken: ["x@example.com", "y@example.com"] } })
  assert.deepEqual(full, { people: ["a", "c"], offer: null, marked: null, status: "full" })

  const taken = listFor("a@example.com", { people, addresses: { ...takesAddresses, taken: ["a@example.com"] } })
  assert.deepEqual(taken, { people: ["a", "c"], offer: null, marked: null, status: "chosen" })
})

// "da@example.com" is a part of the address Ada shows and the whole address Dan shows: Enter
// takes Dan, not Ada, who stands above him in the list.
test("marks the person who shows a typed full address, not one listed above who shows more", () => {
  const dan = { id: "d", name: "Dan Dax", fullName: "Dan Dax", email: "da@example.com" }
  const found = listFor("da@example.com", { people: [...people, dan], addresses: takesAddresses })
  assert.deepEqual(found, { people: ["a", "d"], offer: null, marked: "d", status: "" })
  assert.equal(listFor("da@example.com", { people: [...people, dan], addresses: takesAddresses, chosen: ["d"] }).marked, null)
})

// A field that takes no addresses (a guest's "An") still reads a typed full address as one
// person: the one who shows it, never one a part of it finds.
test("marks only the person who shows a typed full address in a field that takes none", () => {
  const dan = { id: "d", name: "Dan Dax", fullName: "Dan Dax", email: "da@example.com" }
  assert.deepEqual(listFor("da@example.com", { people: [...people, dan] }), { people: ["a", "d"], offer: null, marked: "d", status: "" })
  assert.deepEqual(listFor("a@example.com", { people }), { people: ["a", "c"], offer: null, marked: null, status: "" })
})

// The person who shows the typed address is a chip already: the list says so beside the
// people a part of the address finds, as it does for an address that is a chip.
test("says that the person who shows a typed full address stands in the field", () => {
  const dan = { id: "d", name: "Dan Dax", fullName: "Dan Dax", email: "da@example.com" }
  const everybody = [...people, dan]
  assert.deepEqual(listFor("da@example.com", { people: everybody, addresses: takesAddresses, chosen: ["d"] }),
    { people: ["a"], offer: null, marked: null, status: "chosen" })
  assert.deepEqual(listFor("da@example.com", { people: everybody, chosen: ["d"] }),
    { people: ["a"], offer: null, marked: null, status: "chosen" })
})

test("never offers the reader's own address, an address twice, or one past the limit", () => {
  assert.deepEqual(listFor("ich@example.com", { people, addresses: takesAddresses }),
    { people: [], offer: null, marked: null, status: "empty" })
  assert.deepEqual(listFor("gast@example.com", { people, addresses: { ...takesAddresses, taken: ["gast@example.com"] } }),
    { people: [], offer: null, marked: null, status: "chosen" })
  assert.deepEqual(listFor("neu@example.com", { people, addresses: { ...takesAddresses, taken: ["x@example.com", "y@example.com"] } }),
    { people: [], offer: null, marked: null, status: "full" })
})

test("moves the mark down and up, and around the ends", () => {
  const order = ["a", "b", OFFER]
  assert.equal(stepMark(order, null, 1), "a")
  assert.equal(stepMark(order, null, -1), OFFER)
  assert.equal(stepMark(order, "a", 1), "b")
  assert.equal(stepMark(order, OFFER, 1), "a")
  assert.equal(stepMark(order, "a", -1), OFFER)
  // A mark that left the list counts as none.
  assert.equal(stepMark(order, "gone", 1), "a")
  assert.equal(stepMark([], "a", 1), null)
})

test("fills the places of a text", () => {
  assert.equal(filled("%{address} einladen", { address: "gast@example.com" }), "gast@example.com einladen")
  assert.equal(filled("%{name} entfernen", { name: "Ben Leser" }), "Ben Leser entfernen")
  assert.equal(filled(undefined, { name: "Ben" }), "")
})

// The local part of an address may hold $ & ' and `, which a replacement text reads as
// patterns ($& the match, $' and $` the text around it): the address stands as typed.
test("fills in an address with dollar signs as it was typed", () => {
  for (const address of ["a$&b@example.com", "a$'b@example.com", "a$`b@example.com", "a$$b@example.com"]) {
    assert.equal(filled("Einladung an %{address} entfernen", { address }), `Einladung an ${address} entfernen`)
  }
})
