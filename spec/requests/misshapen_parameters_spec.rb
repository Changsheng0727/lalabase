# frozen_string_literal: true

require 'rails_helper'

# A parameter of the wrong shape counts as not sent.
#
# The doors below are reached without a session (and the tenant loader by every
# signed-in request). Each reads a value as one text, or a form as one hash of
# texts. A value of another shape (a list, a hash, a list of hashes, and through
# a JSON body a number, true or null) is treated as absent, so the door answers
# as it answers the same request without that value: same status, same redirect
# target, same body where the answer is data. A list or a hash carries the value
# the request would normally send, so a door that took the shape as it came
# would find what that value names.
#
# Every request of a pair runs inside a savepoint that is rolled back, and in a
# fresh session: both see the same records, and a reset or a sign-in in one does
# not change what the other finds. A JSON body is sent with `Accept: text/html`,
# so the pair differs in the shape of one value and in nothing else.
module MisshapenParameters
  # A hash is the right shape for a form. Each lambda takes the form as normally sent.
  FORM_SHAPES = {
    'a text' => ->(_form) { 'text' },
    'a list' => ->(form) { form.values.grep(String) },
    'a list of hashes' => ->(form) { [form] }
  }.freeze

  # A text is the right shape for a value. Each lambda takes the value as normally sent.
  VALUE_SHAPES = {
    'a list' => ->(value) { [value] },
    'a hash' => ->(value) { { 'a' => value } },
    'a list of hashes' => ->(value) { [{ 'a' => value }] }
  }.freeze

  JSON_SHAPES = {
    'a number' => ->(_) { 1 },
    'true' => ->(_) { true },
    'null' => ->(_) {}
  }.freeze

  # Each door: how to reach it, the request it normally gets, which keys of that
  # request hold a form (a hash) and which a value (a text). Every lambda runs
  # inside the example. `answers_any_shape` marks the two doors that were checked and
  # not changed: they answer every shape, if not always as for a missing value.
  DOORS = {
    'the invitation link' => {
      verb: :get, url: -> { organisation_accept_invitation_path(organisation) },
      params: -> { { token: invitation.token } },
      values: [[:token]]
    },
    'the invitation form' => {
      verb: :patch, url: -> { organisation_accept_invitation_path(organisation) },
      params: lambda {
        { invitation: { token: invitation.token, password: password, password_confirmation: password,
                        first_name: 'Otto', last_name: 'Neuling', terms_accepted: '1' } }
      },
      forms: [[:invitation]],
      values: [%i[invitation token], %i[invitation password], %i[invitation password_confirmation],
               %i[invitation first_name], %i[invitation last_name], %i[invitation terms_accepted]]
    },
    'the password reset request' => {
      verb: :post, url: -> { user_password_path },
      params: -> { { user: { email: account.email } } },
      forms: [[:user]], values: [%i[user email]]
    },
    'the new password' => {
      verb: :put, url: -> { user_password_path },
      params: lambda {
        { user: { reset_password_token: account.send_reset_password_instructions,
                  password: 'another-passphrase-42', password_confirmation: 'another-passphrase-42' } }
      },
      forms: [[:user]],
      values: [%i[user reset_password_token], %i[user password], %i[user password_confirmation]]
    },
    'the password link' => {
      verb: :get, url: -> { edit_user_password_path },
      params: -> { { reset_password_token: account.send_reset_password_instructions } },
      values: [[:reset_password_token]]
    },
    'the confirmation resend' => {
      verb: :post, url: -> { user_confirmation_path },
      params: -> { { user: { email: unconfirmed.email } } },
      forms: [[:user]], values: [%i[user email]]
    },
    'the confirmation link' => {
      verb: :get, url: -> { user_confirmation_path },
      params: -> { { confirmation_token: unconfirmed.confirmation_token } },
      values: [[:confirmation_token]]
    },
    'the unlock request' => {
      verb: :post, url: -> { user_unlock_path },
      params: -> { { user: { email: account.email } } },
      forms: [[:user]], values: [%i[user email]]
    },
    'the unlock link' => {
      verb: :get, url: -> { user_unlock_path },
      params: -> { { unlock_token: account.send_unlock_instructions } },
      values: [[:unlock_token]]
    },
    'the tenant loader (a view state, signed in)' => {
      verb: :get, url: -> { '/api/view_states/probe' },
      params: -> { { organisation_id: organisation.id } },
      signed_in: lambda {
        user = create(:user)
        ActsAsTenant.with_tenant(organisation) do
          create(:membership, user: user, organisation: organisation,
                              role: create(:role, organisation: organisation), active: true)
        end
        user
      },
      values: [[:organisation_id]]
    },
    'the sign-in' => {
      verb: :post, url: -> { user_session_path }, answers_any_shape: true,
      params: -> { { user: { email: account.email, password: password, remember_me: '1' } } },
      forms: [[:user]], values: [%i[user email], %i[user password], %i[user remember_me]]
    },
    'the registration' => {
      verb: :post, url: -> { user_registration_path }, answers_any_shape: true,
      params: lambda {
        { user: { first_name: 'Otto', last_name: 'Neuling', email: 'otto.neu@example.com',
                  password: password, password_confirmation: password, terms_accepted: '1' } }
          .merge(bot_trap_params)
      },
      forms: [[:user]],
      values: [%i[user first_name], %i[user email], %i[user password], %i[user password_confirmation],
               %i[user terms_accepted]]
    }
  }.freeze
end

RSpec.describe 'A parameter of the wrong shape counts as not sent', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }
  let(:invitation) { ActsAsTenant.with_tenant(organisation) { create(:invitation, organisation: organisation) } }
  let(:password) { 'a-long-passphrase-42' }
  let(:account) { create(:user, password: password, password_confirmation: password) }
  let(:unconfirmed) { create(:user, confirmed_at: nil) }

  def value_at(params, path)
    path.reduce(params) { |hash, key| hash[key] }
  end

  # The request with the value at `path` replaced, or removed.
  def with_value(params, path, value, remove: false)
    params = params.deep_dup
    *parents, key = path
    target = parents.reduce(params) { |hash, parent| hash[parent] = hash[parent].dup }
    remove ? target.delete(key) : target[key] = value
    params
  end

  # A JSON body in a request that asks for a page, as a form would. A GET carries
  # its body through Rack::MethodOverride, the way Rails' own `as: :json` does.
  def send_request(verb, url, params, json:)
    return process(verb, url, params: params) unless json

    headers = { 'CONTENT_TYPE' => 'application/json', 'ACCEPT' => 'text/html' }
    if verb == :get
      headers['X-HTTP-Method-Override'] = 'GET'
      verb = :post
    end
    process(verb, url, params: params.to_json, headers: headers)
  end

  # Status, redirect target and (for data answers) body of one request, rolled back.
  # A new organisation's id in a redirect is the same place for both requests.
  def answer_of(verb, url, params, json:, signed_in_as: nil)
    reset!
    sign_in(signed_in_as) if signed_in_as
    answer = nil
    ActiveRecord::Base.transaction(requires_new: true) do
      answer = begin
        send_request(verb, url, params, json: json)
        body = response.media_type == 'application/json' ? response.parsed_body : nil
        { status: response.status, location: response.location&.gsub(/\h{8}(-\h{4}){3}-\h{12}/, '<id>'),
          body: body }
      rescue StandardError => e
        { status: 500, error: e.class.name }
      end
      raise ActiveRecord::Rollback
    end
    answer
  end

  def expect_same_answer_as_without(door, path, shape, json:)
    base = instance_exec(&door[:params])
    url = instance_exec(&door[:url])
    signed_in_as = door[:signed_in] ? instance_exec(&door[:signed_in]) : nil
    misshapen_params = with_value(base, path, shape.call(value_at(base, path)))

    misshapen = answer_of(door[:verb], url, misshapen_params, json: json, signed_in_as: signed_in_as)
    expect(misshapen[:status]).to be < 500, "answered #{misshapen.inspect}"
    return if door[:answers_any_shape]

    without_params = with_value(base, path, nil, remove: true)
    without = answer_of(door[:verb], url, without_params, json: json, signed_in_as: signed_in_as)
    expect(misshapen).to eq(without)
  end

  MisshapenParameters::DOORS.each do |door_name, door|
    describe door_name do
      [[door[:forms], MisshapenParameters::FORM_SHAPES], [door[:values], MisshapenParameters::VALUE_SHAPES]]
        .each do |paths, shapes|
        (paths || []).each do |path|
          shapes.each do |shape_name, shape|
            it "answers `#{path.join('.')}` sent as #{shape_name} as if it were not sent" do
              expect_same_answer_as_without(door, path, shape, json: false)
            end
          end

          MisshapenParameters::JSON_SHAPES.each do |shape_name, shape|
            it "answers `#{path.join('.')}` sent as #{shape_name} in a JSON body as if it were not sent" do
              expect_same_answer_as_without(door, path, shape, json: true)
            end
          end
        end
      end
    end
  end

  describe 'the invitation link, looked up' do
    it 'does not find the invitation through a list that holds its token' do
      get organisation_accept_invitation_path(organisation), params: { token: [invitation.token] }

      expect(response).to redirect_to(root_path)
      expect(flash[:notice]).to eq(I18n.t('flash.accept_invitations.invalid_invitation'))
    end

    it 'still opens the invitation for its token' do
      get organisation_accept_invitation_path(organisation), params: { token: invitation.token }

      expect(response).to have_http_status(:ok)
    end

    MisshapenParameters::VALUE_SHAPES.each do |shape_name, shape|
      it "asks the database for no invitation when the token is #{shape_name}" do
        token = shape.call(invitation.token)
        statements = capture_sql do
          get organisation_accept_invitation_path(organisation), params: { token: token }
        rescue StandardError
          nil
        end

        expect(statements.grep(/\bFROM "invitations"/)).to be_empty
      end
    end
  end
end
