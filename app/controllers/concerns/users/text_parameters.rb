# frozen_string_literal: true

module Users
  # The Devise doors before sign-in read a form (`user`) and the token of a mail
  # link. Both are meant as text: the form as a hash of texts, the token as one
  # text. A value of another shape counts as not sent, so Devise answers as it
  # answers an empty form or a link without a token.
  #
  # A controller names what it reads: `text_parameters form: { create: [...] },
  # token: :confirmation_token`. Devise reads the form through #resource_params.
  module TextParameters
    extend ActiveSupport::Concern

    included do
      class_attribute :text_form_fields, instance_writer: false, default: {}
      class_attribute :text_token_parameter, instance_writer: false, default: nil

      # Before Devise's own callbacks, which read the token as well.
      prepend_before_action :drop_token_of_another_shape
    end

    class_methods do
      # form: action name => the fields of `user` that action reads.
      def text_parameters(form:, token: nil)
        self.text_form_fields = form.transform_keys(&:to_s).freeze
        self.text_token_parameter = token
      end
    end

    protected

    # Devise's own reads params.fetch(resource_name, {}) and takes whatever stands there.
    def resource_params
      form = params[resource_name]
      return ActionController::Parameters.new unless form.is_a?(ActionController::Parameters)

      form.permit(*text_form_fields.fetch(action_name, [])).select { |_field, value| value.is_a?(String) }
    end

    private

    def drop_token_of_another_shape
      return unless text_token_parameter && params.key?(text_token_parameter)

      params.delete(text_token_parameter) unless params[text_token_parameter].is_a?(String)
    end
  end
end
