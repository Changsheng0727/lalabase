# frozen_string_literal: true

# Where a conversation of a person is, above the organisations (the inbox at /inbox,
# ?conversation=<id>): the organisation in which the person reads it, or nil.
# Entry point: call
#
# Stays inside the tenant, as Notifications::Selection does: it goes through the
# person's active organisations and asks, in each of them under
# ActsAsTenant.with_tenant, the read rule
# (Conversation.visible_to). No query reads across organisations, and an id that is
# malformed, unknown, another person's or of an organisation the person left is nil
# alike, so no answer tells one from the other.
#
# It does not ask the switch: whether conversations are on in the organisation it finds is
# the door's question (AllInboxesController#conversation_lane_organisation), as the
# reader of a conversation never asks it.
module Conversations
  class Locate
    def self.call(user:, id:)
      new(user: user, id: id).call
    end

    def initialize(user:, id:)
      @user = user
      @id = id
    end

    def call
      uuid = Lalabase::Uuid.dashed(@id.is_a?(String) ? @id : nil)
      return if @user.nil? || uuid.nil?

      @user.active_organisations.order(:name, :id).find { |organisation| conversations_in_organisation(organisation, uuid) }
    end

    private

    # Named so the loop per organisation has its own frame in the Prosopite stack
    # (spec/support/prosopite.rb): bounded by the person's organisations.
    def conversations_in_organisation(organisation, uuid)
      ActsAsTenant.with_tenant(organisation) { Conversation.visible_to(@user).where(id: uuid).exists? }
    end
  end
end
