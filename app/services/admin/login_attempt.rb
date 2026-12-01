# frozen_string_literal: true

# What an admin login names: the address and the password of its form body.
# The ONE answer to that question, asked by the brake (Rack::Attack bucket
# admin_logins/email) and by the door (Admin::SessionsController#create), so
# both always agree on the address a request names.
#
# It reads the form the login page sends and nothing else: not the query
# string, not a JSON body. The content type counts as sent (Rack::MediaType,
# as the brake of the app sign-in reads it); Rails' own reading takes more
# types for JSON. The body is parsed by Rack itself, not through
# request_parameters, which would hold a parsed JSON body as well. A field
# counts only as text of valid encoding without a NUL byte: a list, a hash,
# other bytes or a body Rack cannot parse name no account, and none of them
# raises.
module Admin
  class LoginAttempt
    FORM_MEDIA_TYPE = 'application/x-www-form-urlencoded'
    UNPARSEABLE = [
      Rack::QueryParser::ParameterTypeError,
      Rack::QueryParser::InvalidParameterError,
      Rack::QueryParser::QueryLimitError
    ].freeze

    # form    - true when the body was sent as a form; the door answers 415 otherwise.
    # email   - the address as sent, or nil.
    # password - the password as sent, or nil.
    Result = Data.define(:form, :email, :password) do
      def form? = form

      # Both fields usable: only then is an account looked up.
      def names_account? = email.present? && password.present?

      # The key of the per-address bucket: the address downcased and stripped.
      def bucket = email&.downcase&.strip.presence
    end

    def self.call(env:)
      new(env: env).call
    end

    def initialize(env:)
      @env = env
    end

    def call
      return Result.new(form: false, email: nil, password: nil) unless form?

      fields = form_fields
      Result.new(form: true, email: text(fields['email']), password: text(fields['password']))
    end

    private

    def form?
      Rack::MediaType.type(@env['CONTENT_TYPE']) == FORM_MEDIA_TYPE
    end

    def form_fields
      Rack::Request.new(@env).POST
    rescue *UNPARSEABLE
      {}
    end

    def text(value)
      value if value.is_a?(String) && value.valid_encoding? && !value.include?("\0")
    end
  end
end
