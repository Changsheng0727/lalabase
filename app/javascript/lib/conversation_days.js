// Which posts of an open conversation show the line of their day
// (conversation_days_controller). Pure, so the rule is pinned without a browser
// (spec/javascript/lib/conversation_days.test.js).
//
// A post is an element with data-conversation-day (the calendar day it was
// written on, as the server names it: an ISO date in the reader's zone) and,
// inside it, the line of that day (data-conversation-day-line). Every post
// brings its line, because posts reach the page in several answers (the page,
// older ones on top, a reply, a live load) and no answer knows what stands
// beside its posts on the page. Here the page decides, over all of them: the
// line shows at the first post of each day, and at no other.
//
// The days are compared as the server wrote them, never read as dates: the
// reader's zone is the server's to know, and a browser in another zone would
// put a post near midnight on another day than its line says.

const HIDDEN = "hidden"
const LINE = "[data-conversation-day-line]"

// For the days of the posts in their order: whether each one opens its day.
export function opensDay(days) {
  return days.map((day, index) => index === 0 || day !== days[index - 1])
}

// Shows the line of a day at the first post of that day and hides it at the
// others. `posts` in the order of the page. A post without a line is counted
// and left alone.
export function drawDayLines(posts) {
  const opens = opensDay(posts.map((post) => post.dataset.conversationDay))
  posts.forEach((post, index) => {
    post.querySelector(LINE)?.classList.toggle(HIDDEN, !opens[index])
  })
}
