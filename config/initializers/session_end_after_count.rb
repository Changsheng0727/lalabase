# frozen_string_literal: true

# Right behind Rack::Attack, inside Warden::Manager: throws to Warden the end of
# a session that a bucket of Rack::Attack came upon while it loaded the user
# (Rack::Attack.signed_in_user_id), once the request is counted. Why:
# Lalabase::SessionEndAfterCount. Rack::Attack is in the stack already: its
# railtie adds it before the application's initializers run.
#
# Explicit require: initializers run before the autoloader serves lib/ (same as
# Lalabase::OrganisationHostGate).
require 'lalabase/session_end_after_count'
Rails.application.config.middleware.insert_after(Rack::Attack, Lalabase::SessionEndAfterCount)
