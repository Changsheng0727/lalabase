# frozen_string_literal: true

require 'rails_helper'

# What:  A door of the conversations asks the organisation it opens, never the bare
#        switch of the instance. `Conversations.enabled?` (LALABASE_CONVERSATIONS, on for
#        every organisation) is asked in two places only: the module that defines the
#        switch, and the operator's list of organisations, which says while the variable
#        is set that it switches every organisation on.
# Type:  Static guard with a list of two that only shrinks. A tripwire, not a proof.
# Why:   Conversations are switched on per organisation (organisations.conversations_enabled,
#        set by the operator). A door that asks the bare instance switch is closed for an
#        organisation the operator switched on, and was open for every organisation the
#        day the variable is set: it answers for the instance where the organisation
#        decides. The doors ask Conversations.enabled_in? (an organisation),
#        Conversations.enabled_for_id? (the organisation in an address, through
#        ConversationsSwitch.shut?) or Conversations.enabled_for? (a person above the
#        organisations).
#
# How:   every .rb and .erb file under app/, config/ and lib/ is parsed (Prism; the Ruby
#        of a template's tags), and a call of `enabled?` on the constant Conversations
#        (also `::Conversations`, `&.`, `send(:enabled?)` and `public_send(:enabled?)`)
#        counts, and so does reading the variable itself (`ENV['LALABASE_CONVERSATIONS']`,
#        `ENV.fetch(...)`, `Conversations::ENV_FLAG`). A comment or a string that quotes it
#        asks nothing. A call without a receiver (`enabled?(env)` inside the module) is
#        the module's own.
#
# Not seen (the person who reads the diff):
#   * the instance switch under the name of another question: `enabled_in?(nil)` or
#     `enabled_in?` with neither an organisation nor a block, and `enabled_for?(nil)`
#     (a person who is nobody) all answer the instance alone. The kind icon of a row
#     drawn without the list's answer uses the last one on purpose
#     (NeoInboxMasterItemComponent#kind_icons?); a door must not;
#   * a door inside one organisation that asks the person (`enabled_for?(current_user)`):
#     it opens as soon as any organisation of the person is on. Inside an organisation the
#     question is `enabled_in?`;
#   * the switch reached through a variable (`switch = Conversations`), a constant built
#     at run time, `method(:enabled?)` or a block that ends up asking the instance;
#   * a door that asks the right question of the wrong organisation (the session's
#     organisation where the row's is meant): that is what the request specs pin;
#   * a door that asks nothing at all.
module ConversationSwitchGuard
  # The places the bare switch of the instance may stand, each with its reason. Only
  # shrinks: an entry whose file no longer needs it is red.
  ALLOWED = {
    'app/services/conversations.rb' =>
      'the module that defines the switch; its own questions ask it without a receiver',
    'app/views/admin/organisations/index.html.erb' =>
      'the operator\'s list says in the head of the conversations column that the variable switches every organisation on'
  }.freeze

  DIRECTORIES = %w[app config lib].freeze

  # The tag pattern of Erubi (as in conversation_visibility_guard_spec.rb): an opening mark
  # (`=`, `==`, `-`, `#` for a comment, `%` for a literal tag), the code, a closing mark.
  ERB_TAG = /<%(={1,2}|-|\#|%)?(.*?)([-=])?%>/m

  SENDS = %i[send public_send __send__].freeze

  # The variable of the instance switch, as text or through the module's constant.
  FLAG = 'LALABASE_CONVERSATIONS'
  READS = %i[[] fetch key? has_key? include? member? dig].freeze

  module_function

  def files(root: Rails.root)
    DIRECTORIES.flat_map { |directory| Dir[root.join(directory, '**/*.{rb,erb}')] }
               .map { |path| Pathname(path).relative_path_from(root).to_s }.sort
  end

  # The Ruby of a template's tags, every character on its own line and column, the rest
  # blank; a comment tag and a literal tag stay blank.
  def ruby_of_template(source)
    ruby = source.gsub(/[^\n]/, ' ')
    source.to_enum(:scan, ERB_TAG).each do
      tag = Regexp.last_match
      next if %w[# %].include?(tag[1])

      ruby[tag.begin(2), tag[2].length] = tag[2]
      ruby[tag.end(0) - 2] = ';'
    end
    "def __template__;#{ruby}\nend\n"
  end

  def parse(source, erb: false, name: 'sample')
    result = Prism.parse(erb ? ruby_of_template(source) : source)
    raise ArgumentError, "#{name} does not parse: #{result.errors.first&.message}" if result.failure?

    result.value
  end

  def walk(node, &block)
    yield node
    node.compact_child_nodes.each { |child| walk(child, &block) }
  end

  # The constant Conversations itself, bare or with a leading `::`, nothing longer.
  def switch_module?(node)
    case node
    when Prism::ConstantReadNode then node.name == :Conversations
    when Prism::ConstantPathNode then node.parent.nil? && node.name == :Conversations
    else false
    end
  end

  def bare_switch?(node)
    return flag_read?(node) || flag_constant?(node) unless node.is_a?(Prism::CallNode) && switch_module?(node.receiver)
    return true if node.name == :enabled?

    first = node.arguments&.arguments&.first
    SENDS.include?(node.name) && first.is_a?(Prism::SymbolNode) && first.unescaped == 'enabled?'
  end

  # ENV['LALABASE_CONVERSATIONS'] and its kin: the variable read past the module
  def flag_read?(node)
    return false unless node.is_a?(Prism::CallNode) && READS.include?(node.name)

    first = node.arguments&.arguments&.first
    first.is_a?(Prism::StringNode) && first.unescaped == FLAG
  end

  # Conversations::ENV_FLAG, the name of the variable through the module
  def flag_constant?(node)
    node.is_a?(Prism::ConstantPathNode) && node.name == :ENV_FLAG && switch_module?(node.parent)
  end

  # The lines of one source that ask the bare switch of the instance
  def calls(source, erb: false, name: 'sample')
    found = []
    walk(parse(source, erb: erb, name: name)) do |node|
      found << node.location.start_line if bare_switch?(node)
    end
    found
  end

  def in_file(path, root: Rails.root)
    calls(root.join(path).read, erb: path.end_with?('.erb'), name: path)
  end
end

RSpec.describe 'The switch of the instance is asked in its two places only', :ci_guard do
  let(:guard) { ConversationSwitchGuard }

  it 'finds the bare switch of the instance in no other file' do
    found = (guard.files - guard::ALLOWED.keys).flat_map do |path|
      guard.in_file(path).map { |line| "#{path}:#{line}" }
    end

    expect(found).to be_empty, <<~MSG
      These ask the switch of the instance (Conversations.enabled?) where a door must ask
      the organisation it opens:
      #{found.join("\n")}

      Conversations are switched on per organisation. Ask Conversations.enabled_in?(organisation)
      for a record (in a block where finding it reads a row), Conversations.enabled_for_id?(id)
      or ConversationsSwitch.shut? for an address, Conversations.enabled_for?(user) for a person
      above the organisations. This list only shrinks; a new entry needs a reason that is no door.
    MSG
  end

  it 'keeps a list of two, and each place still has the reason it was allowed for' do
    expect(guard::ALLOWED.keys).to contain_exactly('app/services/conversations.rb',
                                                   'app/views/admin/organisations/index.html.erb')
    guard::ALLOWED.each_key { |path| expect(Rails.root.join(path)).to exist }

    expect(Rails.root.join('app/services/conversations.rb').read).to match(/^\s*def self\.enabled\?\(env = ENV\)$/)
    expect(guard.in_file('app/views/admin/organisations/index.html.erb').size).to eq(1)
  end

  # Pinned so a broken glob or a renamed directory cannot pass by reading nothing
  it 'reads every Ruby file and template of app, config and lib, the doors among them' do
    files = guard.files

    expect(files.size).to be > 1000
    expect(files).to include('config/routes.rb', 'app/controllers/concerns/conversations_switch.rb',
                             'app/views/common/_navigation_application.html.erb',
                             'app/views/organisations/mobile_navigation/more.html.erb',
                             'app/channels/conversations/live_channel.rb', *guard::ALLOWED.keys)
  end

  describe 'the matcher' do
    it 'finds the bare switch however it is called, in Ruby and in a template' do
      {
        'Conversations.enabled?' => [1],
        '::Conversations.enabled?' => [1],
        'Conversations.enabled?(ENV)' => [1],
        'Conversations&.enabled?' => [1],
        "x = 1\nok = Conversations\n  .enabled? && x" => [2],
        'Conversations.public_send(:enabled?)' => [1],
        'Conversations.send(:enabled?, ENV)' => [1],
        'Conversations.__send__(:enabled?)' => [1],
        "def door\n  return head(:not_found) unless Conversations.enabled?\nend" => [2],
        "ENV['LALABASE_CONVERSATIONS'] == '1'" => [1],
        "ENV.fetch('LALABASE_CONVERSATIONS', nil)" => [1],
        'env[Conversations::ENV_FLAG]' => [1],
        'ENV.key?(::Conversations::ENV_FLAG)' => [1],
        "ENV.include?('LALABASE_CONVERSATIONS')" => [1]
      }.each do |source, lines|
        expect(guard.calls(source)).to eq(lines), source
      end

      {
        '<% if Conversations.enabled? %>x<% end %>' => [1],
        "<p>\n<%= render 'a' if Conversations.enabled? %>\n</p>" => [2],
        '<% shown = Conversations.enabled? -%>' => [1]
      }.each do |source, lines|
        expect(guard.calls(source, erb: true)).to eq(lines), source
      end
    end

    it 'lets the questions of an organisation and of a person pass, and what only quotes the switch' do
      [
        'Conversations.enabled_in?(current_organisation)',
        'Conversations.enabled_in? { row.organisation }',
        'Conversations.enabled_for_id?(params[:organisation_id])',
        'Conversations.enabled_for?(current_user)',
        'ConversationsSwitch.shut?(id) { user }',
        'enabled?(env)',
        'Other::Conversations.enabled?',
        'Lalabase::OperatorConsole.enabled?',
        '# Conversations.enabled?',
        "text = 'Conversations.enabled?'",
        'Conversations.public_send(:enabled_in?, org)',
        "ENV['LALABASE_DEMO']",
        "label = 'LALABASE_CONVERSATIONS'",
        'Other::ENV_FLAG'
      ].each do |source|
        expect(guard.calls(source)).to eq([]), source
      end

      ['<%# Conversations.enabled? %>', '<p>Conversations.enabled?</p>', '<%% Conversations.enabled? %>'].each do |source|
        expect(guard.calls(source, erb: true)).to eq([]), source
      end
    end

    it 'refuses a source it cannot parse instead of reading it as clean' do
      expect { guard.calls('def broken(') }.to raise_error(ArgumentError, /does not parse/)
    end
  end
end
