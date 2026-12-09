# frozen_string_literal: true

# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += %i[
  passw email secret token _key crypt salt certificate otp ssn translations
]

# A push address (PUT /api/v1/push_subscription) names a device: the key itself,
# at any depth, and no other key that merely contains the word.
Rails.application.config.filter_parameters << /\Aendpoint\z/

# Directory searches can contain a person's email or street address.
# filtered_path sees the raw query keys, including percent-encoded and bracketed forms.
Rails.application.config.filter_parameters << /\A(?:q|%71)(?:\z|\[|%5[bB])/

# Rails 8.1 parses query parameters at ampersands, but both log lines that carry a query
# split it at semicolons as well: the request line (Request#filtered_path) and the
# "Redirected to" line (Response#filtered_location). Extend each Rails redaction to the
# end of the actual value, which ends at the next ampersand (or the fragment of a location).
module SemicolonParameterRedaction
  def self.complete(query)
    query.gsub(/=\[FILTERED\];[^&]*/, '=[FILTERED]')
  end

  module Request
    private

    def filtered_query_string
      SemicolonParameterRedaction.complete(super)
    end
  end

  module Redirect
    private

    def parameter_filtered_location
      super.sub(/\?[^#]*/) { |query| SemicolonParameterRedaction.complete(query) }
    end
  end
end

ActiveSupport.on_load(:action_dispatch_request) { prepend SemicolonParameterRedaction::Request }
ActiveSupport.on_load(:action_dispatch_response) { prepend SemicolonParameterRedaction::Redirect }

# Router redirects publish the raw Location header. Give their logger the same
# filtered location as controller redirects, preserving the response and event.
require 'action_dispatch/log_subscriber'

module FilterRouteRedirectLog
  def redirect(event)
    return super unless event.payload[:location]

    response = ActionDispatch::Response.new(event.payload[:status], { 'Location' => event.payload.fetch(:location) })
    response.request = event.payload.fetch(:request)
    logged = event.dup
    logged.payload = event.payload.merge(location: response.filtered_location)
    super(logged)
  end
end

ActionDispatch::LogSubscriber.prepend(FilterRouteRedirectLog)
