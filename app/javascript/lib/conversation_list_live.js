// When the open list of the conversations asks the server for its rows again
// (conversation_list_live_controller). Pure, so the rules are tested without
// a browser (spec/javascript/lib/conversation_list_live.test.js).
//
// No stream may carry a conversation, so the list hears only that something
// changed: the number of unread conversations in the navigation
// (notifications:count-updated), the tab being looked at again, or what the
// reader wrote in the lane beside it (a reply, a conversation they started).
// Then it asks over HTTP, where the server asks the read rule.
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

// Whether a form of the page that ended is news to the list: the server took
// what the reader wrote. `sent`: the answer names the post a reply wrote
// (X-Conversation-Sent). `start`: the form is the one that starts a
// conversation and stays in the lane (data-conversation-start: the list above
// the organisations, where the form posts to an organisation's route and
// cannot leave the frame for a page that controller does not draw); its new
// conversation is a row the list has not got. A form the server refused, and
// every other form of the page, asks nothing.
export function written({ success, sent, start } = {}) {
  return Boolean(success && (sent || start))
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
//   "gone"     404: conversations were switched off meanwhile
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
// for. Anything else is an answer for a list that was swapped meanwhile.
export function current(request, { underWay, listening, list }) {
  return Boolean(listening && request && underWay === request && list && list === request.list)
}

// The state after a request ended:
//   "drawn"    the answer stands on the page
//   "dropped"  the answer was for a list that was swapped meanwhile: ask again
//   "again"    it failed on the way or at the server: ask again after `pause`
//              (read from the state BEFORE this call), which grows
//   "refused"  no answer: stop until the next signal, and drop the one that
//              came while the request was under way (it would meet the same)
//   "gone", "leave"  over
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
