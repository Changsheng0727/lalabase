# frozen_string_literal: true

# Who may have a draft translated (Organisations::TranslationsController): every
# active member of the organisation. The door reads no record and no project, so
# there is no further right to ask: the text is the caller's own, typed into the
# request. Whether the organisation's AI can translate at all is not a right; the
# registry answers that (organisation.ai_available_for?(:draft_translation)).
class TranslationPolicy < ApplicationPolicy
  def create?
    return false unless organisation

    AccessCheck::ProjectAccessService.active_member?(user, organisation)
  end
end
