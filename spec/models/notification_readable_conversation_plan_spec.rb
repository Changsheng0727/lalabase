# frozen_string_literal: true

require 'rails_helper'

# What:  the term Notification.readable has for rows about a conversation reads
#        the participations of ONE person through an index: the subquery on
#        conversation_participants is cut by user_id (the index on user_id, or
#        the unique pair with the conversation), never read whole.
# Why:   the rule runs on every page (the badge, the bell, the inbox, the dot at
#        the switcher). Its new term is an IN (subquery) inside an OR the rule
#        already had; a participant table read whole on each of those would be
#        paid by every reader, also by the many who take part in nothing.
# How:   EXPLAIN of the real count, with sequential scans and sorts switched off
#        for the transaction: the question is whether an index CAN serve the
#        subquery, not which plan the statistics of a table of a few rows
#        favour. The index must carry the person in its Index Cond.
#        ⚠️ Not a measurement: nothing here says what the term costs on
#        production data.
RSpec.describe Notification, 'the plan of the conversation term of .readable' do
  let(:organisation) { create(:organisation) }
  let(:user) { create(:user) }
  let(:author) { create(:user) }

  # Setup only: one membership and one participation per person.
  before do
    Prosopite.pause do
      ActsAsTenant.with_tenant(organisation) do
        [user, author].each { |person| create(:membership, user: person, organisation: organisation, active: true) }
        conversation = create(:conversation, organisation: organisation, creator: author)
        [user, author].each do |person|
          create(:conversation_participant, conversation: conversation, organisation: organisation, user: person)
        end
        create(:notification, recipient: user, organisation: organisation, project: nil, notifiable: conversation,
                              event_type: 'conversation_posted', channel: 'in_app', state: 'queued')
      end
    end
  end

  def plan
    connection = ActiveRecord::Base.connection
    ActsAsTenant.with_tenant(organisation) do
      relation = described_class.inbox_unread(user, organisation)
      expect(relation.count).to eq(1)
      connection.transaction(requires_new: true) do
        connection.execute('SET LOCAL enable_seqscan = off')
        connection.execute('SET LOCAL enable_sort = off')
        connection.select_values("EXPLAIN #{relation.to_sql}").join("\n")
      end
    end
  end

  # An index scan of the participations whose Index Cond names the person.
  let(:by_person) do
    index = 'index_conversation_participants_on_(?:user_id|conversation_id_and_user_id)'
    /Index (?:Only )?Scan using #{index} on conversation_participants.*\n\s*Index Cond: .*user_id = /
  end

  it 'cuts the participations by the person through an index' do
    explained = Prosopite.pause { plan }

    expect(explained).to match(by_person)
    expect(explained).not_to match(/Seq Scan on conversation_participants/)
  end

  # The same matcher against a subquery that does not name the person: it must
  # not pass, or the example above would be green for any plan.
  it 'is not satisfied by a read of the participations that names no person' do
    connection = ActiveRecord::Base.connection
    explained = ActsAsTenant.with_tenant(organisation) do
      connection.transaction(requires_new: true) do
        connection.execute('SET LOCAL enable_seqscan = off')
        connection.execute('SET LOCAL enable_sort = off')
        connection.select_values("EXPLAIN #{ConversationParticipant.where.not(archived_at: nil).to_sql}").join("\n")
      end
    end

    expect(explained).not_to match(by_person)
  end
end
