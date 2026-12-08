// The line under the reader's own newest message ("Wer bis 11:34 nicht liest,
// wird nach seinen Einstellungen benachrichtigt."), drawn by
// conversation_after_send_controller. Pure, so the rule is pinned without a
// browser (spec/javascript/lib/conversation_after_send.test.js).
//
// Every message of the reader brings the line with it, empty
// (organisations/conversations/_after_send): its words (data-text) and the
// moment they stop being true (data-deadline, the time of the message plus the
// hour after which the others are told by mail, Conversations::MailJob). The
// page decides which one speaks, because messages reach it in several answers
// (the page, a reply, a live load) and no answer knows what stands below its
// own: the newest message on the page, when it is the reader's own and the
// moment has not passed. The next message, of anybody, takes the line away, and
// so does the moment. A system entry is no message and leaves the line where it
// is.
//
// The words are written as text into an element that stood empty on the page
// (aria-live="polite"): a screen reader reads a region whose content changes,
// not one that arrives full.

const LINE = "[data-conversation-after-send]"
const SYSTEM = "system"

// For the posts in the order of the page, each { kind, own, deadline } with the
// deadline in milliseconds (NaN for none): the index of the post that shows the
// line, or -1.
export function speakingIndex(posts, now) {
  for (let index = posts.length - 1; index >= 0; index -= 1) {
    const post = posts[index]
    if (post.kind === SYSTEM) continue

    return post.own && post.deadline > now ? index : -1
  }
  return -1
}

// Writes the line into the one post that shows it and empties it at every other
// post. `elements` in the order of the page. Answers how many milliseconds the
// line still holds, or null when no line stands.
export function drawAfterSend(elements, now) {
  const posts = elements.map((element) => ({
    kind: element.dataset.conversationPost,
    own: element.dataset.conversationPostOwn === "true",
    deadline: Date.parse(element.querySelector(LINE)?.dataset.deadline ?? "")
  }))
  const speaking = speakingIndex(posts, now)

  elements.forEach((element, index) => {
    const line = element.querySelector(LINE)
    if (!line) return

    const text = index === speaking ? line.dataset.text : ""
    if (line.textContent !== text) line.textContent = text
  })
  return speaking < 0 ? null : posts[speaking].deadline - now
}
