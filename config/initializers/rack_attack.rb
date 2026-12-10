# frozen_string_literal: true

# Rate limiting and brute-force protection
class Rack::Attack
  # ===========================================================================
  # PATH MATCHERS — format-tolerant on purpose
  # ===========================================================================
  # Every Rails route ends in an optional (.:format) segment and req.path KEEPS
  # that suffix. `req.path == '/users/sign_in'` is therefore FALSE for
  # "/users/sign_in.json" — a request that still resolves to
  # users/sessions#create and is processed normally. A discriminator returning
  # nil makes Rack::Attack skip the throttle ENTIRELY, so four characters used
  # to disable the limit (measured before the fix: six POSTs to
  # /users/sign_in.json all answered 401, never 429 — unlimited credential
  # stuffing).
  #
  # Same defect class as the detect_participants bypass (#244), which used
  # end_with?. NEITHER == NOR end_with? IS SAFE. Only a prefix match is immune,
  # which is why the /api/ and /webhooks/ throttles further down keep their
  # start_with?. Everything else matches through a constant built from this
  # fragment — pinned by spec/requests/auth_throttle_spec.rb.
  #
  # Trailing and repeated slashes are handled by matching against
  # normalized_path (below), NOT here: the Rails router also resolves POST
  # /users/, POST //users and POST /users// to registrations#create, and
  # req.path keeps every one of those forms verbatim. A `/?` in this suffix only
  # covered ONE of them; the normalizer covers all of them and every anchored
  # matcher routes through it, so this fragment only has to close the .json hole.
  FORMAT_SUFFIX = '(\.[^/]+)?'

  SIGN_IN_PATH = %r{\A/users/sign_in#{FORMAT_SUFFIX}\z}
  # The sign-in door of clients (e-mail and password for a device token). It
  # counts in the buckets of the web sign-in, logins/ip and logins/email: a
  # bucket of its own would double the guesses per address and per minute.
  APP_SIGN_IN_PATH = %r{\A/api/auth/v1/app_sessions#{FORMAT_SUFFIX}\z}
  ADMIN_LOG_IN_PATH = %r{\A/admin/log_in#{FORMAT_SUFFIX}\z}
  PASSWORD_PATH = %r{\A/users/password#{FORMAT_SUFFIX}\z}
  REGISTRATION_PATH = %r{\A/users#{FORMAT_SUFFIX}\z}
  PROVISIONING_SIGNUPS_PATH = %r{\A/api/provisioning/v1/signups#{FORMAT_SUFFIX}\z}
  SIGNUP_HANDOFF_PATH = %r{\A/users/signup_handoff#{FORMAT_SUFFIX}\z}
  CONFIRMATION_PATH = %r{\A/users/confirmation#{FORMAT_SUFFIX}\z}
  UNLOCK_PATH = %r{\A/users/unlock#{FORMAT_SUFFIX}\z}
  DATA_EXPORT_PATH = %r{\A/user_data_export#{FORMAT_SUFFIX}\z}
  MCP_PATH = %r{\A/api/mcp#{FORMAT_SUFFIX}\z}
  DETECT_PARTICIPANTS_PATH = %r{/meetings/detect_participants#{FORMAT_SUFFIX}\z}
  DIRECT_UPLOADS_PATH = %r{\A/rails/active_storage/direct_uploads#{FORMAT_SUFFIX}\z}
  # The doors behind the translate button: the draft of a field
  # (Organisations::TranslationsController), where every request asks a model,
  # and a message somebody else wrote
  # (Organisations::ConversationPostTranslationsController), where the first
  # request for a language does. One budget for both.
  TRANSLATIONS_PATH = %r{\A/org/[^/]+/(translations|conversations/[^/]+/posts/[^/]+/translation)#{FORMAT_SUFFIX}\z}
  # The byte channel of a direct upload: PUT with the signed token from the POST above.
  DISK_UPLOADS_PATH = %r{\A/rails/active_storage/disk/[^/]+\z}
  # The requests a visitor of the public demo can make that call a model: the
  # assistant (a new thread carries the first question, a message, a regenerated
  # answer, an analysis, a retried run of ticket suggestions), the summaries of tickets
  # and meetings, meeting analyses, ticket suggestions from a meeting, participant
  # detection, customer descriptions of a time group, the translation of a draft.
  # Adding a reference or reading asks no model. A comment asks one only with ask_ai
  # (DEMO_ASK_AI_POSTS_PATH).
  DEMO_MODEL_CALL_PATHS = [
    TRANSLATIONS_PATH,
    %r{\A/org/[^/]+/assistant_chats(/[^/]+/(chatposts(/[^/]+/(regenerate|analysis))?|ticket_suggestion_runs/[^/]+/retry))?#{FORMAT_SUFFIX}\z},
    %r{\A/org/[^/]+/projects/[^/]+/tickets/(bulk_summary|[^/]+/create_summary)#{FORMAT_SUFFIX}\z},
    %r{\A/org/[^/]+/projects/[^/]+/meetings/(detect_participants|[^/]+/(create_summary|analyses(/[^/]+)?|ticket_suggestions/run))#{FORMAT_SUFFIX}\z},
    %r{\A/org/[^/]+/time_session_groups/[^/]+/generate_customer_descriptions#{FORMAT_SUFFIX}\z}
  ].freeze
  DEMO_ASK_AI_POSTS_PATH = %r{\A/org/[^/]+/projects/[^/]+/tickets/[^/]+/posts#{FORMAT_SUFFIX}\z}
  # What a page of the conversations sends by itself. An open conversation:
  # the question it asks when its live signal says something came
  # (conversation_live_controller: GET timeline?after=...&live=1), and the read
  # it books once a post such an answer drew has stood on screen
  # (conversation_read_controller: PATCH read?live=1). The open list of the
  # conversations: the rows it asks for again when the count of unread
  # conversations changes, the tab is looked at again or the reader sent a
  # reply beside it (conversation_list_live_controller: GET conversations?live=1).
  # The list above the organisations (GET /conversations, AllConversationsController)
  # asks the same way, for its own address.
  CONVERSATION_LIVE_PATH = %r{\A/org/[^/]+/conversations/[^/]+/timeline#{FORMAT_SUFFIX}\z}
  CONVERSATION_LIVE_READ_PATH = %r{\A/org/[^/]+/conversations/[^/]+/read#{FORMAT_SUFFIX}\z}
  CONVERSATION_LIST_PATH = %r{\A(?:/org/[^/]+)?/conversations#{FORMAT_SUFFIX}\z}
  CONVERSATION_LIVE_QUERY = /(?:\A|&)live=1(?:&|\z)/
  # Per person, not per address: every post makes each open page of the
  # conversation ask once and book one read, and each open list ask once, and
  # ten people behind one office NAT who follow a busy conversation would spend
  # the shared requests/ip budget of the whole office on that alone (300 per 5
  # minutes, the throttle that answered the ticket list with 429 in the avatar
  # incident). The same numbers, for one person and all three requests: a post
  # every two seconds, for five minutes, before a page is told to wait.
  CONVERSATION_LIVE_LIMIT = 300
  CONVERSATION_LIVE_PERIOD = 5.minutes
  # The writes that send invitations into a conversation: a start that names
  # addresses (conversation[invite_emails][]) and "Erneut einladen". Each mails
  # up to Conversations::GuestInvitation::MAX_ADDRESSES addresses nobody has
  # confirmed, and every member whose role takes a seat may write them, so they
  # count per person (conversation_invitations/user below): 20 an hour, at most
  # 200 mails, is more than somebody who answers people in conversations sends,
  # and keeps one account from spending the sender of the instance.
  CONVERSATION_START_PATH = %r{\A/org/[^/]+/conversations#{FORMAT_SUFFIX}\z}
  CONVERSATION_INVITATION_RESEND_PATH = %r{\A/org/[^/]+/conversations/[^/]+/invitations/[^/]+/resend#{FORMAT_SUFFIX}\z}
  CONVERSATION_INVITATIONS_LIMIT = 20
  CONVERSATION_INVITATIONS_PERIOD = 1.hour
  # A successor proposed by an account admin ("Nachfolge vorschlagen …"): the job
  # behind it mails everybody who is alone in a conversation of the
  # organisation, so it counts per person (conversation_successions/user below),
  # with the numbers of the invitations.
  CONVERSATION_SUCCESSION_PATH = %r{\A/org/[^/]+/conversation_succession#{FORMAT_SUFFIX}\z}
  CONVERSATION_SUCCESSIONS_LIMIT = 20
  CONVERSATION_SUCCESSIONS_PERIOD = 1.hour
  # The connection test of the AI access ("Verbindung testen", "Speichern und
  # prüfen"): each asks the configured model for one short answer
  # (Lalabase::Llm::ConnectionCheck), booked nowhere. On a package or a system
  # credential those tokens are the operator's (asked only while the organisation
  # may chat there), and every account admin may press the button, so it counts
  # per person (ai_connection_checks/user below). Ten in ten minutes is more than
  # somebody setting up an access presses.
  AI_CONNECTION_TEST_PATH = %r{\A/org/[^/]+/ai_settings/test_connection#{FORMAT_SUFFIX}\z}
  AI_CONFIGURATION_PATH = %r{\A/org/[^/]+/ai_configuration#{FORMAT_SUFFIX}\z}
  AI_CONNECTION_CHECKS_LIMIT = 10
  AI_CONNECTION_CHECKS_PERIOD = 10.minutes
  # Where signed_in_user_id keeps its answer for the other buckets of a request.
  SIGNED_IN_USER_ID = 'rack.attack.signed_in_user_id'
  # What loading the user returns when no hook threw (a throw may carry nil).
  NOTHING_THROWN = Object.new.freeze

  # Signup allowance per IP. Deliberately generous: a whole invited team can sit
  # behind one office NAT and accept their invitations within the hour (the
  # token path posts here too), and locking that out would be worse than the
  # abuse it prevents. Still cuts the ceiling from the global 300/5min (~3600/h)
  # to 20/h — and since the onboarding seed (S1) every signup writes user +
  # organisation + role + membership + tutorial project with tickets and
  # notifications, that flood is expensive.
  REGISTRATIONS_LIMIT = 20
  REGISTRATIONS_PERIOD = 1.hour

  # Per-IP is the wrong unit against a botnet: whoever rotates addresses inside
  # one provider block never reaches 20 anywhere. The /24 (IPv6: /64) is the
  # smallest unit an attacker cannot leave for free. Higher than the per-IP
  # limit because a whole office building can legitimately sit in one /24.
  REGISTRATIONS_SUBNET_LIMIT = 40
  REGISTRATIONS_SUBNET_PERIOD = 1.hour

  # IPv6 only, one step coarser: a /48-/56 belongs to a single subscriber, so the
  # /64 bucket alone lets one IPv6 customer walk thousands of free /64s. Higher
  # than the /24 limit because a /48 can hold a genuinely large org; low enough
  # that ten thousand registrations/hour from one subscriber cannot hide in it.
  REGISTRATIONS_SUBNET_V6_LIMIT = 100

  # DELIBERATELY A TRACK, NOT A THROTTLE. A global registration cap would let
  # anyone shut the front door for real customers by burning the bucket -- the
  # attacker's requests count too, and the bot trap runs LATER in the stack, so
  # even rejected junk would fill it. This only raises a log line when the
  # instance-wide rate leaves the normal range, which is the thing we actually
  # lacked: noticing a wave at all.
  REGISTRATIONS_GLOBAL_ALERT_LIMIT = 40
  REGISTRATIONS_GLOBAL_ALERT_PERIOD = 1.hour

  # Translations (of a draft, of a message somebody else wrote) per person and
  # minute (translations/user below).
  TRANSLATIONS_LIMIT = 20

  # The public demo (Lalabase::Demo) pays for every visitor's questions out of one
  # daily quota. Without a per-visitor share, the first visitor of the day could
  # spend it all and leave the AI dead for everybody after them.
  DEMO_MODEL_CALL_LIMIT = 10
  DEMO_MODEL_CALL_PERIOD = 10.minutes
  # Files in the demo: 30 an hour of at most 5 MB each per address. The storage
  # budget (Lalabase::Demo::STORAGE_BUDGET_BYTES) is the ceiling for all of them.
  DEMO_UPLOAD_LIMIT = 30
  DEMO_UPLOAD_PERIOD = 1.hour

  # Confirmation resend mails an ARBITRARY address on request — without a limit
  # it is an open relay for harassment and the fastest way to burn the sender
  # reputation. Mirrors the password-reset limit, which has the same property.
  # The unlock form has it too and shares these numbers (unlocks/ip).
  CONFIRMATIONS_LIMIT = 3
  CONFIRMATIONS_PERIOD = 60.seconds

  ### Throttle login attempts per IP ###
  # Web and app sign-in share the bucket (APP_SIGN_IN_PATH).
  throttle('logins/ip', limit: 5, period: 60.seconds) do |req|
    req.ip if post_to?(req, SIGN_IN_PATH) || post_to?(req, APP_SIGN_IN_PATH)
  end

  ### Throttle login attempts per email ###
  # The published login of the demo (Lalabase::Demo) is exempt: every visitor
  # signs in with that one address, and five of them a minute would lock out the
  # sixth. logins/ip still counts each of them.
  throttle('logins/email', limit: 5, period: 60.seconds) do |req|
    email = login_email(req) if post_to?(req, SIGN_IN_PATH) || post_to?(req, APP_SIGN_IN_PATH)
    email unless Lalabase::Demo.published_login?(email)
  end

  ### Throttle the one-time signup link per IP ###
  # A signature nobody can forge is not a reason to answer an endless stream of
  # guesses: this one opens sessions, and the honest visitor follows the link once.
  throttle('signup_handoff/ip', limit: 10, period: 60.seconds) do |req|
    req.ip if get_or_head_to?(req, SIGNUP_HANDOFF_PATH)
  end

  ### Throttle admin login per IP ###
  throttle('admin_logins/ip', limit: 5, period: 60.seconds) do |req|
    req.ip if post_to?(req, ADMIN_LOG_IN_PATH)
  end

  ### Throttle admin login per email ###
  # Mirrors 'logins/email' for the app login. IP-only throttling leaves
  # distributed credential stuffing against a single known admin email
  # (one attempt per rotating IP) unbounded -- and this is the most
  # privileged login in the app. The address comes from Admin::LoginAttempt,
  # which the door (Admin::SessionsController#create) asks as well: the
  # top-level `email` of the form body, NOT user[email].
  throttle('admin_logins/email', limit: 5, period: 60.seconds) do |req|
    Admin::LoginAttempt.call(env: req.env).bucket if post_to?(req, ADMIN_LOG_IN_PATH)
  end

  ### Throttle password reset per IP ###
  throttle('password_resets/ip', limit: 3, period: 60.seconds) do |req|
    req.ip if post_to?(req, PASSWORD_PATH)
  end

  ### Throttle self-registration per IP ###
  # POST /users had no throttle at all before the registration hardening; only
  # the global requests/ip caught it, three orders of magnitude too high.
  throttle('registrations/ip', limit: REGISTRATIONS_LIMIT, period: REGISTRATIONS_PERIOD) do |req|
    req.ip if post_to?(req, REGISTRATION_PATH)
  end

  ### Throttle self-registration per /24 subnet ###
  # Same request, coarser unit. See REGISTRATIONS_SUBNET_LIMIT above.
  throttle('registrations/subnet', limit: REGISTRATIONS_SUBNET_LIMIT,
                                   period: REGISTRATIONS_SUBNET_PERIOD) do |req|
    subnet_of(req.ip) if post_to?(req, REGISTRATION_PATH)
  end

  ### Throttle self-registration per IPv6 /48 ###
  # The /64 above is what a provider hands ONE customer's device, but providers
  # routinely delegate a whole /48-/56 to a single subscriber, so one IPv6 client
  # legitimately holds 256-65536 distinct /64s and could clear the /64 throttle
  # tens of thousands of times per hour. This coarser /48 bucket bounds that;
  # IPv4 returns nil here (already covered by the /24) so the rule skips it.
  throttle('registrations/subnet_v6', limit: REGISTRATIONS_SUBNET_V6_LIMIT,
                                      period: REGISTRATIONS_SUBNET_PERIOD) do |req|
    subnet_v6_of(req.ip) if post_to?(req, REGISTRATION_PATH)
  end

  ### Watch the instance-wide registration rate (alarm only, never blocks) ###
  track('registrations/global', limit: REGISTRATIONS_GLOBAL_ALERT_LIMIT,
                                period: REGISTRATIONS_GLOBAL_ALERT_PERIOD) do |req|
    'all' if post_to?(req, REGISTRATION_PATH)
  end

  ### Throttle website signups by the visitor the website acts for ###
  # Same budgets as the form above: the funnel is the same funnel, only the
  # program in front of it changed.
  throttle('provisioning_signups/ip', limit: REGISTRATIONS_LIMIT,
                                      period: REGISTRATIONS_PERIOD) do |req|
    provisioning_throttle_ip(req) if post_to?(req, PROVISIONING_SIGNUPS_PATH)
  end

  throttle('provisioning_signups/subnet', limit: REGISTRATIONS_SUBNET_LIMIT,
                                          period: REGISTRATIONS_SUBNET_PERIOD) do |req|
    subnet_of(provisioning_throttle_ip(req)) if post_to?(req, PROVISIONING_SIGNUPS_PATH)
  end

  throttle('provisioning_signups/subnet_v6', limit: REGISTRATIONS_SUBNET_V6_LIMIT,
                                             period: REGISTRATIONS_SUBNET_PERIOD) do |req|
    subnet_v6_of(provisioning_throttle_ip(req)) if post_to?(req, PROVISIONING_SIGNUPS_PATH)
  end

  track('provisioning_signups/global', limit: REGISTRATIONS_GLOBAL_ALERT_LIMIT,
                                       period: REGISTRATIONS_GLOBAL_ALERT_PERIOD) do |req|
    'all' if post_to?(req, PROVISIONING_SIGNUPS_PATH)
  end

  ### Throttle confirmation resend per IP ###
  throttle('confirmations/ip', limit: CONFIRMATIONS_LIMIT, period: CONFIRMATIONS_PERIOD) do |req|
    req.ip if post_to?(req, CONFIRMATION_PATH)
  end

  ### Close the sign-up to an address that kept asking which addresses are taken ###
  # Not a throttle: Rack::Attack cannot count answers, only requests. The actor
  # counts each "address taken" it gives (Signups::TakenAddressBrake, where the
  # numbers and the reasons are), this rule only asks whether the door is shut.
  # Both doors, one bucket per client address.
  blocklist('signup_taken/ip') do |req|
    Signups::TakenAddressBrake.banned?(signup_client_ip(req))
  end

  ### Throttle unlock instructions per IP ###
  throttle('unlocks/ip', limit: CONFIRMATIONS_LIMIT, period: CONFIRMATIONS_PERIOD) do |req|
    req.ip if post_to?(req, UNLOCK_PATH)
  end

  ### Throttle GDPR data export requests per IP ###
  # Belt-and-braces: the real throttle is the per-user 24h guard + partial
  # unique index on user_data_exports; this only bounds endpoint abuse per IP.
  throttle('data_exports/ip', limit: 5, period: 1.hour) do |req|
    req.ip if post_to?(req, DATA_EXPORT_PATH)
  end

  ### Throttle webhook endpoints per IP ###
  throttle('webhooks/ip', limit: 30, period: 60.seconds) do |req|
    req.ip if normalized_path(req).start_with?('/webhooks/')
  end

  ### Throttle API requests per IP ###
  throttle('api/ip', limit: 60, period: 60.seconds) do |req|
    next unless normalized_path(req).start_with?('/api/')
    # An authenticated website call is already counted per visitor above. Left
    # in here as well, 60 signups an hour would close the funnel for everyone.
    next if post_to?(req, PROVISIONING_SIGNUPS_PATH) && provisioning_visitor_ip(req)

    req.ip
  end

  ### Throttle API v1 per token (60 req/min) ###
  # Protects against LLM infinite loops + brute force against leaked tokens.
  throttle('api_v1/token', limit: 60, period: 60.seconds) do |req|
    token_bucket(req) if normalized_path(req).start_with?('/api/v1/')
  end

  ### Throttle MCP endpoint per token (60 req/min) ###
  # D8: an MCP client (LLM agent) drives tools/call directly — no server-side loop
  # cap — so a per-token throttle bounds runaway agents + leaked-token brute force.
  # Per-IP is already covered by the 'api/ip' throttle above (/api/ prefix).
  throttle('api_mcp/token', limit: 60, period: 60.seconds) do |req|
    token_bucket(req) if normalized_path(req).match?(MCP_PATH)
  end

  ### Throttle meetings AI participant detection per user ###
  # Gespräche Slice 5 (Eng-Review D5): unpersisted, repeatable LLM endpoint —
  # bound per user so a single account cannot burn the org's AI quota by
  # hammering detection. Warden::Manager runs BEFORE Rack::Attack in the
  # middleware stack, so the authenticated user is available here; IP is the
  # fallback for the unauthenticated edge, and for a session that ends with
  # this request (signed_in_user_id).
  #
  # Matched format-tolerantly like every other path here (DETECT_PARTICIPANTS_PATH
  # at the top of this file) — this endpoint is where the bypass class was first
  # found (#244).
  throttle('meetings/detect_participants/user', limit: 10, period: 60.seconds) do |req|
    signed_in_user_id(req) || req.ip if post_to?(req, DETECT_PARTICIPANTS_PATH)
  end

  ### Throttle translations per user ###
  # Like the detection above: doors that ask a model and can be asked again and
  # again, so one account could spend the organisation's AI quota by itself. 20
  # a minute is more than somebody who writes ever asks (a message, a second
  # language, once more after a change) and stops a loop. A reader's translation
  # of a message counts here too. Its page asks only while the message has none
  # in the reader's language: a kept one comes with the page.
  throttle('translations/user', limit: TRANSLATIONS_LIMIT, period: 60.seconds) do |req|
    signed_in_user_id(req) || req.ip if post_to?(req, TRANSLATIONS_PATH)
  end

  ### Throttle direct uploads per user ###
  # Each blob created here is disk space; DirectUploadsGuard already turns strangers
  # away with 401, so the unit is the signed-in user, with IP as the fallback for the
  # unauthenticated edge. Generous enough for someone pasting screenshots into a text
  # (one request per image), far below what fills a disk in an afternoon.
  throttle('direct_uploads/user', limit: 60, period: 60.seconds) do |req|
    signed_in_user_id(req) || req.ip if post_to?(req, DIRECT_UPLOADS_PATH)
  end

  ### Throttle the byte channel of direct uploads per IP ###
  # The POST above only mints a token; the bytes arrive with PUT /rails/active_storage/
  # disk/:token, signed, without a session, so the user throttle cannot see them and a
  # token holder may upload from any address. One PUT per file, so the same 60 per
  # minute as the token side; per IP because that is all this request carries. A
  # per-user byte budget would need a blob-to-user link the schema does not have
  # (doc/inline_bilder_spike_plan.md, Abschnitt 3, Restluecke).
  throttle('disk_uploads/ip', limit: 60, period: 60.seconds) do |req|
    req.ip if put_to?(req, DISK_UPLOADS_PATH)
  end

  ### Throttle what calls a model per IP in the public demo ###
  # Per IP and not per user: every visitor of the demo is the same user.
  throttle('demo_model_calls/ip', limit: DEMO_MODEL_CALL_LIMIT, period: DEMO_MODEL_CALL_PERIOD) do |req|
    req.ip if Lalabase::Demo.enabled? && demo_model_call?(req)
  end

  ### Throttle files per IP in the public demo ###
  # direct_uploads/user counts one user, and in the demo that is every visitor.
  throttle('demo_uploads/ip', limit: DEMO_UPLOAD_LIMIT, period: DEMO_UPLOAD_PERIOD) do |req|
    req.ip if Lalabase::Demo.enabled? && !(req.get? || req.head?) &&
              req.content_length.to_i > Lalabase::Demo::LARGE_BODY_BYTES
  end

  ### What a page of the conversations sends by itself, per person ###
  # The live load of a conversation, the read of what it drew and the refetch
  # of the open list, in one bucket.
  throttle('conversation_live/user', limit: CONVERSATION_LIVE_LIMIT, period: CONVERSATION_LIVE_PERIOD) do |req|
    conversation_live_user(req)
  end

  ### Invitations into a conversation, per person ###
  # A start that names addresses and "Erneut einladen", in one bucket; the
  # address of the request where nobody is signed in (the door then refuses).
  throttle('conversation_invitations/user', limit: CONVERSATION_INVITATIONS_LIMIT,
                                            period: CONVERSATION_INVITATIONS_PERIOD) do |req|
    signed_in_user_id(req) || req.ip if conversation_invitation_write?(req)
  end

  ### Successor proposals, per person ###
  # The address of the request where nobody is signed in (the door then refuses).
  throttle('conversation_successions/user', limit: CONVERSATION_SUCCESSIONS_LIMIT,
                                            period: CONVERSATION_SUCCESSIONS_PERIOD) do |req|
    signed_in_user_id(req) || req.ip if post_to?(req, CONVERSATION_SUCCESSION_PATH)
  end

  ### Connection tests of the AI access, per person ###
  # The address of the request where nobody is signed in (the door then refuses).
  throttle('ai_connection_checks/user', limit: AI_CONNECTION_CHECKS_LIMIT,
                                        period: AI_CONNECTION_CHECKS_PERIOD) do |req|
    signed_in_user_id(req) || req.ip if ai_connection_check?(req)
  end

  ### General throttling per IP (all requests) ###
  # Not what a page of the conversations of a signed-in person sends by
  # itself: that counts in its own bucket above.
  throttle('requests/ip', limit: 300, period: 5.minutes) do |req|
    req.ip unless normalized_path(req).start_with?('/assets') || conversation_live_user(req)
  end

  # req.path verbatim, with repeated and trailing slashes squeezed out, so the
  # anchored matchers above cannot be skipped by a client that pads the path.
  # //users, /users// and /users/ all resolve to registrations#create, and
  # req.path keeps the padding, so a raw `req.path.match?` misses every one of
  # them -- the same bypass class the .json hole opened, one directory level up
  # (measured against the booted router). normalize_path also guarantees a
  # leading slash and keeps the .:format suffix, which FORMAT_SUFFIX still eats.
  #
  # Memoised in the Rack env: ~14 discriminator blocks call this on every request
  # (including every /assets/* request the requests/ip block evaluates), and
  # normalize_path allocates a fresh string and runs several passes each time.
  # One computation per request instead of fourteen.
  #
  # NOTE the bare-prefix edge: normalize_path drops the trailing slash, so the
  # literal paths /webhooks/, /api/ and /api/v1/ normalise to /webhooks, /api,
  # /api/v1 and no longer match the start_with?('/webhooks/') prefix rules. Those
  # bare paths route nowhere (404), and every real sub-path (/api/v1/x) is
  # unaffected, so this is an accepted, harmless narrowing rather than a hole.
  def self.normalized_path(req)
    req.env['rack.attack.normalized_path'] ||=
      ActionDispatch::Journey::Router::Utils.normalize_path(req.path)
  end

  # One owner for the "POST to this anchored path" test that every throttle below
  # repeats. Without it each new throttle re-inlines `normalized_path(req).match?`
  # by hand and the next one can silently fall back to raw req.path, reopening the
  # padding bypass the normalizer closes (CLAUDE.md: duplicated enforcement).
  def self.post_to?(req, pattern)
    req.post? && normalized_path(req).match?(pattern)
  end

  # The bucket of a bearer token: its digest, never the token. A discriminator is part
  # of the cache key, and the file store writes that key into a file name, so the raw
  # value put the plaintext of every active token into tmp/cache. nil without a token.
  def self.token_bucket(req)
    raw = req.env['HTTP_AUTHORIZATION'].to_s.sub(/\ABearer /, '')
    Digest::SHA256.hexdigest(raw) if raw.present?
  end

  # Rails' own parameters of a request: the query string, then a form, a
  # multipart or a JSON body (by Rails' table of JSON types), the whole body.
  # The same call the door makes later on the same env (Warden's strategy and
  # the controller), so a throttle that reads a parameter here reads what the
  # door reads, and nothing has to be kept in step by hand. Rails keeps the
  # parse in the env, and the router drops the merged hash when it adds the
  # path parameters (ActionDispatch::Http::Parameters#path_parameters=), so the
  # door reads the same parse.
  #
  # A request Rails cannot read (malformed JSON, bytes that are no UTF-8, a
  # parameter type clash, an unreadable multipart body, a Content-Type that is
  # no media type) has no parameters here, and the throttle never raises. The
  # door raises the same error for the same request, before it reads anything.
  # Rack::BadRequest is the mark Rack puts on what it refuses itself and Rails
  # passes on unwrapped: a multipart body past Rack's limits (its boundary, its
  # number of parts or files).
  UNREADABLE_PARAMETERS = [
    ActionController::BadRequest,
    ActionDispatch::Http::Parameters::ParseError,
    Mime::Type::InvalidMimeType,
    Rack::BadRequest
  ].freeze

  def self.rails_params(req)
    ActionDispatch::Request.new(req.env).params
  rescue *UNREADABLE_PARAMETERS
    {}
  end

  # The address a login attempt names, the key of the per-address bucket.
  #
  # The web sign-in reads `user[email]` from Rails' own parameters, as Devise
  # does: from the query string or the body, a form or JSON, whatever its size.
  # Only a hash-like `user` with an `email` of text counts.
  #
  # The app sign-in reads its JSON body and nothing else, so the throttle reads
  # the same: there a query string must not pick the bucket for an address the
  # body does not name. It reads at most LOGIN_BODY_LIMIT bytes (the door's own
  # limit, Lalabase::AuthBodyLimit) and rewinds, and it reads that body whatever
  # the content type says: Rails takes more types for JSON than Rack does.
  #
  # Downcased and stripped, as Devise's case_insensitive_keys and
  # strip_whitespace_keys do. Bytes that are no UTF-8 name no account, and
  # String#downcase raises on them.
  LOGIN_BODY_LIMIT = 4.kilobytes

  def self.login_email(req)
    email = post_to?(req, APP_SIGN_IN_PATH) ? json_login_email(req) : web_login_email(req)
    email.is_a?(String) && email.valid_encoding? ? email.downcase.strip : nil
  end

  def self.web_login_email(req)
    user = rails_params(req)['user']
    user['email'] if user.is_a?(Hash)
  end

  def self.json_login_email(req)
    body = req.body.read(LOGIN_BODY_LIMIT)
    req.body.rewind
    JSON.parse(body.to_s).dig('user', 'email')
  rescue JSON::ParserError, TypeError, NoMethodError
    nil
  end

  # Any method but GET and HEAD: an analysis is updated with PATCH, and a form can
  # carry its method in _method. ask_ai is read from Rails' parameters, where the
  # comment's controller reads it (Organisations::PostsController#create).
  def self.demo_model_call?(req)
    return false if req.get? || req.head?

    path = normalized_path(req)
    return true if DEMO_MODEL_CALL_PATHS.any? { |pattern| path.match?(pattern) }

    path.match?(DEMO_ASK_AI_POSTS_PATH) && rails_params(req)['ask_ai'] == '1'
  end

  # A live load: what an open conversation asks by itself when its live signal
  # says something came (GET timeline?after=...&live=1). The ONE answer to that
  # question: conversation_live_request? asks it here for the buckets and the
  # session, and the controller asks it for what its answer leaves alone
  # (Organisations::ConversationsController#live_load?). The query is matched
  # as text: parsing it here would raise on one Rack cannot decode, inside the
  # middleware.
  def self.conversation_live_load?(req)
    get_or_head_to?(req, CONVERSATION_LIVE_PATH) && req.query_string.to_s.match?(CONVERSATION_LIVE_QUERY)
  end

  # The read of a post that arrived by itself: a live answer drew it, it stood
  # on screen, and the page books the read (PATCH read?live=1,
  # conversation_read_controller). The page says so, as it does for the load.
  # A read of what the person opened or asked for carries no `live` and is
  # theirs. The word of the page decides nothing but the bucket and the
  # session clock: the read is checked like every read.
  def self.conversation_live_read?(req)
    req.patch? && normalized_path(req).match?(CONVERSATION_LIVE_READ_PATH) &&
      req.query_string.to_s.match?(CONVERSATION_LIVE_QUERY)
  end

  # A write that sends invitations into a conversation: "Erneut einladen", or a
  # start whose form names at least one address (read from Rails' own
  # parameters, as the controller reads them). A start to people alone is an
  # ordinary request.
  # "Verbindung testen", or a save of the own access with "Speichern und prüfen"
  # (the `check` the controller reads, Organisations::AiConfigurationsController).
  # A save without it asks no model and stays out of the bucket.
  def self.ai_connection_check?(req)
    return true if post_to?(req, AI_CONNECTION_TEST_PATH)
    return false unless (req.post? || req.patch? || req.put?) && normalized_path(req).match?(AI_CONFIGURATION_PATH)

    rails_params(req)['check'].present?
  end

  def self.conversation_invitation_write?(req)
    return true if post_to?(req, CONVERSATION_INVITATION_RESEND_PATH)
    return false unless post_to?(req, CONVERSATION_START_PATH)

    conversation = rails_params(req)['conversation']
    emails = conversation['invite_emails'] if conversation.is_a?(Hash)
    Array(emails).any? { |email| email.is_a?(String) && email.strip.present? }
  end

  # The refetch of the open list of the conversations: the list asks for its
  # rows again when the count of unread conversations changes, the tab is
  # looked at again or the reader sent a reply beside it
  # (GET conversations?live=1, conversation_list_live_controller).
  # No stream may carry a conversation, so the list asks over HTTP, and the
  # page says that it asked by itself, as it does for the live load. The
  # controller asks this for what it answers (the list alone,
  # Organisations::ConversationsController#list_live?, and
  # AllConversationsController above the organisations). The same address
  # without `live` is the page a person opened, and theirs.
  def self.conversation_list_live?(req)
    get_or_head_to?(req, CONVERSATION_LIST_PATH) && req.query_string.to_s.match?(CONVERSATION_LIVE_QUERY)
  end

  # What a page of the conversations sends by itself: a live load, the read of
  # what a live load drew, or the refetch of the open list. The ONE answer for
  # both buckets and for the session
  # (Organisations::ConversationsController#sent_by_the_page?). Until
  # 2026-11-30 only the load was the page's. The read that followed it counted
  # as the person being there and by address: a page nobody sat at stayed
  # signed in for as long as others wrote, and an office behind one address
  # still spent its shared budget on one busy conversation.
  def self.conversation_live_request?(req)
    conversation_live_load?(req) || conversation_live_read?(req) || conversation_list_live?(req)
  end

  # The signed-in person behind what a page of the conversations sends by
  # itself, nil for any other request and for a request without a session
  # (that one stays in requests/ip). Nil in the public demo too: every visitor
  # is the same person there (Lalabase::Demo), so a bucket per person would be
  # one bucket for all of them, and the loads of one visitor would answer
  # everybody else's page with 429. There these requests count by address.
  def self.conversation_live_user(req)
    return unless conversation_live_request?(req) && !Lalabase::Demo.enabled?

    # The page asks, not the person. This bucket loads the user before any
    # controller does, and loading is what moves a session's last_request_at:
    # said here first, Devise still ends a session that timed out and does not
    # count the load as activity. The controller says the same for a request
    # that reaches it with the user not loaded yet (the demo, this middleware
    # switched off).
    req.env['devise.skip_trackable'] = true
    signed_in_user_id(req)
  end

  # The id of the signed-in user, nil without a session. Loading the user runs
  # Warden's hooks, and a hook ENDS a session by throwing :warden: Devise's
  # timeout, an account that was deactivated, a sign-out on another host
  # (config/initializers/session_version.rb). Thrown out of a discriminator,
  # that unwound past this middleware to Warden::Manager, and the request was
  # counted in no bucket at all, requests/ip (defined last) included: the
  # cookie of an ended session could be replayed without a limit, each request
  # a lookup of the user. Caught here, the request is what it is, one without
  # a session: it counts by address. What the hook threw is kept, and
  # Lalabase::SessionEndAfterCount throws it again once the buckets have
  # counted, so the answer still gives the hook's reason ("your session
  # expired"). Memoised in the Rack env, because several buckets ask.
  def self.signed_in_user_id(req)
    return req.env[SIGNED_IN_USER_ID] if req.env.key?(SIGNED_IN_USER_ID)

    id = nil
    thrown = catch(:warden) do
      id = req.env['warden']&.user&.id
      NOTHING_THROWN
    end
    req.env[Lalabase::SessionEndAfterCount::THROWN] = thrown || {} unless thrown.equal?(NOTHING_THROWN)
    req.env[SIGNED_IN_USER_ID] = id
  end

  def self.put_to?(req, pattern)
    req.put? && normalized_path(req).match?(pattern)
  end

  # HEAD too: Rails runs a GET action for a HEAD request, so a rule that counts
  # only GET leaves the same work reachable without a limit.
  def self.get_or_head_to?(req, pattern)
    (req.get? || req.head?) && normalized_path(req).match?(pattern)
  end

  # The website calls from one address, so a per-IP bucket would lump every
  # visitor of the public pages into one. An authenticated call may therefore
  # name the visitor it acts for. Without a valid secret the claim is ignored
  # and the caller's own address counts, so nobody can pick a bucket before the
  # controller has checked anything.
  def self.provisioning_visitor_ip(req)
    authorization = req.get_header('HTTP_AUTHORIZATION').to_s
    return unless authorization.start_with?('Bearer ')
    return unless Rails.application.config.x.provisioning.authenticated?(authorization.delete_prefix('Bearer '))

    IPAddr.new(req.get_header('HTTP_X_LALABASE_VISITOR_IP').to_s).to_s
  rescue ArgumentError
    nil
  end

  def self.provisioning_throttle_ip(req)
    provisioning_visitor_ip(req) || req.ip
  end

  # Whose sign-up this request is, for the signup_taken/ip rule; nil for every
  # other request. At the provisioning door only a visitor the website named:
  # its own address is never closed out (the controller counts by the same rule).
  def self.signup_client_ip(req)
    if post_to?(req, REGISTRATION_PATH)
      req.ip
    elsif post_to?(req, PROVISIONING_SIGNUPS_PATH)
      provisioning_visitor_ip(req)
    end
  end

  # Network part of an address: the first three octets for IPv4, the first four
  # groups (the /64, what a provider hands a single customer) for IPv6. Returns
  # nil for anything unparseable, which makes Rack::Attack skip the rule rather
  # than throttle a bucket called "".
  def self.subnet_of(ip)
    address = IPAddr.new(ip.to_s)
    # IPv4-mapped IPv6 (::ffff:a.b.c.d) answers ipv6? with true, but its first
    # 64 bits are zero for EVERY such address -- without unwrapping, all mapped
    # clients share the single bucket "::" and 40 requests from one attacker
    # would close registration for the lot of them.
    address = address.native if address.ipv6? && address.ipv4_mapped?
    (address.ipv6? ? address.mask(64) : address.mask(24)).to_s
  rescue ArgumentError
    # IPAddr::InvalidAddressError is an ArgumentError; catching the parent alone
    # also covers a mask that cannot be applied.
    nil
  end

  # The /48 of an IPv6 address, for the coarser second registration bucket.
  # Returns nil for IPv4 (bounded by the /24 already) and for the ipv4-mapped
  # form (unwrapped, then IPv4), so those addresses skip this rule entirely.
  def self.subnet_v6_of(ip)
    address = IPAddr.new(ip.to_s)
    address = address.native if address.ipv6? && address.ipv4_mapped?
    return nil unless address.ipv6?

    address.mask(48).to_s
  rescue ArgumentError
    nil
  end

  # Bilingual on purpose: Rack::Attack runs in front of the locale middleware,
  # so there is no reliable request locale here, and the app serves an English
  # audience too. A single German line would be the only untranslated response
  # a throttled visitor ever sees.
  TOO_MANY_REQUESTS_BODY = "Zu viele Anfragen. Bitte versuchen Sie es später erneut. / Too many requests. Please try again later.\n"

  ### Response on a closed door (signup_taken/ip) ###
  # 429 like a throttle, not Rack::Attack's 403: the door opens again by itself.
  # No RateLimit headers: they would say when, and how many answers are left.
  self.blocklisted_responder = lambda do |_req|
    [429, { 'Content-Type' => 'text/plain' }, [TOO_MANY_REQUESTS_BODY]]
  end

  ### Response on rate limit ###
  self.throttled_responder = lambda do |req|
    match_data = req.env['rack.attack.match_data']
    now = match_data[:epoch_time]

    headers = {
      'RateLimit-Limit' => match_data[:limit].to_s,
      'RateLimit-Remaining' => '0',
      'RateLimit-Reset' => (now + (match_data[:period] - now % match_data[:period])).to_s,
      'Content-Type' => 'text/plain'
    }

    [429, headers, [TOO_MANY_REQUESTS_BODY]]
  end
end

# Every limit above was invisible in the log: a throttled request answers 429
# and disappears, and a track answers nothing at all. Without these two lines a
# wave is only discoverable afterwards, in the database.
%w[throttle track blocklist].each do |event_type|
  ActiveSupport::Notifications.subscribe("#{event_type}.rack_attack") do |_name, _start, _finish, _id, payload|
    request = payload[:request]
    # .inspect the path: PATH_INFO arrives URL-decoded, so a request path
    # containing %0A would otherwise inject attacker-chosen newlines into this
    # log -- forged "[RackAttack] throttle ..." lines that poison the exact
    # wave-detection signal these subscribers exist to provide. requests/ip
    # matches every path, so this is reachable.
    Rails.logger.warn(
      "[RackAttack] #{event_type} rule=#{request.env['rack.attack.matched']} " \
      "ip=#{request.ip} path=#{request.path.inspect}"
    )
  end
end
