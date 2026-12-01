# frozen_string_literal: true

require 'rails_helper'

# What: the switch for conversations reads the environment at every call and is on for
#   the value 1 only.
# Why: main ships continuously, and a half-built feature must not show up on an instance
#   that did not ask for it. Ruby treats every set string as true, so a blanked line or
#   a line meant as "off" must not switch it on.
# Nothing asks the switch yet: no route exists that it could close.
RSpec.describe Conversations, :ci_guard do
  let(:flag) { described_class::ENV_FLAG }

  describe '.enabled?' do
    it 'reads the variable LALABASE_CONVERSATIONS' do
      expect(flag).to eq('LALABASE_CONVERSATIONS')
    end

    it 'is on for 1, also with blanks around it' do
      expect(described_class).to be_enabled(flag => '1')
      expect(described_class).to be_enabled(flag => " 1 \n")
    end

    it 'is off without the variable' do
      expect(described_class).not_to be_enabled({})
    end

    ['', ' ', '0', 'true', 'yes', 'on', '2', '11', 'false'].each do |value|
      it "is off for #{value.inspect}" do
        expect(described_class).not_to be_enabled(flag => value)
      end
    end

    it 'is off for the variable of another switch' do
      expect(described_class).not_to be_enabled('LALABASE_DEMO' => '1')
    end

    it 'answers each environment it is asked with, and remembers nothing' do
      expect(described_class.enabled?(flag => '1')).to be(true)
      expect(described_class.enabled?({})).to be(false)
      expect(described_class.enabled?(flag => '1')).to be(true)
    end

    it 'reads the real environment when it is asked without one, at every call' do
      original = ENV.fetch(flag, nil)
      ENV.delete(flag)
      expect(described_class.enabled?).to be(false)

      ENV[flag] = '1'
      expect(described_class.enabled?).to be(true)

      ENV[flag] = '0'
      expect(described_class.enabled?).to be(false)
    ensure
      original.nil? ? ENV.delete(flag) : ENV[flag] = original
    end
  end

  it 'says in its header how it is entered and that only doors ask it' do
    header = Rails.root.join('app/services/conversations.rb').read.lines.take_while { |line| !line.start_with?('module ') }.join

    expect(header).to match(/^# Entry point: enabled\?$/)
    expect(header).to include('What asks it are the doors')
  end

  # Until the first screen nothing asked the switch. Since then the doors do,
  # and only they: the routes, the two controllers (through the concern), the
  # navigation, the way from a notification, the live signal and its channel. A caller among the models, the
  # policies or the services would make a rule of the data hang on the
  # environment; a new door joins this list.
  it 'is asked by the doors of the conversations and by nothing else' do
    # Code only: a comment that names the switch asks nothing.
    callers = Dir[Rails.root.join('{app,lib,config}/**/*.{rb,erb,rake}')].select do |path|
      code = File.readlines(path).reject { |line| line.strip.start_with?('#', '<%#') }
      code.any? { |line| line.match?(/\bConversations\.enabled\?/) }
    end

    expect(callers.map { |path| Pathname(path).relative_path_from(Rails.root).to_s }).to match_array(
      %w[
        config/routes.rb
        app/controllers/concerns/conversations_switch.rb
        app/controllers/organisations/notifications_controller.rb
        app/channels/conversations/live_channel.rb
        app/services/conversations/live_signal.rb
        app/views/common/_navigation_application.html.erb
        app/views/organisations/mobile_navigation/more.html.erb
        app/services/inbox/lane_kind.rb
        app/controllers/concerns/inbox_lane.rb
        app/services/conversations/row_facts.rb
        app/components/neo_inbox_master_item_component.rb
        app/helpers/inbox_helper.rb
        app/views/organisations/notifications/_inbox_page.html.erb
      ]
    )
  end

  it 'closes every controller of the conversations through the concern' do
    controllers = Rails.root.glob('app/controllers/**/conversation*_controller.rb')

    expect(controllers.map { |path| path.basename.to_s })
      .to match_array(%w[conversations_controller.rb conversation_posts_controller.rb])
    controllers.each { |path| expect(path.read).to include('include ConversationsSwitch'), path.to_s }
  end
end
