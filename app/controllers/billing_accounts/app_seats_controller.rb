# frozen_string_literal: true

module BillingAccounts
  # The app seats of one billing account, for its customer: how many are booked
  # and taken, and who holds one (/billing/:billing_account_id/app_seats).
  #
  # Outside the organisations and without a tenant, like
  # BillingAccountsController: the seats are a statement about the account.
  #
  # Three questions, in this order, for every action:
  # 1. May this person see the seats of the account at all
  #    (AccountPolicy#show_app_seats?: the owner and its account admins)?
  #    Anybody else is answered as on the account page itself.
  # 2. Has the account booked seats (a contract in force or agreed for later),
  #    or does somebody still hold one from a contract that is over? With
  #    neither there is no page: 404, for the owner as well. Asked after the
  #    first question, so the answer tells a stranger nothing. A seat outlives
  #    its contract; the page stays while one is taken, so it can be released.
  # 3. For a write: the person named in the request is looked up among the
  #    people this viewer is shown (AppSeatPolicy::Scope, which is
  #    AppSeats::Reach). An id outside it is answered like one that names
  #    nobody: 404. The actors ask the reach again under the account's lock.
  class AppSeatsController < ApplicationController
    skip_before_action :load_tenant_from_session

    after_action :verify_authorized

    before_action :set_account
    before_action :require_seats

    def index
      @roster = roster
    end

    def create
      person = listed_person(params[:user_id])
      result = Actors::AssignAppSeat.call(account: @account, person: person, current_user: current_user)
      answer(result, person, notice: t('controllers.billing_accounts.app_seats.assigned', name: name_of(person)))
    end

    def destroy
      person = listed_person(params[:id])
      result = Actors::ReleaseAppSeat.call(account: @account, person: person, current_user: current_user)
      answer(result, person, notice: released_notice(person))
    end

    private

    # Account is not tenant-scoped, so a plain find is correct; the guard
    # against a stranger's account is the policy call right behind it.
    def set_account
      @account = Account.find(params[:billing_account_id])
      authorize @account, :show_app_seats?
    end

    def require_seats
      return if contract.present? || @account.app_seats.exists?

      raise ActiveRecord::RecordNotFound
    end

    def contract
      AppSeats::Contract.standing_for(@account)
    end

    # How long the app goes on is said only while a contract stands: without
    # one the seat opened nothing.
    def released_notice(person)
      key = contract.present? ? 'released' : 'released_without_contract'
      t("controllers.billing_accounts.app_seats.#{key}", name: name_of(person), days: AppSeat::RELEASE_GRACE_DAYS)
    end

    # Spelled as the viewer chose, like the rows of the list. Asked inside an
    # action, never in a before_action: `helpers` keeps the instance variables
    # of the moment it is first called.
    def name_of(person)
      helpers.viewer_display_name(person)
    end

    # Without a contract and without a seat there is no list any more
    # (#require_seats); the answer leads back to the account.
    def list_or_account_path
      return billing_account_path(@account) if contract.nil? && !@account.app_seats.exists?

      billing_account_app_seats_path(@account)
    end

    # `to_s`: a list where one id belongs names nobody, like any other text
    # that is no id.
    def listed_person(id)
      policy_scope(@account, policy_scope_class: AppSeatPolicy::Scope).find_by!(id: id.to_s)
    end

    def roster
      AppSeats::Roster.call(account: @account, viewer: current_user)
    end

    # The answer draws the whole list again, not one row: a seat that was given
    # or released changes what every other row may do (the last seat taken
    # switches the others off).
    def answer(result, person, notice:)
      message = result.success? ? { notice: notice } : { alert: result.errors.to_sentence }
      respond_to do |format|
        format.turbo_stream do
          render turbo_stream: turbo_stream.replace(
            'app_seats_roster', partial: 'billing_accounts/app_seats/roster',
                                locals: { account: @account, roster: roster, focus_person_id: person.id, **message }
          ), status: (result.success? ? :ok : :unprocessable_content)
        end
        format.html { redirect_to list_or_account_path, **message }
      end
    end
  end
end
