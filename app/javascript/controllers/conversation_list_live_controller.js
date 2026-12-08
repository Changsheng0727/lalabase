import { Controller } from "@hotwired/stimulus"
import { asking, current, due, heard, leaves, lookedAt, readBooked, settled, verdict, watch, wrote } from "conversation_list_live"

// Keeps the open list of the conversations current without a conversation
// ever travelling on a stream. The count at "Nachrichten" follows a new
// message by itself (a broadcast of two numbers), the rows beside it could
// not: no stream may carry a conversation, and a conversation that is unread
// already is not announced again. So the list hears that something changed
// and asks for its rows again over HTTP, through the door every reader uses,
// where the server asks the read rule: the list's own address with live=1
// (the `url` value, written by the server), answered with the list alone.
//
// It sits on the element around the rows (organisations/conversations/index,
// and all_conversations/index above the organisations); the `list` target is
// the one element the answer replaces (the `_list` partial of each). The head
// with the "+", the lane beside
// the list, a draft typed in it, its caret and its scroll position are no part
// of the answer and stay as they are. The open row is marked again by its own
// opener, from the address of the page, when it connects (list-row).
//
// Rules (the pure ones live in lib/conversation_list_live.js):
// * It asks when the number of unread conversations in the navigation is
//   another one than the list knows (the window event
//   notifications:count-updated, `detail.messages`; `messages` is the number
//   the rows were drawn with), and when the tab is looked at again. It hears
//   the event, not an element a stream swaps. Never by the clock. Above the
//   organisations no such number stands on the page and the mount names none
//   (`messages` absent): there the list asks for the other reasons alone.
//   A message that changes no number moves no row until another reason asks:
//   one in a conversation that is unread already, and every one in a
//   conversation the person muted (it brings them no inbox row,
//   Notifications::ConversationNotifier). Accepted: no stream may say more.
// * It asks once after a reply the reader sent from the lane beside the
//   list: their own message changes no count, and its row now leads the
//   list with another last line. The answer of a reply that was written
//   names its post (X-Conversation-Sent). So it does after a change the reader
//   sent from the head of the conversation in the lane (a title, the label,
//   the archive, the people: X-Conversation-Changed), which a row shows too.
//   No other form of the page asks.
//   It goes through the gate of every signal (one request at a time, none
//   during a pause, none on a page that is over).
// * A read booked from the lane (conversation-read:read) draws its row by its
//   own answer. An answer of this list that was under way then is older than
//   the read: it is dropped and asked for again, or it would call unread what
//   was just read. Above the organisations the read also asks once, because
//   no number follows it there (lib: readBooked).
// * A hidden tab asks nothing. What it missed it asks once when it is shown.
// * One request at a time. A signal that arrives while one is under way asks
//   once more after it. On disconnect (a Turbo visit) the request is aborted.
// * The page asks as a script (X-Requested-With) and follows no redirect. A
//   session that ended answers 401, and that is no answer: nothing is drawn,
//   and nothing is asked again until the navigation says another number or
//   the server takes a reply of the reader (the session is alive then). A
//   redirect means the server shows something else here (a member who was
//   deactivated is sent to the organisation picker): the page leaves, as a
//   visit does. So does a 404 (conversations were switched off, the
//   organisation the list was narrowed to left the person's reach): rows that
//   stayed would name what the person may no longer read.
// * An answer is drawn only on the page that asked, into the list element the
//   request was sent for. An answer for a list that was swapped meanwhile is
//   dropped and asked for again.
// * A failure on the way or at the server (network, 408, 429, 5xx) is asked
//   again after a pause that grows. An error of this page's own code (drawing
//   an answer) is reported and not asked again: it would fail the same way.
//
// What it sends is the page's request, not the person's: the server counts it
// per person and leaves the session clock alone
// (Rack::Attack.conversation_list_live?). `data-conversation-list-live-asked`
// on the element counts the requests it sent, for the browser spec.
const COUNT_EVENT = "notifications:count-updated"
const SUBMIT_END = "turbo:submit-end"
// The header by which the answer to a reply names the post it wrote
// (Organisations::ConversationPostsController::SENT_HEADER).
const SENT = "X-Conversation-Sent"
// The header by which the answer to a change from the head of a conversation
// says that the conversation changed (ConversationHead::CHANGED_HEADER).
const CHANGED = "X-Conversation-Changed"
// A read was booked from the lane beside the list (conversation_read_controller).
const READ = "conversation-read:read"
const LIST = '[data-conversation-list-live-target~="list"]'
const ROW = "[data-conversation-row]"

// A request that failed on the network (fetch, or reading the body), as
// opposed to an error of this controller's own code.
class Unreachable extends Error {}

async function overTheNetwork(step) {
  try {
    return await step()
  } catch (error) {
    if (error?.name === "AbortError") throw error
    throw new Unreachable(String(error?.message || error), { cause: error })
  }
}

export default class extends Controller {
  static targets = ["list"]
  static values = { url: String, messages: Number }

  connect() {
    this.listening = true
    this.request = null
    this.retryTimer = null
    this.sent = 0
    this.state = watch(this.hasMessagesValue ? this.messagesValue : null)
    this.onCount = (event) => this.countChanged(event)
    this.onVisibility = () => this.visibilityChanged()
    this.onSubmitEnd = (event) => this.submitEnded(event)
    this.onRead = () => this.readBooked()
    window.addEventListener(COUNT_EVENT, this.onCount)
    document.addEventListener("visibilitychange", this.onVisibility)
    // On the document: the lane with the reply form stands beside this element.
    document.addEventListener(SUBMIT_END, this.onSubmitEnd)
    document.addEventListener(READ, this.onRead)
  }

  disconnect() {
    this.listening = false
    this.cancel()
    window.removeEventListener(COUNT_EVENT, this.onCount)
    document.removeEventListener("visibilitychange", this.onVisibility)
    document.removeEventListener(SUBMIT_END, this.onSubmitEnd)
    document.removeEventListener(READ, this.onRead)
  }

  // The navigation said its two numbers (notification-count-data).
  countChanged(event) {
    this.state = heard(this.state, event.detail?.messages)
    this.next()
  }

  // A form of the page ended. Only a reply the server wrote, or a change of a
  // conversation it took, is news to the list.
  submitEnded(event) {
    const response = event.detail?.fetchResponse
    if (!event.detail?.success || !(response?.header?.(SENT) || response?.header?.(CHANGED))) return

    this.state = wrote(this.state)
    this.next()
  }

  // A read was booked from the lane. An answer under way was asked for before
  // it: dropped when it arrives, and asked for again (lib: current).
  readBooked() {
    if (this.request) this.request.stale = true
    this.state = readBooked(this.state)
    this.next()
  }

  // The tab was shown or hidden.
  visibilityChanged() {
    if (document.visibilityState === "visible") this.state = lookedAt(this.state)
    this.next()
  }

  next() {
    if (due(this.state, { visible: this.visible(), busy: Boolean(this.request), waiting: Boolean(this.retryTimer) })) this.load()
  }

  // Whether somebody can see what an answer would draw: the page is the one
  // on screen (no preview from Turbo's cache) in a tab that is looked at.
  visible() {
    return this.listening && this.element.isConnected && document.visibilityState !== "hidden" &&
      !document.documentElement.hasAttribute("data-turbo-preview")
  }

  async load() {
    const request = this.request = { abort: new AbortController(), list: this.list() }
    this.state = asking(this.state)
    this.element.dataset.conversationListLiveAsked = String(++this.sent)
    // How the request ended (lib: settled), null for one that was aborted.
    let outcome = "broken"
    try {
      const response = await overTheNetwork(() => fetch(this.urlValue, {
        signal: request.abort.signal, credentials: "same-origin", redirect: "manual",
        headers: { Accept: "text/html", "X-Requested-With": "XMLHttpRequest" }
      }))
      const what = verdict({ type: response.type, status: response.status, contentType: response.headers.get("Content-Type") })
      if (what !== "draw") {
        outcome = what
        return
      }

      const html = await overTheNetwork(() => response.text())
      if (!this.mine(request)) outcome = "dropped"
      else outcome = this.draw(html) ? "drawn" : "refused"
    } catch (error) {
      if (error?.name === "AbortError") outcome = null
      else if (error instanceof Unreachable) outcome = "again"
      // A bug of this page, not a failure on the way: asked again, it would
      // fail the same way on a growing pause for as long as the page is
      // open, in the person's request budget, and never show.
      else reportError(error)
    } finally {
      this.finish(request, outcome)
    }
  }

  // The request ended. One that was cancelled meanwhile (the page went) ends
  // nothing: its answer is nobody's.
  finish(request, outcome) {
    if (this.request !== request) return

    this.request = null
    if (!outcome) return

    const pause = this.state.pause
    this.state = settled(this.state, outcome)
    if (leaves(outcome)) return this.leave()
    if (outcome === "again") return this.wait(pause)
    this.next()
  }

  // Whether the answer to `request` is still this page's to draw.
  mine(request) {
    return current(request, { underWay: this.request, listening: this.listening && this.element.isConnected, list: this.list() })
  }

  // Puts the list of the answer in the place of the one on the page, and
  // nothing else. False for an answer that holds no list. A row that had the
  // focus (the keyboard walks the list) has it again.
  draw(html) {
    const template = document.createElement("template")
    template.innerHTML = html
    const fresh = template.content.querySelector(LIST)
    const list = this.list()
    if (!fresh || !list) return false

    const focused = list.contains(document.activeElement) ? document.activeElement.closest(ROW)?.id : null
    list.replaceWith(fresh)
    if (focused) document.getElementById(focused)?.querySelector("a")?.focus({ preventScroll: true })
    return true
  }

  wait(pause) {
    this.retryTimer = setTimeout(() => {
      this.retryTimer = null
      this.next()
    }, pause)
  }

  cancel() {
    this.request?.abort.abort()
    this.request = null
    clearTimeout(this.retryTimer)
    this.retryTimer = null
  }

  list() {
    return this.hasListTarget ? this.listTarget : null
  }

  // The server shows something else at this address now, or nothing any more:
  // the page leaves, and the visit takes the redirect or the 404 as a page does.
  leave() {
    this.listening = false
    this.cancel()
    window.Turbo.visit(window.location.href, { action: "replace" })
  }
}
