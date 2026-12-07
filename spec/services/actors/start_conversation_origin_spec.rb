# frozen_string_literal: true

require 'rails_helper'

# What:  the door the first message of a started conversation came through
#        (ConversationPost#origin): `web` for a caller that names none, as the
#        web form calls, and the caller's for one that names it (`token`, API 1.20
#        conversations.create).
# Why:   origin is how a message tells where it was written. A conversation
#        started by a client over a token must not read as written in the browser,
#        and the form must keep writing `web`.
RSpec.describe Actors::StartConversation, :ci_guard, type: :service do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:creator) { member_of(admin: true) }
  let(:reader) { member_of }

  before { ActsAsTenant.current_tenant = organisation }

  after { ActsAsTenant.current_tenant = nil }

  def member_of(admin: false)
    user = create(:user)
    role = admin ? create(:admin_role, organisation: organisation) : create(:role, organisation: organisation)
    create(:membership, user: user, organisation: organisation, role: role, active: true)
    User.find(user.id)
  end

  def start(recipients: [reader], **options)
    described_class.call(organisation: organisation, current_user: creator,
                         params: { recipient_ids: recipients.map(&:id), body: 'Hier ist der Stand.' }, **options)
  end

  def posts_of(result) = ConversationPost.where(conversation_id: result.resource.id).in_order.to_a

  it 'writes the first message as web when the caller names no origin, as the web form calls' do
    result = start

    expect(result).to be_success
    expect(posts_of(result).map(&:origin)).to eq(['web'])
  end

  it 'writes the first message with the origin the caller names' do
    result = start(origin: 'token')

    expect(result).to be_success
    expect(posts_of(result).map(&:origin)).to eq(['token'])
  end

  it 'writes nothing for a refused start that names an origin' do
    result = nil

    expect { result = start(recipients: [], origin: 'token') }.not_to change(ConversationPost, :count)
    expect(result.code).to eq(:no_recipients)
    # The counterpart: the same start with a recipient gets through.
    expect(start(origin: 'token')).to be_success
  end
end
