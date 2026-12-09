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

  # The switch of one organisation, set by the operator in the admin area
  # (organisations.conversations_enabled). The variable still switches every
  # organisation on; without it, each organisation's own switch counts. Every
  # example here hands the environment in, so none depends on the machine's.
  describe '.enabled_in?' do
    let(:on) { build(:organisation, :conversations_enabled) }
    let(:off) { build(:organisation) }

    it 'is the organisation\'s own switch while the variable is unset' do
      expect(described_class.enabled_in?(on, {})).to be(true)
      expect(described_class.enabled_in?(off, {})).to be(false)
    end

    it 'is on for every organisation while the variable is set' do
      expect(described_class.enabled_in?(on, flag => '1')).to be(true)
      expect(described_class.enabled_in?(off, flag => '1')).to be(true)
    end

    it 'is off for no organisation unless the variable is set' do
      expect(described_class.enabled_in?(nil, {})).to be(false)
      expect(described_class.enabled_in?(nil, flag => '1')).to be(true)
    end

    it 'reads no row: it asks the record it is handed' do
      saved = create(:organisation, :conversations_enabled)

      expect(capture_sql { described_class.enabled_in?(saved, {}) }).to be_empty
      expect(described_class.enabled_in?(saved, {})).to be(true)
    end

    it 'asks for the organisation in a block only while the variable is unset' do
      asked = 0
      expect(described_class.enabled_in?(nil, flag => '1') { (asked += 1) && off }).to be(true)
      expect(asked).to eq(0)

      expect(described_class.enabled_in?(nil, {}) { (asked += 1) && on }).to be(true)
      expect(described_class.enabled_in?(nil, {}) { (asked += 1) && off }).to be(false)
      expect(asked).to eq(2)
    end

    it 'takes a record, never an id' do
      expect { described_class.enabled_in?(create(:organisation).id, {}) }.to raise_error(NoMethodError)
    end
  end

  describe '.enabled_for_id?' do
    let!(:on) { create(:organisation, :conversations_enabled) }
    let!(:off) { create(:organisation) }

    it 'is the switch of the organisation with that id while the variable is unset' do
      expect(described_class.enabled_for_id?(on.id, {})).to be(true)
      expect(described_class.enabled_for_id?(off.id, {})).to be(false)
    end

    it 'takes the id as an address spells it, with or without dashes, in any case' do
      expect(described_class.enabled_for_id?(on.id.upcase, {})).to be(true)
      expect(described_class.enabled_for_id?(on.id.delete('-'), {})).to be(true)
    end

    # The controller finds the organisation of the address through ActiveRecord, which reads more
    # spellings of an id than the dashed one: the switch has to read the same organisation.
    it 'reads every spelling of the id ActiveRecord reads, for an organisation that is on and one that is off' do
      spellings = lambda do |id|
        hex = id.delete('-')
        ["{#{id}}", hex.scan(/.{4}/).join('-'), "{#{hex.upcase}}"]
      end

      spellings.call(on.id).each { |spelling| expect(described_class.enabled_for_id?(spelling, {})).to be(true), spelling }
      spellings.call(off.id).each { |spelling| expect(described_class.enabled_for_id?(spelling, {})).to be(false), spelling }
      expect(Organisation.find(spellings.call(off.id).first)).to eq(off)
    end

    it 'is off for an unknown, a malformed and a missing id while the variable is unset, without a statement for the last two' do
      expect(described_class.enabled_for_id?(SecureRandom.uuid, {})).to be(false)
      statements = capture_sql do
        expect(described_class.enabled_for_id?('not-an-id', {})).to be(false)
        expect(described_class.enabled_for_id?(nil, {})).to be(false)
        expect(described_class.enabled_for_id?('', {})).to be(false)
      end
      expect(statements).to be_empty
    end

    it 'is on for every id while the variable is set, and asks the database nothing then' do
      statements = capture_sql do
        expect(described_class.enabled_for_id?(off.id, flag => '1')).to be(true)
        expect(described_class.enabled_for_id?(SecureRandom.uuid, flag => '1')).to be(true)
      end
      expect(statements).to be_empty
    end

    it 'asks the organisation once, and no membership' do
      statements = capture_sql { described_class.enabled_for_id?(on.id, {}) }

      expect(statements.size).to eq(1)
      expect(statements.first).to include('"organisations"')
      expect(statements.first).not_to include('memberships')
    end
  end

  describe '.doors_shut?' do
    let(:off) { create(:organisation) }
    let(:member) { create(:user, organisation: off) }

    it 'loads nobody and reads nothing while the variable is set' do
      id = off.id
      statements = capture_sql do
        expect(described_class.doors_shut?(id, flag => '1') { raise 'the person was loaded' }).to be(false)
      end

      expect(statements).to eq([])
      expect(described_class.doors_shut?(off.id, {}) { member }).to be(true)
    end
  end

  describe '.organisations_for' do
    let(:on) { create(:organisation, :conversations_enabled, name: 'Alpha Werkstatt') }
    let(:off) { create(:organisation, name: 'Beta Werkstatt') }
    let(:also_on) { create(:organisation, :conversations_enabled, name: 'Gamma Werkstatt') }
    let(:left_on) { create(:organisation, :conversations_enabled, name: 'Delta Werkstatt') }
    let(:user) { create(:user, organisation: on) }

    before do
      ActsAsTenant.with_tenant(off) { create(:membership, user: user, organisation: off) }
      ActsAsTenant.with_tenant(also_on) { create(:membership, user: user, organisation: also_on) }
      ActsAsTenant.with_tenant(left_on) { create(:membership, user: user, organisation: left_on, active: false) }
    end

    it 'lists only the active organisations that are switched on while the variable is unset, by name' do
      expect(described_class.organisations_for(user, {}).to_a).to eq([on, also_on])
    end

    it 'lists every active organisation while the variable is set, by name, as before' do
      expect(described_class.organisations_for(user, { flag => '1' }).to_a).to eq([on, off, also_on])
    end

    it 'lists none for nobody' do
      expect(described_class.organisations_for(nil, {}).to_a).to eq([])
      expect(described_class.organisations_for(nil, { flag => '1' }).to_a).to eq([])
    end

    # The doors of a token hand in its reach (Api::V1::ConversationsController::Door,
    # Conversations::AcrossOrganisations): among the organisations above only those the
    # token reaches with every project, as a condition of the same statement.
    describe 'with the reach of a token (reach:)' do
      let(:project) { ActsAsTenant.with_tenant(also_on) { create(:project, organisation: also_on) } }

      def reach_of(by_organisation)
        PersonalAccessToken::Reach.new(project_ids_by_organisation: by_organisation)
      end

      it 'lists the organisations held with every project, not one held with one project, and loads no other' do
        reach = reach_of(on.id => nil, also_on.id => [project.id])
        found = nil

        loaded = organisation_ids_loaded { found = described_class.organisations_for(user, {}, reach: reach).to_a }

        expect(found).to eq([on])
        expect(loaded).to eq([on.id])
      end

      it 'still asks the switch and the active membership inside the reach' do
        reach = reach_of(on.id => nil, off.id => nil, also_on.id => nil, left_on.id => nil)

        expect(described_class.organisations_for(user, {}, reach: reach).to_a).to eq([on, also_on])
        expect(described_class.organisations_for(user, { flag => '1' }, reach: reach).to_a).to eq([on, off, also_on])
      end

      it 'lists none for a reach that holds no organisation with every project' do
        [reach_of({}), reach_of(also_on.id => [project.id]), reach_of(also_on.id => [])].each do |reach|
          expect(described_class.organisations_for(user, { flag => '1' }, reach: reach).to_a).to eq([])
          expect(described_class.organisations_for(nil, { flag => '1' }, reach: reach).to_a).to eq([])
        end
      end

      it 'narrows nothing without a reach, as before' do
        expect(described_class.organisations_for(user, { flag => '1' }, reach: nil).to_a).to eq([on, off, also_on])
      end
    end
  end

  describe '.enabled_for?' do
    let(:on) { create(:organisation, :conversations_enabled) }
    let(:off) { create(:organisation) }

    it 'is on for a person with an active organisation that is switched on, while the variable is unset' do
      with_one_on = create(:user, organisation: off)
      ActsAsTenant.with_tenant(on) { create(:membership, user: with_one_on, organisation: on) }
      only_off = create(:user, organisation: off)

      expect(described_class.enabled_for?(with_one_on, {})).to be(true)
      expect(described_class.enabled_for?(only_off, {})).to be(false)
    end

    it 'is off for a person whose membership in the switched-on organisation is deactivated' do
      left = create(:user, organisation: off)
      ActsAsTenant.with_tenant(on) { create(:membership, user: left, organisation: on, active: false) }
      stays = create(:user, organisation: on)

      expect(described_class.enabled_for?(stays, {})).to be(true)
      expect(described_class.enabled_for?(left, {})).to be(false)
    end

    it 'is the variable alone while it is set, without a statement, also for nobody' do
      only_off = create(:user, organisation: off)

      statements = capture_sql do
        expect(described_class.enabled_for?(only_off, flag => '1')).to be(true)
        expect(described_class.enabled_for?(nil, flag => '1')).to be(true)
      end
      expect(statements).to be_empty
      expect(described_class.enabled_for?(nil, {})).to be(false)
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
  # environment; a new door joins this list. Since the switch of one organisation the doors
  # ask the organisation they open (enabled_in?, enabled_for_id?, the shut doors of
  # ConversationsSwitch.shut?) or the person (enabled_for?); the bare instance switch is
  # held to its two places by spec/architecture/conversation_switch_guard_spec.rb. The
  # operator's list of organisations is no door: it asks the instance switch to say that
  # the variable switches every organisation on.
  # Since the messages have a count of their own, two more ask the organisation: the one
  # owner of "which rows are listed in a place of their own" (Inbox::ListedElsewhere: where
  # the switch is off there is one place and one number; the lists of the notifications,
  # their counts and Notifications::UnreadSplit ask that owner, not the switch) and the
  # bottom bar of a phone, for the dot on "Mehr". Neither decides who reads a row; that
  # stays the rule of the data (Notification.readable).
  # Since the conversations have a page above the organisations, the two pages there that
  # hold a lane (the inbox and that page) ask the person and the organisation of a
  # conversation in ONE place, LaneAboveOrganisations; neither controller asks by itself.
  # Since a token reads conversations (API 1.18.0), two more doors ask the organisation:
  # the one door of the two token controllers (Api::V1::ConversationsController::Door, for
  # the organisation a conversation lies in; the list asks Conversations.organisations_for)
  # and the list of a token's organisations, which names the switch of each as
  # conversations_enabled so a client knows where to show them.
  # Since the conversations send a mail of their own, the gates of that mail ask the
  # organisation of the conversation (Conversations::MailGate, asked by the job that writes
  # the mail and by EmailDeliveryJob before it leaves): a mail shows the messages, so it is
  # a door.
  # Since a guest of a conversation is led on from the start of the organisation, the
  # overview asks the organisation where to lead them: to the list of the conversations,
  # or to the inbox where they are off there.
  # Since somebody left alone in a conversation gets a mail, the hourly job that sends it
  # asks each organisation whether it looks at its conversations at all
  # (Conversations::AloneSweepJob): a mail names conversations, so it is a door. Its first
  # step, which ends participations whose membership is gone, asks nothing.
  # Since an admin may ask a member to hand their conversations over before leaving, the
  # members page asks its organisation whether to draw the fixed sentence and the menu row
  # (and the request's controller closes through the concern), and the row in the member's
  # inbox leads to the list of the conversations only where they are on there
  # (Conversations::HandoverRequest): it opens a mode of that list, so it is a door.
  # Since an account admin may propose a successor for the conversations in which
  # somebody is alone, the job that writes the proposals asks the organisation
  # (Conversations::SuccessorProposalJob): a proposal shows in a conversation and its
  # mail names conversations, so it is a door. Its policy asks nothing; the pages
  # that use it are behind the switch already.
  it 'is asked by the doors of the conversations and by nothing else' do
    # Code only: a comment that names the switch asks nothing.
    callers = Dir[Rails.root.join('{app,lib,config}/**/*.{rb,erb,rake}')].select do |path|
      code = File.readlines(path).reject { |line| line.strip.start_with?('#', '<%#') }
      code.any? { |line| line.match?(/\bConversations\.enabled(?:_in|_for_id|_for)?\?|\bConversationsSwitch\.shut\?/) }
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
        app/components/neo_inbox_master_item_component.rb
        app/helpers/inbox_helper.rb
        app/controllers/concerns/lane_above_organisations.rb
        app/views/admin/organisations/index.html.erb
        app/services/inbox/listed_elsewhere.rb
        app/components/neo_mobile_nav_component.rb
        app/controllers/api/v1/conversations_controller.rb
        app/controllers/api/v1/organisations_controller.rb
        app/services/conversations/mail_gate.rb
        app/controllers/organisations/briefings_controller.rb
        app/jobs/conversations/alone_sweep_job.rb
        app/views/organisations/memberships/index.html.erb
        app/services/conversations/handover_request.rb
        app/jobs/conversations/successor_proposal_job.rb
      ]
    )
  end

  # The pages of an organisation close through the concern: their address names the
  # organisation. The two controllers of a token have no organisation in the address, so
  # the concern has nothing to ask there; they close through their one door instead, which
  # finds the organisation of the conversation and asks its switch
  # (spec/requests/api/v1/conversations_spec.rb, conversation_posts_spec.rb).
  # Including the door closes nothing by itself, so every action of the two is
  # held to go through it: with_conversation (which asks the switch of the
  # conversation's organisation) or the list's choice among the organisations
  # in which conversations are on (choice_and_listing, through chosen_organisations).
  # Since a token starts conversations (API 1.20.0) a third controller lists whom to
  # write to, and the list's controller starts one; both open the organisation of
  # the address through the door's with_conversation_organisation, one of the
  # organisations in which conversations are on (conversation_organisations).
  it 'closes every controller of the conversations through the concern, and those of a token through their door' do
    controllers = Rails.root.glob('app/controllers/**/conversation*_controller.rb')
    over_a_token, pages = controllers.partition { |path| path.to_s.include?('/app/controllers/api/v1/') }

    expect(pages.map { |path| path.relative_path_from(Rails.root).to_s }).to contain_exactly(
      'app/controllers/organisations/conversations_controller.rb', 'app/controllers/organisations/conversation_posts_controller.rb',
      'app/controllers/organisations/conversation_post_translations_controller.rb',
      'app/controllers/organisations/conversation_invitations_controller.rb',
      'app/controllers/organisations/conversation_participants_controller.rb',
      'app/controllers/organisations/conversation_handover_requests_controller.rb',
      'app/controllers/organisations/conversation_successions_controller.rb',
      'app/controllers/organisations/conversation_successor_proposals_controller.rb'
    )
    pages.each { |path| expect(path.read).to include('include ConversationsSwitch'), path.to_s }
    expect(over_a_token.map { |path| path.relative_path_from(Rails.root).to_s }).to contain_exactly(
      'app/controllers/api/v1/conversations_controller.rb', 'app/controllers/api/v1/conversation_posts_controller.rb',
      'app/controllers/api/v1/conversation_recipients_controller.rb'
    )
    over_a_token.each do |path|
      source = path.read
      expect(source).to match(/^\s+include (?:ConversationsController::)?Door$/), path.to_s
      actions = source.split(/^      private$/).first.scan(/^      def (\w+)$(.*?)^      end$/m)
      # Every public method of the class is one the scan saw: an action spelled
      # another way (an endless method, a comment behind its name) is none it could miss.
      controller = "Api::V1::#{path.basename('.rb').to_s.camelize}".constantize
      expect(actions.map(&:first)).to match_array(controller.public_instance_methods(false).map(&:to_s)), path.to_s
      actions.each do |name, body|
        code = body.gsub(/^\s*#.*$/, '')
        expect(code).to match(/\bwith_conversation(?:_organisation)?\(|= choice_and_listing\(/), "#{path}##{name}"
      end
      next unless source.include?('def choice_and_listing')

      expect(source[/^      def choice_and_listing.*?^      end$/m].scan('chosen = chosen_organisations').size).to eq(2), path.to_s
    end

    door = Rails.root.join('app/controllers/api/v1/conversations_controller.rb').read[/^      module Door$.*?^      end$/m]
    expect(door).to include('raise ActiveRecord::RecordNotFound unless Conversations.enabled_in?(organisation)')
    # Both ways to an organisation take the reach of the token, where the organisations
    # are found: neither loads the owner's organisations and drops some afterwards.
    expect(door).to include('@conversation_organisations ||= Conversations.organisations_for(current_user, reach: current_token.reach).to_a')
    expect(door).to include('Conversations::Locate.call(user: current_user, id: id, reach: current_token.reach)')
    expect(door).to include('organisation = conversation_organisations.find { |candidate| candidate.id == wanted }')
    expect(door).not_to match(/\.(?:select|reject|filter|filter_map)\b/)
  end
end
