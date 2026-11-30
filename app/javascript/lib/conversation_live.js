// What an open conversation does with the posts that reach it
// (conversation_live_controller). Pure, so the rules are tested without a
// browser (spec/javascript/lib/conversation_live.test.js).
//
// A post is an element with data-conversation-post (its kind), data-position
// (its place in the conversation), and data-conversation-post-own on the
// reader's own posts. The list may also hold the "Neu" divider
// (data-conversation-new-divider), which belongs right in front of a post.
// A post a live answer brought carries data-conversation-arrived (markArrived).

const isPost = (element) => Boolean(element?.dataset && "conversationPost" in element.dataset)
const isDivider = (element) => Boolean(element?.dataset && "conversationNewDivider" in element.dataset)
const positionOf = (element) => Number(element.dataset.position)

// The element a post at `position` goes in front of, among the list's
// children in their order: the first post with a greater position (or the
// divider right in front of it), null for the end of the list.
export function placeFor(children, position) {
  for (let index = 0; index < children.length; index++) {
    const child = children[index]
    if (!isPost(child) || positionOf(child) <= position) continue

    const before = children[index - 1]
    return isDivider(before) ? before : child
  }
  return null
}

// Puts posts into the list in the order of the conversation, wherever answers
// arrive from and in whatever order they arrive (a reply's answer, a live
// answer, a click on "load new"). Turbo's append would move a post the list
// already holds to the end, behind newer ones. A post the list holds is
// replaced where it stands. Returns the posts that were new to the list.
export function mergePosts(list, posts) {
  const added = []
  for (const post of posts) {
    if (!isPost(post)) continue

    const children = Array.from(list.children)
    const present = children.find((child) => child.id === post.id)
    if (present) {
      present.replaceWith(post)
      continue
    }
    list.insertBefore(post, placeFor(children, positionOf(post)))
    added.push(post)
  }
  return added
}

// The newest post among `posts` (by position), or null.
export function newestPost(posts) {
  let newest = null
  for (const post of posts) {
    if (isPost(post) && (!newest || positionOf(post) > positionOf(newest))) newest = post
  }
  return newest
}

// What a live answer brings that is news to the reader: the messages of
// others, as { id, position } (one's own reply is no news to its author, a
// system entry is no message).
export function arrivals(posts) {
  return posts
    .filter((post) => isPost(post) && post.dataset.conversationPost === "message" && !("conversationPostOwn" in post.dataset))
    .map((post) => ({ id: post.id, position: positionOf(post) }))
}

// The messages announced so far and those that arrived, once each, oldest first.
export function announce(announced, arrived) {
  const byId = new Map(announced.map((entry) => [entry.id, entry]))
  for (const entry of arrived) byId.set(entry.id, entry)
  return Array.from(byId.values()).sort((a, b) => a.position - b.position)
}

// Marks the posts a live answer brought: they arrived by themselves, nobody
// asked for them. The mark is on the element, so it goes when an answer of
// the reader's own draws the post again (mergePosts replaces it where it
// stands). Returns the posts.
export function markArrived(posts) {
  for (const post of posts) if (isPost(post)) post.dataset.conversationArrived = "true"
  return posts
}

// Whether a post arrived by itself. conversation_read_controller asks this
// when it books the read of the newest post: showing what arrived is the
// page's doing, and says nothing about a person being there.
export function arrivedByItself(post) {
  return isPost(post) && "conversationArrived" in post.dataset
}

// What stays announced once the read is booked up to `position`.
export function unseenAfter(announced, position) {
  return announced.filter((entry) => entry.position > position)
}

// The words of the line: the form for one or for more, %{count} filled in.
export function noticeText(count, { one, other }) {
  return (count === 1 ? one : other).replace("%{count}", String(count))
}

// An answer worth asking for again, later: a timeout, a throttle, a server error.
export function retryable(status) {
  return status === 408 || status === 429 || (status >= 500 && status < 600)
}
