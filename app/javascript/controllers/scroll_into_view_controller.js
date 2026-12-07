import { Controller } from "@hotwired/stimulus"
import { jumpTo } from "jump_to"

/**
 * Scroll Into View Controller
 *
 * A jump to another part of the page that leaves the address alone. A native #anchor
 * pushes a history entry: on a lane page Back then counts as a lane change and reloads the
 * lane (a comment draft is gone), and the hash rides along into addresses built from
 * window.location (review round 4 of #944). Inside a Turbo frame a bare #anchor does not
 * even jump: Turbo takes the click as a load of the frame.
 *
 * Mount it on a button or a link: data-scroll-into-view-target-value names the id to go
 * to. The target lands below the fixed head of a phone and gets the focus as well
 * (lib/jump_to.js), so a keyboard or screen reader user lands there too.
 */
export default class extends Controller {
  static values = { target: String }

  scroll(event) {
    event.preventDefault()
    const target = document.getElementById(this.targetValue)
    if (!target) return

    jumpTo(target, { behavior: "smooth" })
  }
}
