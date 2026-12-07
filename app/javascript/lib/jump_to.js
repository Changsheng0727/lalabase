// A jump to another part of the page that leaves the address alone, for
// scroll_into_view_controller and the line "n new messages" of an open
// conversation (conversation_live_controller).
//
// The target lands below the fixed head of the phone shell (layouts/_mobile_header,
// pinned to the top below 1024 px), with a little room above it, and takes the
// focus, so a keyboard or screen reader user goes on from there. Until 2026-12-07
// only the conversation kept below that head: the jump to the pending invitations
// put their heading under it.

// The room the target keeps above itself.
export const JUMP_GAP_PX = 8

// How much of the top of the window the fixed head of the phone shell covers.
// Nothing on a desk, where that head is not drawn and has no box.
export function coveredAbove(doc = document) {
  const head = doc.querySelector(".mobile-page-head")
  return head ? Math.max(head.getBoundingClientRect().bottom, 0) : 0
}

// `behavior` as scrollIntoView takes it ("smooth"); left out, the browser's own.
// `doc` is the target's document; a test hands in a fake one.
export function jumpTo(target, { behavior, doc = target.ownerDocument } = {}) {
  target.style.scrollMarginTop = `${coveredAbove(doc) + JUMP_GAP_PX}px`
  target.scrollIntoView(behavior ? { block: "start", behavior } : { block: "start" })
  // Focusable for this jump only: left in place, the target would take the focus of
  // every click inside it (Safari does not focus links on click). Only a tabindex set
  // here goes.
  if (!target.hasAttribute("tabindex")) {
    target.setAttribute("tabindex", "-1")
    target.addEventListener("blur", () => target.removeAttribute("tabindex"), { once: true })
  }
  target.focus({ preventScroll: true })
}
