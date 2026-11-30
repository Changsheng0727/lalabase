# frozen_string_literal: true

module Lalabase
  # Hands Warden the end of a session that a bucket of Rack::Attack came upon
  # while it counted the request.
  #
  # A bucket per person loads the signed-in user (Rack::Attack.signed_in_user_id),
  # and loading the user is where Warden's hooks end a session, by throwing
  # :warden with the reason: Devise's timeout (message :timeout), an account
  # that was deactivated, a sign-out on another host
  # (config/initializers/session_version.rb). The bucket catches the throw, so
  # the request is counted (by address, as one without a session), and keeps
  # what was thrown. This middleware stands right behind Rack::Attack and
  # throws it again, to Warden::Manager in front of both: the failure app
  # answers with the reason the hook gave, as it did before the buckets loaded
  # the user.
  #
  # Until 2026-11-30 the throw was caught and dropped. The hook had already
  # signed the session out, so the application's own authentication found no
  # user and answered the generic "unauthenticated": a session that timed out
  # no longer said so (the live load and the read of an open conversation, a
  # direct upload, participant detection).
  #
  # A request a bucket refused never gets here: it is answered 429.
  class SessionEndAfterCount
    # Where Rack::Attack.signed_in_user_id keeps what the hook threw.
    THROWN = 'lalabase.session_end_thrown'

    def initialize(app)
      @app = app
    end

    def call(env)
      throw :warden, env.delete(THROWN) if env.key?(THROWN)

      @app.call(env)
    end
  end
end
