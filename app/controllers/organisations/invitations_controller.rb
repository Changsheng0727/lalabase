# frozen_string_literal: true

# app/controllers/invitations_controller.rb
class Organisations::InvitationsController < Organisations::BaseController
  before_action :authenticate_user!
  # Remove the duplicate set_organisation - it's already called in BaseController
  # before_action :set_organisation

  def new
    # The inviter's own language is the start: on a page of an organisation that
    # is the language of this request.
    @invitation = Invitation.new(locale: I18n.locale.to_s)
    @invitation.organisation = @current_organisation
    @organisation = @current_organisation # For compatibility with the view
    authorize @invitation
    load_roles
  end

  def create
    @invitation = @current_organisation.invitations.build(invitation_params)
    @invitation.sent_at = Time.current
    @invitation.inviter = current_user
    # No language sent, or an empty one: the inviter's. One the application does
    # not offer is refused by the model.
    @invitation.locale = I18n.locale.to_s if @invitation.locale.blank?
    @organisation = @current_organisation # For compatibility with the view
    authorize @invitation
    name_role

    if @role_error.nil? && @invitation.save
      InvitationMailer.with(invitation: @invitation).invite_email.deliver_later
      redirect_to organisation_memberships_path(@current_organisation), notice: t('flash.invitations.sent')
    else
      # A refused role stops before the save: the other fields are checked all
      # the same, so the form names everything at once.
      @invitation.valid? if @role_error
      load_roles
      flash.now[:alert] = t('flash.invitations.send_error')
      render :new, status: :unprocessable_content
    end
  end

  def destroy
    @invitation = policy_scope(Invitation).find(params[:id])
    @organisation = @current_organisation # For compatibility
    authorize @invitation
    @invitation.destroy
    redirect_to organisation_memberships_path(@current_organisation), notice: t('flash.invitations.deleted')
  end

  def copy_link
    @invitation = policy_scope(Invitation).find(params[:id])
    authorize @invitation
    response.headers['Cache-Control'] = 'no-store'
    render json: { url: organisation_accept_invitation_url(organisation_id: @current_organisation.id, token: @invitation.token) }
  end

  def resend
    @invitation = policy_scope(Invitation).find(params[:id])
    authorize @invitation
    @invitation.update!(sent_at: Time.current)
    InvitationMailer.with(invitation: @invitation).invite_email.deliver_later
    redirect_to organisation_memberships_path(@current_organisation), status: :see_other,
                                                                      notice: t('flash.invitations.sent')
  end

  private

  def invitation_params
    params.require(:invitation).permit(:email, :locale)
  end

  # The role the form names, never assigned as it came: it is looked up among
  # the roles the inviter can see, and an invitation carries it only when
  # Role#grantable_by_invitation? says so. Empty is "no role": the acceptance
  # gives the default role then.
  #
  # Two refusals, on purpose not more: a role with administration power gets
  # the sentence that says why (the form shows such a role, disabled). Anything
  # else that names no role of this organisation (another organisation's, a
  # deleted one, an invented id, a list) gets one other answer, the same for
  # all of them.
  def name_role
    sent = params.dig(:invitation, :role_id)
    return if sent.nil? || sent == ''

    role = policy_scope(Role).find_by(id: sent) if sent.is_a?(String)
    if role.nil?
      @role_error = t('organisations.invitations.new.role_unavailable')
    elsif !role.grantable_by_invitation?
      @role_error = t('member_management.invitation_role_refused')
    else
      @invitation.role = role
    end
  end

  # Every role of the organisation, so the form can show the refused ones too,
  # with the rights the rule reads. The default role is the one the acceptance
  # would give when the invitation names none.
  def load_roles
    @roles = policy_scope(Role).includes(:permissions).order(:title).to_a
    default_id = Role.default_for_organisation(@current_organisation)&.id
    @default_role = @roles.find { |role| role.id == default_id }
  end
end
