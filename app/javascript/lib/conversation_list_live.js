// When the open list of the conversations asks the server for its rows again
// (conversation_list_live_controller). Pure, so the rules are tested without
// a browser (spec/javascript/lib/conversation_list_live.test.js).
//
// No stream may carry a conversation, so the list hears only that something
// changed: the number of unread conversations in the navigation
// (notifications:count-updated), the tab being looked at again, the
// reader's own reply in the lane beside it, or a read booked from that lane
// where no number says it. Then it asks over HTTP, where the server asks the
// read rule.
//
// The state is a plain object, and every rule returns a new one:
//   known    the number of unread conversations the list last heard (the one
//            the rows were drawn with at the start), null when nobody said it
//   behind   something changed since the rows were asked for: ask
//   refused  the last answer refused (a session that ended): only a new
//            number or a reply the server took asks again, not a look at
//            the tab
//   over     the page is no longer what the server shows here (conversations
//            switched off, a redirect): nothing asks again
//   pause    how long to wait before asking again after the next failure
import { retryable } from "conversation_live"

export const FIRST_RETRY_MS = 1000
export const LAST_RETRY_MS = 30_000

const MARKUP = "text/html"

// The state of a list that was just drawn, with `messages` unread conversations.
export function watch(messages) {
  return { known: Number.isFinite(messages) ? messages : null, behind: false, refused: false, over: false, pause: FIRST_RETRY_MS }
}

// The navigation said its numbers. Only another number of unread conversations
// is news to the list: the event carries the notifications too, and is raised
// again whenever its frame is drawn, with the same numbers.
export function heard(state, messages) {
  if (typeof messages !== "number" || !Number.isFinite(messages) || messages === state.known) return state

  return { ...state, known: messages, behind: true, refused: false }
}

// The tab is looked at again. It asks once, whatever it heard: a signal can be
// lost on its way, and a hidden tab asked nothing. Not after an answer that
// refused: a person switching tabs would ask for the same 401 again and again.
export function lookedAt(state) {
  return state.refused ? state : { ...state, behind: true }
}

// The reader wrote a reply on this page, in the lane beside the list. Their
// own message is unread for nobody here, so it changes no number and no
// signal comes for it: the row would keep its place and its last line until
// somebody else writes. It asks once, through the gate of every signal
// (`due`): after a request under way, after a pause that grew (which stays
// as it is), never on a page that is over. A reply the server took also says
// the session is alive, so an earlier refusal no longer holds.
// In a conversation that was unread the reply books a read as well, and its
// answer writes no number: the list shows the row read at once, the count at
// "Nachrichten" follows when the page books its own read, and the list then
// asks a second time.
export function wrote(state) {
  return { ...state, behind: true, refused: false }
}

// A read was booked from the lane beside the list (conversation-read:read).
// Its answer draws the row of that conversation as it stands after the read.
// Where the navigation says a number (the list of an organisation), the read
// changes that number and `heard` asks. Above the organisations nobody says
// one: the read itself asks, once, so whatever crossed it on the way (a list
// asked for before the read was booked, a row drawn from an older answer) is
// drawn over. A read the server booked also says the session is alive.
// A request under way when the read is booked is marked stale by the
// controller, here and in the list of an organisation alike (`current`).
export function readBooked(state) {
  return state.known === null ? { ...state, behind: true, refused: false } : state
}

// Whether to ask now. One request at a time, none during a pause after a
// failure, none from a tab nobody looks at.
export function due(state, { visible, busy, waiting }) {
  return !state.over && state.behind && visible && !busy && !waiting
}

// A request leaves. What is heard from here on is news again, so a signal
// that arrives while the request is under way asks once more after it.
export function asking(state) {
  return { ...state, behind: false }
}

// What an answer is, before anything of it is read:
//   "leave"    a redirect, not followed: the server shows something else here
//              (a member who was deactivated is sent to the picker)
//   "gone"     404: the list is gone (conversations were switched off, the
//              organisation it was narrowed to left the person's reach)
//   "again"    a timeout, a throttle, a server error: worth asking later
//   "refused"  anything else that is not the list (401: the session ended)
//   "draw"     markup
export function verdict({ type, status, contentType }) {
  if (type === "opaqueredirect") return "leave"
  if (status === 404) return "gone"
  if (retryable(status)) return "again"
  if (status < 200 || status >= 300) return "refused"

  return String(contentType || "").startsWith(MARKUP) ? "draw" : "refused"
}

// Whether an answer is still this page's to draw: of the request under way,
// on a page that still listens, for the list element the request was sent
// for, and not asked for before a read that was booked meanwhile
// (`request.stale`: its rows would call unread what was just read). Anything
// else is dropped, and asked for again.
export function current(request, { underWay, listening, list }) {
  return Boolean(listening && request && !request.stale && underWay === request && list && list === request.list)
}

// Whether the page leaves after a request that ended this way: the server
// shows something else at this address (a redirect), or the list is gone (a
// 404: conversations were switched off, or the organisation the list was
// narrowed to left the person's reach). Its rows must not stay on screen: they
// name what the person may no longer read. The visit shows what is there now.
export function leaves(outcome) {
  return outcome === "leave" || outcome === "gone"
}

// The state after a request ended:
//   "drawn"    the answer stands on the page
//   "dropped"  the answer was for a list that was swapped meanwhile: ask again
//   "again"    it failed on the way or at the server: ask again after `pause`
//              (read from the state BEFORE this call), which grows
//   "refused"  no answer: stop until the next signal, and drop the one that
//              came while the request was under way (it would meet the same)
//   "gone", "leave"  over: the page leaves (`leaves`)
//   "broken"   an error of the page's own code: not asked again, it would
//              fail the same way; the next signal asks
export function settled(state, outcome) {
  switch (outcome) {
    case "drawn": return { ...state, refused: false, pause: FIRST_RETRY_MS }
    case "dropped": return { ...state, behind: true }
    case "again": return { ...state, behind: true, pause: Math.min(state.pause * 2, LAST_RETRY_MS) }
    case "refused": return { ...state, behind: false, refused: true }
    case "gone":
    case "leave": return { ...state, behind: false, over: true }
    case "broken": return { ...state, behind: false }
    default: throw new Error(`conversation_list_live: unknown outcome ${outcome}`)
  }
}
