// What a starter question does once it reaches the assistant's lane
// (assistant_panel_controller#askQuestion; the questions stand on the overview and in the
// lane's empty state, Overview::StarterQuestionsComponent). Pure, so the rule is pinned
// without a browser (spec/javascript/lib/assistant_starter.test.js).
//
// A draft is never overwritten and never sent along: text in the field, a reference added
// to the coming message, or a message on its way. With one, the click only opens the lane
// ("open"). Without one the question starts a thread of its own: sent straight into the
// field when the lane already shows the form of a new thread ("send"), else after the lane
// has loaded that form ("new_thread").
export function starterStep({ fieldText = "", referenceCount = 0, submitting = false, composerIsNewChat = false } = {}) {
  if (submitting) return "open"
  if (fieldText.trim() !== "" || referenceCount > 0) return "open"

  return composerIsNewChat ? "send" : "new_thread"
}
