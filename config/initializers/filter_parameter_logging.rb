# frozen_string_literal: true

# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += %i[
  passw email secret token _key crypt salt certificate otp ssn translations
]

# Directory searches can contain a person's email or street address.
# filtered_path sees the raw query keys, including percent-encoded and bracketed forms.
Rails.application.config.filter_parameters << /\A(?:q|%71)(?:\z|\[|%5[bB])/

# Rails 8.1 parses query parameters at ampersands, but its path logger also splits
# at semicolons. Extend each Rails redaction to the end of the actual value.
module SemicolonParameterRedaction
  private

  def filtered_query_string
    super.gsub(/=\[FILTERED\];[^&]*/, '=[FILTERED]')
  end
end

ActiveSupport.on_load(:action_dispatch_request) { prepend SemicolonParameterRedaction }
