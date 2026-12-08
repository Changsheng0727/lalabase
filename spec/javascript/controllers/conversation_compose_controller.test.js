import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

// The form that starts a conversation above the organisations: "In" chooses the
// organisation. The choice points the form at that organisation's route, loads its part of
// the form with the people chosen so far and the organisation they came from, and lets
// "Senden" go once that part stands in the form. Without a choice the form has no address
// and waits.

const source = readFileSync(new URL('../../../app/javascript/controllers/conversation_compose_controller.js', import.meta.url), 'utf8')
  .replace(/^import .*\n/gm, '')
  .replace('export default class', 'class ConversationComposeController')

const Controller = runInNewContext(`${source}\nConversationComposeController`, { Controller: class {}, URL })

function classList() {
  const set = new Set()
  return { toggle(name, force) { if (force) set.add(name); else set.delete(name) }, has: (name) => set.has(name) }
}

function build({ value = '', chosen = [], invited = [] } = {}) {
  const options = {
    '': { value: '', dataset: {} },
    north: { value: 'north', dataset: { createUrl: '/org/north/conversations', recipientsUrl: '/org/north/conversations/recipients' } },
    south: { value: 'south', dataset: { createUrl: '/org/south/conversations', recipientsUrl: '/org/south/conversations/recipients' } },
    east: { value: 'east', dataset: { createUrl: '/org/east/conversations', recipientsUrl: '/org/east/conversations/recipients' } }
  }
  const select = { value, get selectedOptions() { return [options[this.value]] } }
  const frame = {
    src: null,
    emptied: false,
    removeAttribute(name) { if (name === 'src') this.src = null },
    replaceChildren() { this.emptied = true },
    querySelectorAll(selector) {
      if (this.emptied) return []
      // The people field keeps one hidden field per chip: the chosen people, the invited addresses.
      if (selector === 'input[name="conversation[invite_emails][]"]') return invited.map((address) => ({ value: address }))
      if (selector === 'input[name="conversation[recipient_ids][]"]') return chosen.map((id) => ({ value: id }))
      return [{ value: 'another field' }]
    }
  }
  const controller = new Controller()
  Object.assign(controller, {
    element: { action: '' },
    organisationTarget: select,
    recipientsTarget: frame,
    submitTarget: { disabled: true },
    hintTarget: { classList: classList() },
    reasonTarget: { classList: classList() },
    inviteNoteTarget: { classList: classList() },
    hasInviteNoteTarget: true,
    hasOrganisationTarget: true,
    hasRecipientsTarget: true,
    hasSubmitTarget: true,
    hasHintTarget: true,
    hasReasonTarget: true
  })
  controller.connect()
  return { controller, select, frame }
}

test('builds the address of the recipients with the chosen people and where they came from', () => {
  assert.equal(Controller.recipientsAddress('/org/s/conversations/recipients', [], null), '/org/s/conversations/recipients')
  assert.equal(
    Controller.recipientsAddress('/org/s/conversations/recipients', ['a', 'b'], 'n'),
    '/org/s/conversations/recipients?recipient_ids%5B%5D=a&recipient_ids%5B%5D=b&from=n'
  )
})

test('choosing an organisation points the form at it, loads its recipients and lets the form go once they stand', () => {
  const { controller, select, frame } = build()
  select.value = 'south'
  controller.choose()

  assert.equal(controller.element.action, '/org/south/conversations')
  assert.equal(frame.src, '/org/south/conversations/recipients')
  assert.equal(controller.submitTarget.disabled, true)
  controller.loaded({ target: frame })
  assert.equal(controller.submitTarget.disabled, false)
  assert.equal(controller.hintTarget.classList.has('hidden'), true)
  assert.equal(controller.reasonTarget.classList.has('hidden'), true)
})

test('a change of "In" sends the chosen people and the organisation they were chosen in', () => {
  const { controller, select, frame } = build({ value: 'north', chosen: ['ada', 'paul'] })
  select.value = 'south'
  controller.choose()

  assert.equal(frame.src, '/org/south/conversations/recipients?recipient_ids%5B%5D=ada&recipient_ids%5B%5D=paul&from=north')
})

test('taking the choice back leaves the form without an address and waiting', () => {
  const { controller, select, frame } = build({ value: 'north' })
  select.value = ''
  controller.choose()

  assert.equal(controller.element.action, '')
  assert.equal(frame.src, null)
  assert.equal(frame.emptied, true)
  assert.equal(controller.submitTarget.disabled, true)
  assert.equal(controller.reasonTarget.classList.has('hidden'), false)
})

// Review of PR 308 (finding 13): until the recipients of the chosen organisation stand in the
// form, the people and the project of the one chosen before do, and a quick "Senden" sent
// them to the other organisation's route.
test('"Senden" waits for the recipients of the organisation chosen last', () => {
  const { controller, select, frame } = build({ value: 'north' })
  controller.submitTarget.disabled = false
  select.value = 'south'
  controller.choose()
  assert.equal(controller.submitTarget.disabled, true)

  frame.src = 'http://x.test/org/north/conversations/recipients'
  controller.loaded({ target: frame })
  assert.equal(controller.submitTarget.disabled, true)

  frame.src = 'http://x.test/org/south/conversations/recipients?items=20'
  controller.loaded({ target: frame })
  assert.equal(controller.submitTarget.disabled, true)

  // What the page adds to every request (items) does not make it another address.
  frame.src = 'http://x.test/org/south/conversations/recipients?from=north&items=20'
  controller.loaded({ target: frame })
  assert.equal(controller.submitTarget.disabled, false)

  controller.loaded({ target: frame })
  assert.equal(controller.submitTarget.disabled, false)
})

// Review round 5 (finding 4): "In" changed twice before the frame loaded (the arrow keys on a
// closed select). The boxes are still those of the organisation the frame shows, so `from`
// names that one, not the organisation in between, whose part never stood in the form: else
// a person chosen there falls out without the line that says so.
test('a second change of "In" before the frame loaded names the organisation the frame still shows', () => {
  const { controller, select, frame } = build({ value: 'north', chosen: ['paul'] })
  select.value = 'south'
  controller.choose()
  select.value = 'east'
  controller.choose()

  assert.equal(frame.src, '/org/east/conversations/recipients?recipient_ids%5B%5D=paul&from=north')

  // Once the part of east stands in the form, the next change names east.
  frame.src = `http://x.test${frame.src}`
  controller.loaded({ target: frame })
  select.value = 'south'
  controller.choose()
  assert.equal(frame.src, '/org/south/conversations/recipients?recipient_ids%5B%5D=paul&from=east')

  // Taken back, the frame shows nobody's part.
  select.value = ''
  controller.choose()
  select.value = 'north'
  controller.choose()
  assert.equal(frame.src, '/org/north/conversations/recipients')
})

// The addresses invited so far go along to the next organisation's part of the form, which
// keeps them where the person may invite there.
test('a change of "In" sends the addresses invited so far', () => {
  const { controller, select, frame } = build({ value: 'north', chosen: ['ada'], invited: ['gast@example.com'] })
  select.value = 'south'
  controller.choose()

  assert.equal(frame.src,
    '/org/south/conversations/recipients?recipient_ids%5B%5D=ada&invite_emails%5B%5D=gast%40example.com&from=north')
  assert.equal(
    Controller.recipientsAddress('/org/s/conversations/recipients', [], 'n', ['a@example.com', 'b@example.com']),
    '/org/s/conversations/recipients?invite_emails%5B%5D=a%40example.com&invite_emails%5B%5D=b%40example.com&from=n'
  )
})

// The sentence above "Senden" says that an invitation makes a membership: shown while the
// form holds one, gone with the last, and with a choice of "In" taken back.
test('shows the sentence about invitations while the form holds one', () => {
  const { controller, select } = build({ value: 'north' })
  controller.invited({ detail: { people: [], addresses: ['gast@example.com'] } })
  assert.equal(controller.inviteNoteTarget.classList.has('hidden'), false)
  controller.invited({ detail: { people: ['ada'], addresses: [] } })
  assert.equal(controller.inviteNoteTarget.classList.has('hidden'), true)

  controller.invited({ detail: { people: [], addresses: ['a@example.com', 'b@example.com'] } })
  select.value = ''
  controller.choose()
  assert.equal(controller.inviteNoteTarget.classList.has('hidden'), true)
})
