# frozen_string_literal: true

require 'rails_helper'

# What: a conversation is deleted in one place. Under app/ and lib/, outside
#   app/models, a destroy, destroy! or delete called on a conversation or on
#   conversations (Conversation.destroy(id) as well), and a destroy_all,
#   delete_all, destroy_by or delete_by called on conversations, stands in
#   Actors::DestroyConversation and nowhere else. The owner has to exist and
#   hold exactly one such call. There is no allow list.
# Why: the delete of a conversation takes everything of it for everybody in it.
#   Who may is ConversationPolicy#destroy?, asked under the lock of the row, and
#   what goes and what stays is the model's (Conversation#destroy: the posts with
#   their rich text, the inbox rows, an invitation sent for it alone). A second
#   caller would skip one or the other. Under app/ the class-level deletes
#   are refused by spec/architecture/conversation_visibility_guard_spec.rb as
#   well; that guard does not read lib/, this one does.
# How: syntax trees (Prism) of the Ruby files and of the tags of the templates;
#   no model is loaded. A receiver counts as a conversation by its NAME: a
#   variable, an instance variable or a method whose name ends in
#   "conversation" (@conversation, found_conversation, post.conversation), the
#   constant Conversation, and a lookup on conversations (find, find_by, first,
#   lock, ... on policy_scope(Conversation), on Conversation.visible_to(...),
#   on an association named ...conversations).
# Not seen: a conversation under another name (record.destroy!), a call built
#   at run time (send, public_send, method(:destroy)), a delete in SQL text,
#   a delete through another record (an organisation's database cascade), and
#   app/models, which owns the delete. A tripwire, not a proof.
module ConversationDeletePathGuard
  ROOTS = %w[app lib].freeze
  SKIPPED = %r{\Aapp/models/}
  OWNER = 'app/services/actors/destroy_conversation.rb'

  ONE = %i[destroy destroy! delete].freeze
  MANY = %i[destroy_all delete_all destroy_by delete_by].freeze
  LOOKUPS = %i[find find_by find_by! first first! last last! take take! sole find_sole_by lock lock! reload].freeze
  ERB_TAG = /<%(={1,2}|-|\#|%)?(.*?)([-=])?%>/m

  def self.files(root = Rails.root)
    ROOTS.flat_map { |dir| Dir.glob(File.join(root, dir, '**', '*.{rb,rake,erb}')) }
         .map { |path| path.delete_prefix("#{root}/") }
         .reject { |path| path.match?(SKIPPED) }
         .sort
  end

  # The lines of `source` that delete a conversation.
  def self.deletes(source, erb: false, name: 'sample')
    result = Prism.parse(erb ? ruby_of_template(source) : source)
    raise ArgumentError, "#{name} does not parse: #{result.errors.first&.message}" if result.failure?

    found = []
    walk(result.value) do |node|
      next unless node.is_a?(Prism::CallNode) && node.receiver

      found << node.location.start_line if deletes_one?(node) || deletes_many?(node)
    end
    found
  end

  # A delete of one conversation, also named by its id (Conversation.destroy(id)).
  def self.deletes_one?(node)
    ONE.include?(node.name) && (one?(node.receiver) || many?(node.receiver))
  end

  def self.deletes_many?(node)
    MANY.include?(node.name) && many?(node.receiver)
  end

  # A node that names one conversation.
  def self.one?(node)
    case node
    when Prism::InstanceVariableReadNode, Prism::LocalVariableReadNode then node.name.to_s.match?(/conversation\z/i)
    when Prism::ParenthesesNode then node.body&.body&.size == 1 && one?(node.body.body.first)
    when Prism::CallNode
      return true if node.name.to_s.match?(/conversation\z/i)

      LOOKUPS.include?(node.name) && node.receiver && (many?(node.receiver) || one?(node.receiver))
    else false
    end
  end

  # A node that names conversations: the class, a scope of it, an association.
  def self.many?(node)
    case node
    when Prism::ConstantReadNode then node.name == :Conversation
    when Prism::ConstantPathNode then node.name == :Conversation && node.parent.nil?
    when Prism::CallNode
      return true if node.name.to_s.match?(/conversations\z/i)
      return true if node.name == :policy_scope && node.arguments&.arguments&.any? { |argument| many?(argument) }

      node.receiver ? many?(node.receiver) : false
    else false
    end
  end

  def self.walk(node, &block)
    yield node
    node.compact_child_nodes.each { |child| walk(child, &block) }
  end

  # The Ruby of a template's tags, each on its own line, the rest blank.
  def self.ruby_of_template(source)
    ruby = source.gsub(/[^\n]/, ' ')
    source.to_enum(:scan, ERB_TAG).each do
      tag = Regexp.last_match
      next if %w[# %].include?(tag[1])

      ruby[tag.begin(2), tag[2].length] = tag[2]
      ruby[tag.end(0) - 2] = ';'
    end
    "def __template__;#{ruby}\nend\n"
  end

  def self.findings(root = Rails.root)
    files(root).each_with_object({}) do |path, found|
      lines = deletes(File.read(File.join(root, path)), erb: path.end_with?('.erb'), name: path)
      found[path] = lines if lines.any?
    end
  end
end

RSpec.describe ConversationDeletePathGuard do
  it 'finds the delete of a conversation in its one owner, once, and nowhere else' do
    findings = described_class.findings

    expect(findings.keys).to eq([described_class::OWNER])
    expect(findings.fetch(described_class::OWNER).size).to eq(1)
  end

  it 'reads the files of app/ and lib/ outside the models, the owner among them' do
    files = described_class.files

    expect(files).to include(described_class::OWNER, 'app/controllers/organisations/conversations_controller.rb',
                             'app/views/organisations/conversations/_head_menu.html.erb')
    expect(files.grep(%r{\Alib/}).size).to be_positive
    expect(files.grep(%r{\Aapp/models/})).to be_empty
  end

  it 'is red on a second caller, in a controller and in a template' do
    controller = <<~RUBY
      class Organisations::ConversationsController
        def destroy
          policy_scope(Conversation).find(params[:id]).destroy!
          @conversation.delete
          found_conversation.destroy
          post.conversation.destroy!
          Conversation.visible_to(current_user).where(project: nil).destroy_all
          current_organisation.conversations.delete_all
          Conversation.destroy(params[:id])
          ::Conversation.delete(id)
          current_organisation.conversations.destroy(id)
        end
      end
    RUBY
    template = "<p>\n<% @conversation.destroy %>\n</p>\n"

    expect(described_class.deletes(controller)).to eq([3, 4, 5, 6, 7, 8, 9, 10, 11])
    expect(described_class.deletes(template, erb: true)).to eq([2])
  end

  it 'lets other deletes pass, also of the rows of a conversation' do
    source = <<~RUBY
      post.destroy!
      participant.destroy
      @conversation.conversation_participants.where(user_id: id).delete_all
      @conversation.notification_subscriptions.delete_all
      ConversationPost.where(id: ids).delete_all
      conversation_invitation.destroy!
      conversations_count.delete(key)
      @conversation.lock!('FOR NO KEY UPDATE')
    RUBY

    expect(described_class.deletes(source)).to be_empty
  end

  it 'raises on a source that does not parse instead of reading it as clean' do
    expect { described_class.deletes('def broken(') }.to raise_error(ArgumentError, /does not parse/)
  end
end
