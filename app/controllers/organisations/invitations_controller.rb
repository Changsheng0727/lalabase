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

  # Changes the role or the language of a pending invitation, never its address.
  # Each of the two selects in the list of pending invitations sends one of them.
  # Nothing is mailed: "send again" writes in the language the invitation has then.
  def update
    @invitation = policy_scope(Invitation).find(params[:id])
    authorize @invitation
    changes = named_changes

    if @role_error
      back_to_the_list alert: @role_error
    elsif @invitation.change_while_pending(**changes)
      back_to_the_list notice: (t('flash.invitations.updated') if @invitation.saved_changes?)
    else
      # Accepted in between: refused like every change of an accepted invitation.
      authorize @invitation
      back_to_the_list alert: @invitation.errors.full_messages.to_sentence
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
    role, @role_error = role_named(params.dig(:invitation, :role_id))
    @invitation.role = role if role
  end

  # [the role a form names, or nil for none] and [why it cannot be named, or nil].
  def role_named(sent)
    return [nil, nil] if sent.nil? || sent == ''

    role = policy_scope(Role).find_by(id: sent) if sent.is_a?(String)
    return [nil, t('organisations.invitations.new.role_unavailable')] if role.nil?
    return [nil, t('member_management.invitation_role_refused')] unless role.grantable_by_invitation?

    [role, nil]
  end

  # What the form of a pending invitation asks to change: `role` when it names a
  # role (empty: none, so the acceptance gives the default role), `locale` when it
  # names a language. A field that was not sent changes nothing, and neither does
  # the address, whatever a request sends. The role goes through the same two
  # refusals as a new invitation; a language the application does not offer is
  # refused by the model. A form of another shape is a missing form (400).
  def named_changes
    form = params.require(:invitation)
    raise ActionController::ParameterMissing, :invitation unless form.is_a?(ActionController::Parameters)

    changes = {}
    unless form[:role_id].nil?
      role, @role_error = role_named(form[:role_id])
      changes[:role] = role
    end
    changes[:locale] = form[:locale] if form[:locale].is_a?(String) && form[:locale].present?
    changes
  end

  # The list of pending invitations stands on the member page, in the state the
  # person left it (search, order, the open member).
  def back_to_the_list(**flash_message)
    redirect_to organisation_memberships_path(@current_organisation, **helpers.membership_list_params),
                status: :see_other, **flash_message.compact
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
