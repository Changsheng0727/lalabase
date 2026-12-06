# frozen_string_literal: true

# The translations of a message a reader asked for, kept at the message: one
# text per language ({ "de" => "..." }). On the row of the post, beside its plain
# text mirror, so a translation goes with its message whichever way the message
# is deleted (the model or the cascade of the database), and no second table
# holds what was written in a conversation.
#
# Without a default: no row is rewritten, and nil reads as "none"
# (ConversationPost#translation_into).
class AddTranslationsToConversationPosts < ActiveRecord::Migration[8.1]
  def change
    add_column :conversation_posts, :translations, :jsonb
  end
end
