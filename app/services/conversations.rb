# frozen_string_literal: true

# The switch for conversations (messages between members of one organisation),
# and the namespace for what serves them.
# Entry point: enabled?
#
# Two switches. LALABASE_CONVERSATIONS=1 in the environment of the instance
# switches conversations on for every organisation (enabled?). Without it,
# each organisation has its own switch, organisations.conversations_enabled,
# which the operator sets in the admin area (/admin/organisations); it is off
# for every organisation until then. The variable is read when something runs,
# not at boot, and is on for the value 1 only (the rule of Lalabase::Demo): a
# blanked line or a line meant as "off" must not switch it on.
#
# What asks it are the doors, and each asks the organisation it opens:
# the routes of the conversations (a constraint in config/routes.rb) and their
# controllers once more (ConversationsSwitch), by the organisation in the
# address (doors_shut?, enabled_for_id?); the rows of the navigation, the redraw
# of an inbox row for the lane of a conversation
# (Organisations::NotificationsController#row), the lane parameters of an inbox
# and their doors to the list of the conversations (InboxLane, Inbox::LaneKind;
# the way from a row about a conversation asks Inbox::ListedElsewhere), the live signal of a
# conversation (Conversations::LiveSignal) and its channel
# (Conversations::LiveChannel), by the organisation they stand in
# (enabled_in?); the inbox above the organisations, by the person
# (enabled_for?, organisations_for). Switched off, each of them answers as if
# conversations did not exist. The models, the policy, the writers,
# Notification.readable and the personal data export do not ask it and never
# will: who reads a conversation is a rule of the data (Conversation.visible_to),
# and a rule of the data does not hang on a switch.
#
# The bare instance switch (enabled? without an organisation) is asked in this
# file and in the operator's list only; a door asks the organisation
# (spec/architecture/conversation_switch_guard_spec.rb).
module Conversations
  ENV_FLAG = 'LALABASE_CONVERSATIONS'
  # The only value that switches it on.
  ENABLED_VALUE = '1'

  # The switch of the instance: on for every organisation.
  def self.enabled?(env = ENV)
    env[ENV_FLAG].to_s.strip == ENABLED_VALUE
  end

  # Whether conversations are on in this organisation: the instance switch, or
  # the organisation's own. A record, never an id: it reads no row. No
  # organisation, no conversations (unless the instance switch is on). Where
  # finding the record would read one (the organisation of a row that was not
  # preloaded), hand it in a block: the block runs only while the instance
  # switch is off, so the switch of the instance costs nothing, as before.
  def self.enabled_in?(organisation = nil, env = ENV)
    return true if enabled?(env)

    organisation = yield if block_given?
    organisation.present? && organisation.conversations_enabled?
  end

  # The same question for the two doors that have nothing but the address (the
  # route constraint, ConversationsSwitch, through doors_shut?): one lookup of the
  # organisation with that id, none while the instance switch is on. A malformed,
  # unknown or missing id is off. It asks no membership.
  def self.enabled_for_id?(organisation_id, env = ENV)
    return true if enabled?(env)

    id = organisation_id_of(organisation_id)
    return false unless id

    Organisation.where(id: id, conversations_enabled: true).exists?
  end

  # Whether the doors of the conversations at the address of an organisation are
  # shut for the person the block finds (ConversationsSwitch.shut?, asked by the
  # route constraint and by the controllers). While the instance switch is on
  # nothing is shut and nobody is loaded. Otherwise the person is found first,
  # whether the organisation is on or off, and whether they belong to it (a
  # membership row, active or not) is asked before its switch: neither the way a
  # timed-out session ends nor the number of statements tells somebody outside the
  # organisation its switch. Only somebody who belongs hears that the doors are shut.
  def self.doors_shut?(organisation_id, env = ENV)
    return false if enabled?(env)

    user = yield
    id = organisation_id_of(organisation_id)
    return false if user.nil? || id.nil?
    return false unless Membership.exists?(user_id: user.id, organisation_id: id)

    !enabled_for_id?(id, env)
  end

  # The id of an organisation as an address spells it, read the way ActiveRecord
  # reads it when the controller finds the organisation (upper case, without
  # dashes, in braces, dashes after every four characters), so a door asks the
  # organisation the page will show. Nil for what is no id.
  def self.organisation_id_of(value)
    Organisation.type_for_attribute(:id).cast(value.to_s)
  end

  # Whether a person has conversations anywhere: the instance switch, or one of
  # their active organisations switched on. Asked by the pages above the
  # organisations (the inbox at /inbox) and by the kind icon of an inbox row,
  # which follows the person who looks. Nobody: the instance switch alone.
  def self.enabled_for?(user, env = ENV)
    return true if enabled?(env)

    organisations_for(user, env).exists?
  end

  # The organisations a person may write in above them (the inbox at /inbox: where its
  # old address of the form leads, "In" of the form): their active
  # organisations in which conversations are on, by name. While the instance switch is
  # on that is every active one. Who may write to whom inside one is
  # Conversations::Recipients and ConversationPolicy.
  #
  # reach: the reach of a token (PersonalAccessToken::Reach), handed in by the doors of a
  # token: among those organisations only the ones the token reaches with every project
  # (Organisation.reached_with_every_project; a conversation belongs to no project). A
  # condition of the same statement, so no organisation outside the reach is loaded.
  # nil, the default: a person without a token, nothing is narrowed.
  def self.organisations_for(user, env = ENV, reach: nil)
    return Organisation.none if user.nil?

    organisations = user.active_organisations
    organisations = organisations.reached_with_every_project(reach) if reach
    organisations = organisations.where(conversations_enabled: true) unless enabled?(env)
    organisations.order(:name, :id)
  end
end
