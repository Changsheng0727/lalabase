# frozen_string_literal: true

# Which organisations a piece of code touches, for the specs that pin a read to the reach
# of a token: an answer can be right while the read behind it loaded every organisation
# of the token's owner and dropped most of them in Ruby. The answer does not show that;
# these two lists do.
module OrganisationLoads
  # The id of every Organisation record the block loads from the database, one entry per
  # record and load (a record loaded twice stands twice). A pluck, a count or an exists?
  # loads no record and adds nothing.
  def organisation_ids_loaded
    ids = []
    note = ->(organisation) { ids << organisation.id }
    Organisation.after_find(note)
    yield
    ids
  ensure
    Organisation.skip_callback(:find, :after, note, raise: false)
  end

  # The id of every organisation under whose tenant the block read a table of the
  # conversations, each once, in the order of the first read. nil stands for a read
  # without a tenant.
  def organisation_ids_searched_for_conversations(&)
    tenants = []
    note = lambda do |*, payload|
      tenants << ActsAsTenant.current_tenant&.id if payload[:sql].match?(/\b(?:FROM|JOIN) "conversation/)
    end
    ActiveSupport::Notifications.subscribed(note, 'sql.active_record', &)
    tenants.uniq
  end

  # The id of every organisation whose people directory the block builds, in order.
  def organisation_ids_of_directories_built
    built = []
    allow(People::Directory).to receive(:new).and_wrap_original do |original, **options|
      built << options.fetch(:organisation).id
      original.call(**options)
    end
    yield
    built.dup
  end
end

RSpec.configure do |config|
  config.include OrganisationLoads
end
