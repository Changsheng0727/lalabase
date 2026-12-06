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

# Rails 8.1 parses query parameters at ampersands, but both log lines that carry a query
# split it at semicolons as well: the request line (Request#filtered_path) and the
# "Redirected to" line (Response#filtered_location). Extend each Rails redaction to the
# end of the actual value, which ends at the next ampersand (or the fragment of a location).
module SemicolonParameterRedaction
  REST_OF_VALUE = /=\[FILTERED\];[^&#]*/

  def self.extend_redactions(text)
    text.gsub(REST_OF_VALUE, '=[FILTERED]')
  end

  # The request line.
  module Request
    private

    def filtered_query_string
      SemicolonParameterRedaction.extend_redactions(super)
    end
  end

  # The location of a redirect.
  module Response
    private

    def parameter_filtered_location
      SemicolonParameterRedaction.extend_redactions(super)
    end
  end
end

ActiveSupport.on_load(:action_dispatch_request) { prepend SemicolonParameterRedaction::Request }
ActiveSupport.on_load(:action_dispatch_response) { prepend SemicolonParameterRedaction::Response }
