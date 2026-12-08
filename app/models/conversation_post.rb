# frozen_string_literal: true

# One entry in a conversation: a message somebody wrote, or a system entry
# ("somebody was added").
#
# * A message has a text (the rich text `content`) and no system_event.
# * A system entry has a system_event and no text. It holds a key and ids
#   (subject_user, second_user, invitation), never a name and never a
#   sentence: the names are read when the entry is shown, so an erased account
#   reads as anonymous there too. The model holds only the shape of the key;
#   the list of keys comes with the change that writes the first one.
#
# The author is always a person (user). origin says through which door the
# post came; only `web` is written so far.
#
# ⚠️ For whoever writes the first one: the model holds the conversation and the
# invitation to the row's organisation. It does not check that the author, or
# the people a system entry is about (subject_user, second_user), belong to
# it: users carry no organisation. The writer takes the author from the
# signed-in participant and the others from the members it may pick from.
#
# On purpose this model has no embeddings (no fragments), no activity trail
# (not Trackable) and no file attachments: a conversation is not searched, not
# read by the assistant and not listed in a feed.
#
# Who reads a post is the rule of its conversation: .visible_to joins the
# conversation and merges Conversation.visible_to.
#
# THE ORDER of the posts of a conversation is `position` (1, 2, 3 in each
# conversation), taken when the post is created
# (Conversation.take_post_position!, which says why it is no time). One order
# for writing, listing, paging and reading up to a post: .in_order,
# .after_position and .before_position are its only spellings. created_at is
# the time a post shows and orders nothing.
#
# A message keeps the TRANSLATIONS its readers asked for (translations: one
# text per language, plain text). A post is never changed after it was written,
# so a translation never goes stale; the first one of a language is kept and
# shown to every reader who asks for that language (#keep_translation!).
# Whoever reads the message reads its translations: they are a column of this
# row and have no reader of their own. Who makes one, and when a provider is
# asked: Conversations::PostTranslation.
class ConversationPost < ApplicationRecord
  MESSAGE = 'message'
  SYSTEM = 'system'
  KINDS = [MESSAGE, SYSTEM].freeze
  ORIGINS = %w[web token assistant].freeze
  # A key, never a sentence: lower case, digits and underscores.
  SYSTEM_EVENT_FORMAT = /\A[a-z0-9_]{1,64}\z/

  # Declared BEFORE acts_as_tenant, and held to the row's organisation by
  # same_organisation_references (see Conversation).
  TENANT_REFERENCES = %i[conversation invitation].freeze

  belongs_to :conversation
  belongs_to :invitation, optional: true

  acts_as_tenant(:organisation)

  has_rich_text :content
  include RichTextEmbedGuard
  include RichTextBody

  # A system entry has no text. The mirror would ask for `content` and so
  # build an empty rich text record for it.
  skip_callback :save, :before, :extract_plain_text_content, if: :system?
  before_save :clear_system_entry_mirror, if: :system?
  # Last before the INSERT: the counter moves only for a post that is valid.
  before_create :take_position

  # A post keeps its place.
  attr_readonly :position

  belongs_to :user
  belongs_to :subject_user, class_name: 'User', optional: true
  belongs_to :second_user, class_name: 'User', optional: true

  validates :kind, inclusion: { in: KINDS }
  validates :origin, inclusion: { in: ORIGINS }
  validates :content, presence: true, if: :message?
  validates :system_event, presence: true, format: { with: SYSTEM_EVENT_FORMAT, allow_blank: true }, if: :system?
  validate :message_has_no_system_event
  validate :system_entry_has_no_text
  validate :same_organisation_references

  scope :visible_to, ->(user) { joins(:conversation).merge(Conversation.visible_to(user)) }

  # The newest MESSAGE of each of the conversations `conversation_ids`, one row per
  # conversation: conversation_id, user_id, position and last_line, its text cut by the
  # database to one character more than LAST_LINE_LENGTH (the plain mirror, never the rich
  # body), so the reader can tell a cut line from a line of exactly that length. A system
  # entry is no line. Only behind the rule, for a list that names a conversation's last
  # message (Conversations::LastMessages): ConversationPost.visible_to(user).newest_messages(ids).
  #
  # The posts it reads are one row of the index of the positions per conversation (newest
  # first, LIMIT 1, a LATERAL join from the conversations), however long the history: the
  # list asks this on every draw, and the DISTINCT ON it replaces read and sorted every
  # message of every listed conversation. Those rows stand in for the table
  # (FROM (...) conversation_posts), so the relation it is called on (the rule, the tenant)
  # applies to them and nothing else is read from the posts.
  #
  # The inner read is Arel and names no tenant, on purpose: the conversations it starts
  # from are read under the tenant (Conversation.where, default scope), and every row it
  # hands out passes the tenant and the rule of the relation outside. With the tenant
  # inside as well, the planner took the organisation for a rare value among the posts of
  # a conversation and read and sorted all of them instead of one row of the index.
  LAST_LINE_LENGTH = 120
  NEWEST_MESSAGE_COLUMNS = %i[id organisation_id conversation_id user_id position created_at].freeze
  scope :newest_messages, lambda { |conversation_ids|
    posts = arel_table
    newest = Arel::Table.new(:newest)
    last_line = Arel::Nodes::NamedFunction.new('LEFT', [posts[:plain_text_version], Arel::Nodes.build_quoted(LAST_LINE_LENGTH + 1)])
    latest = posts.project(*NEWEST_MESSAGE_COLUMNS.map { |column| posts[column] }, last_line.as('last_line'))
                  .where(posts[:conversation_id].eq(Conversation.arel_table[:id]).and(posts[:kind].eq('message')))
                  .order(posts[:position].desc).take(1)
    lateral = Arel::Nodes::InnerJoin.new(latest.lateral(newest.name), Arel::Nodes::On.new(Arel::Nodes::True.new))
    rows = Conversation.where(id: conversation_ids).joins(lateral)
                       .select(*NEWEST_MESSAGE_COLUMNS.map { |column| newest[column] }, newest[:last_line])
    from(rows, table_name).select(*%i[id conversation_id user_id position created_at last_line].map { |column| posts[column] })
  }

  # The order of a conversation's posts, oldest first, and its two cuts.
  scope :in_order, -> { order(position: :asc) }
  scope :after_position, ->(position) { where(arel_table[:position].gt(position)) }
  scope :before_position, ->(position) { where(arel_table[:position].lt(position)) }

  def message?
    kind == 'message'
  end

  def system?
    kind == 'system'
  end

  # The stored translation into `language` (a code of Translations::Languages),
  # nil while nobody asked for one.
  def translation_into(language)
    (translations || {})[language.to_s].presence
  end

  # Serialize provider calls for a single post and language across Rails workers.
  # A session lock leaves the provider call outside a database transaction.
  def with_translation_lock(language)
    key = ["conversation_post_translation:#{id}:#{language}"]
    self.class.with_connection do |connection|
      connection.exec_query('SELECT 1 FROM pg_advisory_lock(hashtextextended($1, 0))', 'Lock translation', key)
      begin
        yield
      ensure
        connection.exec_query('SELECT pg_advisory_unlock(hashtextextended($1, 0))', 'Unlock translation', key)
      end
    end
  end

  # Merge only a missing language. The named JSON bind is redacted by Rails
  # even at debug log level. Other languages and updated_at keep their values.
  def keep_translation!(language:, text:)
    patch = ActiveRecord::Relation::QueryAttribute.new('translations', { language.to_s => text },
                                                       self.class.type_for_attribute('translations'))
    sql = <<~SQL
      UPDATE conversation_posts SET translations = COALESCE(translations, '{}'::jsonb) || $1::jsonb
      WHERE id = $2 AND organisation_id = $3 AND (translations ->> $4) IS NULL
    SQL
    self.class.connection.exec_update(sql, 'Keep translation', [patch, id, organisation_id, language.to_s])
    self.translations = self.class.select(:translations).find(id).translations
    clear_attribute_change(:translations)
    translation_into(language)
  end

  private

  def take_position
    self.position = Conversation.take_post_position!(conversation_id)
  end

  def clear_system_entry_mirror
    self.plain_text_version = nil
    self.plain_text_word_count = nil
  end

  def message_has_no_system_event
    errors.add(:system_event, :not_for_a_message) if message? && !system_event.nil?
  end

  # Asks the association, not `content`: the reader would build the record.
  def system_entry_has_no_text
    errors.add(:content, :not_for_a_system_entry) if system? && rich_text_content&.body.present?
  end

  # The same check as in Conversation and the glossary, a copy on purpose.
  # Read without the tenant's scope: a conversation or an invitation of
  # another organisation must fail, not read as "no row".
  def same_organisation_references
    TENANT_REFERENCES.each do |name|
      reflection = self.class.reflect_on_association(name)
      reference = association(name)
      target = reference.target
      owner = if target&.new_record? && !reference.stale_target?
                target.organisation_id
              else
                id = public_send(reflection.foreign_key)
                next if id.blank? || !will_save_change_to_attribute?(reflection.foreign_key)

                ActsAsTenant.without_tenant { reflection.klass.unscoped.where(id: id).pick(:organisation_id) }
              end
      errors.add(name, :invalid) unless owner && owner == organisation_id
    end
  end
end
