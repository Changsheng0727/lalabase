# Map: app/services/notifications (as of 2026-12-09)

Processes OutboxEvents into Notifications. The full chain (Trackable → Activity → OutboxEvent →
OutboxConsumeJob → here) is mapped in `docs/architektur/seiteneffekt_ketten.md`.

* **Entry point: `fanout_service.rb`** (~640 LOC) — determines WHO receives a Notification.
  **DUAL-PATH:** Tickets = subscription-based (`NotificationSubscription` + user settings filter),
  non-tickets (Project/Document/Note/…) = score-based. Changes to recipient rules
  must ALWAYS check both paths.
* `score_calculator.rb` — priority score (non-ticket path only)
* `suppressor.rb` — suppresses duplicates/self-notifications
* `group_key_builder.rb` — notification grouping (`find_or_create_group`): when a row accepts an
  event (`can_add_to_group?`, `complete_post_group?`), lookup, keys, locking, creation.
  **One lock per group** (`with_group_lock`): a transaction advisory lock on the group key, taken
  at the run's first recipient and held until `OutboxEvent#process!` commits, so a second run of
  the group waits and then sees what the first wrote. Lock order: outbox event row, post row of a
  comment, the group lock, the group's notification rows; nothing else takes the group lock. The
  wait is bounded (`GROUP_LOCK_WAIT`, in a savepoint of its own, `lock_timeout` put back after
  it); running out raises `LockFailedError`, a failed run its outbox event plans again.
* `row_events.rb` — **the single place** that changes `group_count`, `first_event_at`, `last_event_at`
  and `happened_at` on an existing row, together with the event's actor and payload
  (`RowEvents.fold!`): locks the row, reloads it, rejects a row that is gone, read or archived,
  checks the caller's rule (block) under the lock, only widens the span, and saves with
  `save!` (callbacks, signal). Returns true or false; if false, the builder creates a new row.
  ⚠️ `last_event_at` is when the latest event **reached** the row (`RowEvents.arrival`), not when
  it happened (`happened_at`); the file's header has the rule.
  Two more writes serve the one row of a conversation: `RowEvents.reopen!` brings a read or
  archived row back with a new event (count one, the event's times, actor and payload; a
  conversation's archived row comes back first as its reader's read mark leaves it,
  `Conversations::RowBackFromArchive`, and then takes the event through `fold!` or `reopen!`), and
  `RowEvents.read_up_to!` reads a row up to a shown post or leaves it unread with the posts after it.
  Its block queries metadata under the row lock, only for an unread row. Conversation payload
  `post_ids` records the posts that actually notified this recipient and shrinks on partial reads;
  a timestamp span cannot represent posts skipped during inactive membership.
* `broadcast_service.rb` — in-app delivery via Turbo Streams. The “New notifications” banner
  (`notifications/_new_notifications_banner`, shared with the combined inbox) REPLACES the empty
  placeholder, in the recipient's language; until 13 November 2026, the text ended up inside the hidden
  placeholder and was never visible. The badge broadcast writes the two unread numbers of the
  navigation (`unread_split.rb`) as plain integers, enqueued in the recipient's language.
* `announce_rows.rb` — `broadcast_creation` for rows a write just made, after its commit, under
  the rows' tenant. Reports a row that cannot be announced (database or queue away) and never
  raises it: raised after the commit, a failure turned a written reply to a conversation into
  "not sent" (until 2026-11-30). Any other error is a bug: raised outside production
  (`config.x.actors.reraise_unexpected`), reported in production.
  An actor calls it inside `enqueue_after_commit`; it lives here because an actor does not rescue
  `StandardError` itself.
* **Push to clients** (since 2026-12-09, API 1.26.0): a client names a Web Push address per access
  token (`PushSubscription`, `Actors::SavePushSubscription`, checked by `push_endpoint.rb`). Four
  parts, one seam:
  * `push_announce.rb` (`PushAnnounce.call(rows:)`): the seam between a written row and the push.
    Called at **both** places that write rows: the end of `FanoutService#batch_broadcast` (the new
    rows and the rows an event folded into) and `Actors::PostToConversation` (inside
    `enqueue_after_commit`, `outcome.rows + outcome.folded`). One query for the subscriptions of the
    readers, one `PushDeliveryJob` per in-app row and subscription. It enqueues **after the commit
    of every open transaction** (`ActiveRecord.after_all_transactions_commit`): Solid Queue writes a
    job on a connection of its own, so a job enqueued inside the fanout's transaction stayed after
    the rollback of a failed run (measured; `push_announce_spec.rb`, "a run that fails after the
    enqueue"). It **never raises**, in no environment: it runs inside the fanout's transaction, and a
    push is a hint that may not cost a notification. Errors go to `Rails.error` with the row ids.
  * `push_rule.rb` (`PushRule.push?(row:, reader:)`): which rows push. A comment, a message, an
    assignment to the reader, a mention; never the reader's own action, never a quiet row. Quiet and
    the actions come from `RowLine` (`quiet?`, `ASSIGNMENTS`, `assignment_activity_ids`), so a quiet
    action added there stops pushing here (`push_rule_spec.rb`, "following RowLine"). Asked only at
    send time. No code writes a mention row today; the rule and its spec take a hand-built one.
  * `app/jobs/notifications/push_delivery_job.rb`: asks everything again when it runs, in this
    order: the switch (`SystemSetting.push_delivery_enabled?`), the subscription, the token (active,
    not read-only) and its person (may sign in), `InboxQuery.row` with the token's reach, in-app and unread, the
    rule, the address (`PushEndpoint` again: listed host, public). Any no stops it quietly. The
    answer: 201 delivered (failures reset), 404/410 the subscription is deleted, 429/5xx/timeout
    and a host that leads to no public address (a failed lookup looks the same) `retry_on`
    (5 attempts, `:polynomially_longer`, the last counts a failure), anything else is reported and
    counted. The log names the subscription and the outcome, never the address. One push runs at
    a time on the instance (`limits_concurrency`, key `relay`): pushes share the worker threads of
    every other job (`config/queue.yml`), and a relay that hangs holds one of them
    (`push_delivery_concurrency_spec.rb`).
  * `push_client.rb` (`PushClient.call`, `.request` builds without sending): `POST` without a body,
    `TTL: 86400`, `Urgency: high`, `Topic:` the row id without dashes; no redirect followed; open 4 s,
    read 8 s; through `Lalabase::Llm::PublicEndpointAdapter` (the plain adapter only where
    `PushEndpoint.local_hosts_allowed?`, development and test).
  `Notifications::PushSubscriptionPurgeJob` (daily) removes subscriptions whose token ended or may
  only read, or whose address failed for 14 days; a client that names the same address again resets
  its failures. The web inbox, the mails and the MCP tools know nothing of push.
* `streams.rb` — the Turbo Stream names (`user:<id>:org:<org_id>:badge|notifications`).
  Publishers and subscribers build the name ONLY here; until
  29 September 2026, a name without an organisation caused org B's inbox count to appear on an open page of org A.
  **A third name without an organisation** (since S2a): `all_inboxes(user)`, only for the
  combined inbox. It carries only a stamp, never a count, a title or an organisation;
  no organisation page subscribes to it (`spec/requests/all_inboxes_live_spec.rb`).
* `unread_split.rb`: **the two unread numbers of an organisation's navigation** (since 2026-12-04):
  `notifications` at "Mitteilungen" and `messages` at "Nachrichten" (one per conversation with
  something unread, never one per post). Where conversations are on in the organisation
  (`Inbox::ListedElsewhere.in?`), `Notification.inbox_unread` is cut in two (`.notifications_unread`,
  `.messages_unread`); where they are off, everything is a notification and messages are 0. The sum
  is always `inbox_unread`, which the organisation switcher, the level rows above the organisations
  and the cockpit keep counting. The ONE place that decides which number stands where: a page reads it through
  `ApplicationController#sidebar_unread` (sidebar, hidden count frame, phone bar, "Mehr" page), and
  every writer of the count frames (`notifications/_unread_count_streams`: `nav_notifications_count`,
  `nav_messages_count`, `notification_count_data`) hands both numbers from it
  (`sidebar_unread.stream_locals`, the broadcast and the fanout the value itself), counted after its
  own write, never worked out at the call site. The markup of both rows is
  `UnreadCountsHelper`. Guards: `unread_split_spec.rb`, `broadcast_unread_counts_spec.rb`,
  `spec/requests/organisations/sidebar_unread_counts_spec.rb`.
* **A row about a conversation leaves the lists of the notifications where conversations are on**
  (since 2026-12-04). One owner says which rows those are: `Inbox::ListedElsewhere`
  (`app/services/inbox/listed_elsewhere.rb`: `TYPES`, `organisation_ids`, `in?`, `without`,
  `condition`, `row?`). It decides where a row is LISTED, never who reads it. Who asks it:
  * the seam of both lists, `Inbox::MasterListPresenter.narrow(..., listed_elsewhere_in:)` (required:
    rows, period headings, counts, bundles and search follow it), also for the lane's open row;
  * `InboxQuery.reading`: it yields the ids as a third value and counts twice per organisation from
    ONE grouped query, `unread` (everything: the level rows) and `unread_listed` (the pill and the
    select of `/inbox`); `InboxQuery.stamp` leaves such rows out, for the page and the job alike;
  * an organisation's inbox outside the seam: the "Ungelesen" pill (`notifications` of `UnreadSplit`),
    `stats`, and mark all read / archive all WITHOUT ids and mark group read (a selection names its rows);
  * `BroadcastService#broadcast_creation`: no "new notifications" banner for such a row, both counts still;
  * the briefing tile and the overview's two notification widgets.

  Unchanged on purpose: `Notification.readable`, `.inbox_unread`, `User#unread_notifications_count`,
  the token inbox (`InboxQuery.call`, `.relation`, the serializer). The address of such a row
  (`open`, `show`) and a lane address that names it lead to the list of the conversations
  (`InboxLane#messages_door`, map of `app/controllers/concerns`); the frame of a lane answers the
  missing lane. A list draws such a row only where conversations are off, by its event: nothing
  names a row by its conversation (`Conversations::RowFacts` is gone since 2026-12-04).
  Guards: `spec/services/inbox/listed_elsewhere_spec.rb`, `spec/requests/inbox_without_conversation_rows_spec.rb`,
  `inbox_query_listed_elsewhere_spec.rb`, `spec/components/notification_surfaces_without_conversation_rows_spec.rb`.
* `unread_signals.rb` + `app/jobs/notifications/unread_signals_job.rb` — the dot on the
  organisation switcher: unread notifications in the OTHER organisations, counted by
  the same rule as the inbox (`Notification.inbox_unread`, also used by
  `User#unread_notifications_count`). Until 29 September 2026, only mentions and
  assignments counted, and the menu showed a smaller number than the inbox after switching
  (desktop, deliberately not mobile). Live updates send a separate version for each organisation on its
  badge stream. Triggered by the callbacks in `notification.rb` (`after_save` records the change,
  `after_commit` triggers delivery so that a second save in the same transaction cannot
  swallow anything) and by `Notification.bulk_transition!`. The job runs serially per user
  (`limits_concurrency`); otherwise, an older run overwrites the newer state. Matches
  beyond `NavigationHelper::ORG_MENU_LIMIT` count towards “All organisations”.
* `inbox_query.rb`: the inbox accessed through an access token (API and MCP), across multiple
  organisations in one query. It asks `Notification.readable` which rows count
  for each organisation, like every other counting location (via `accessible_for`). `meta.by_organisation`
  (since 2 October 2026) breaks down `unread_total` by organisation, including zeros, ordered by name;
  with a token for all organisations, these are the cockpit tiles. `organisation_id`
  (since 7 October 2026) and `project_id` narrow both the list and all counts; an inaccessible
  target raises `NotReachable` with the same response as a nonexistent one. Since API 1.17 a
  client also narrows by `organisation_ids[]`, `kinds[]` and `q` (the keyword `search:` here),
  on `.call` and `#page` only, never on `.reading`, `.stamp` or `.row` of the web. The narrowing
  comes after the rights (`within_reach`), so a search never finds a row the person may not
  see, and the counts follow it: `unread_total` and `by_organisation` ignore `status` and the
  cursors, as before. A wrong value raises `InvalidArgument` (400 `invalid_input`).
  Since API 1.18 `listed_elsewhere: 'exclude'` (REST only, `.call`; capability
  `notifications.listed_elsewhere`) leaves out the rows `Inbox::ListedElsewhere` lists in
  another place, in `#base`, so the rows, `total`, `unread_total` and `by_organisation` agree.
  Absent, blank and `include` answer as before; MCP never passes it. ⚠️ `mark_all_as_read`
  does not know it and still reads the rows about a conversation.
  Since API 1.22 `bundle: 'subject'` (REST only, `.call`; capability `notifications.bundles`)
  answers one row per subject with `Page#bundles` (`total`, `unread`, `arrived_at` per row of
  the page, counted over every listed row of the page's subjects in two grouped queries),
  `total` counts bundles, and the unread numbers keep counting notifications. A bundle is
  made of what `#relation` lets through; `since` and `arrived_since` are refused with it
  (they cut rows, not bundles). `.bundled?` reads the value for the list and for the row
  actions. MCP never passes it. Since API 1.23 `Page#bundles` also counts `unread_loud` (the
  unread rows that are not quiet, `Notifications::RowLine.quiet_condition`) in the same query
  as `unread` (`SubjectBundle.sizes_where`); the serializer turns it into `bundle.quiet`.
* `serializer.rb` (`Notifications::Serializer`): the JSON rows of the token inbox (REST and the
  MCP tool `list_notifications`), entry `.rows`. Since API 1.23 (capability
  `notifications.lines`) every row carries `line` (`text`, `detail`, `quiet`), worded by
  `Notifications::RowLine` (`app/presenters/notifications/row_line.rb`, the ONE owner of the
  quiet actions and of the bundle rule `.bundle_quiet?`). The person an assignment named stands
  in the activity, not in the payload: `.rows` reads them once per page (two queries), never per
  row, and a row names only an activity of its own organisation. Guard:
  `spec/requests/api/v1/notification_lines_spec.rb` (with the counter-test of a read per row).
* `subject_bundle.rb` (`Notifications::SubjectBundle`): the ONE owner of "one ticket is one
  inbox row". List side: `.listed(rows)` (one representative per `notifiable`, the row whose
  event happened last, ordered by the bundle's newest arrival `bundle_arrived_at`, then the
  id), `.sizes(rows)` and `.sizes_where(rows, condition)`; asked by `Inbox::MasterListPresenter` (web) and by `InboxQuery`
  (token, `bundle: 'subject'`), so the two lists cannot drift. Write side: `.visible` and
  `.lock` (the whole bundle in ONE statement in id order), for the web's two inbox actors and
  for `Actors::ChangeNotificationRowState` with `bundle: true`.
* `kinds.rb` (`Notifications::Kinds`): the ONE owner of "which rows are of kind X" for
  `kinds[]` (mention, assignment with unassign, comment, status, meeting). The meeting rule
  reads `Inbox::RowKind::PROJECT_OBJECTS` (a project event naming a meeting first), as SQL over
  the row's columns. No kind for a conversation.
* The single row actions of the token inbox (REST read, unread, archive and the MCP tool
  `mark_notification_read`) write through `Actors::ChangeNotificationRowState`
  (`app/services/actors/`): it locks the row through the authorized InboxQuery relation and
  decides on it as it is then. Unread changes only a read row, an archived row stays archived
  (the web's row menu brings it back, the token inbox does not), and an archived row is not
  archived again. With `bundle: true` (REST `bundle=subject`, API 1.22) the row stands for its
  subject: the whole bundle is locked through `SubjectBundle.lock` on that same relation, read
  and archive take the other members along in bulk, unread still flips only the named row, and
  its result answers `bundle` (`total`, `unread`, `unread_before`). The MCP tool never passes it.
  The web's own single-row reads lock the row with `with_lock`. Guards:
  `spec/services/actors/change_notification_row_state_concurrency_spec.rb`,
  `spec/requests/notification_read_under_lock_spec.rb`.
* The search of the token inbox (`q`) matches the organisation name and a ticket's title as a
  part of a word, a ticket number only whole (`NUMBER_SEARCH`), and no other title. Its 400
  texts and those of `organisation_ids[]` and `kinds[]` come from
  `services.notifications.inbox_query.*` in the token owner's language; the older refusals of
  the class stay English.
* **Order and date range of the web app's notification lists** (since 24 November 2026): Every list orders
  through `Notification.recent` (`last_event_at DESC, id DESC`) and narrows the date range through
  `Notification.active_in_period` (the day of the latest arrival in the reader's time zone). The
  time displayed on a row is `Notification#happened_at`, not the order's column. No web app reader writes
  `order(created_at: …)` or `order(last_event_at: …)` by hand. Two readers order otherwise, each with
  its reason in its comment: the bundled view (`Notifications::SubjectBundle.listed`, for
  `Inbox::MasterListPresenter` and for the token inbox with `bundle=subject`), where
  `representatives` picks the row whose event happened last (`DISTINCT ON` needs its own `ORDER BY`)
  and `.listed` orders the bundles by their newest arrival (`bundle_arrived_at`, then the
  id: the rule of `recent` for a bundle, so a change to `recent` is made there as well); and the lane's
  "what was new" block (`Notification.by_happened_at`: it prints when each event happened, newest on
  top). The token inbox writes the same order in
  `InboxQuery#relation` itself when a client asks with `arrived_since` (API 1.16); without it, it keeps
  the order and the `since` of API 1.15, by `Notification#happened_at` (`Notification.by_happened_at`),
  and its field `last_event_at` is that time (`Notifications::Serializer` says which column each field
  reads). `NeoNotificationCardComponent` (the broadcast partial) printed `created_at` until
  30 November 2026 and prints `happened_at` since: a row that an event folds into or brings back (`RowEvents.reopen!`, the one
  row of a conversation) keeps its `created_at`, and the card of a new message said "3 days ago".
  Consequences: A row that receives an event (`GroupKeyBuilder` through `RowEvents.fold!`) keeps its
  `created_at` and moves up; a row written late stands on top, in the web inbox as in REST and MCP
  with `arrived_since` (`RowEvents` header), but not one that is read the moment it is written (a
  reaction recorded before the delivery): it stands at its event (`RowEvents.acknowledged_on_arrival!`).
  `Posts::MarkRead` matches a row by its span only when it carries no
  `post_ids` (its comment says why). The lookups in fanout
  (`group_key_builder.rb`, `fanout_service.rb`, `score_calculator.rb`) deliberately continue to use
  `created_at`.
* **The inbox above the organisations** (“All notifications”, `GET /inbox`, `AllInboxesController`,
  since 13 November 2026): the same list as an organisation's inbox, with the person's reach
  (`PersonalAccessToken::Reach.for_person`). It reads through `InboxQuery.reading`, filters
  and paginates with `Inbox::MasterListPresenter`, and renders with the partials from
  `organisations/notifications/` (one switch: `InboxHelper#inbox_above_organisations?`; since
  S3, a statement by the controller about the page, `page_above_organisations?`, rather than
  `current_organisation.nil?`; a fragment delivered into this page by an organisation controller
  reads it from the referrer; see `app/controllers/concerns/CLAUDE.md`). Both pages
  share the `_inbox_page` wrapper.
  ⚠️ The page has no tenant: everything a row displays is loaded inside the `reading`
  block (`presenter.load!`); lazily loading an association later raises `NoTenantSet`. It never sets
  the session's organisation; the filter is therefore called `org`, not `organisation_id`
  (which `ApplicationController#load_tenant_from_session` uses to read the tenant).
  **The lane above the organisations (S3, 14 November 2026):** a ticket row opens the organisation's entire lane
  on this page. `GET /inbox?...&notification=<id>` with `Turbo-Frame: ticket_pane` responds
  with only the lane: `Notifications::Selection` finds the organisation (each organisation under
  its own tenant); rendering runs in `ActsAsTenant.with_tenant` for that organisation, with it as
  the request's current organisation. The lane context belongs to the `InboxLane` concern
  (`app/controllers/concerns/inbox_lane.rb`), included by both inbox controllers; every
  rejection above the organisations (another person's row, hidden row, email row, organisation the person has left, no ticket) produces
  the same `pane_missing`. A full-page request renders the lane open and loads it in a separate
  request. Writes go to the organisation's routes; the session stays unchanged because it only
  follows pages (`full_page_request?`). The lane's header and 5-second timer use the row actions of
  `/inbox` (the response targets `#inbox_pane_status_pills` with the Notification ID, regardless
  of the referrer; delayed responses therefore cannot affect another lane;
  `quiet:` without a toast). The lane never removes tenant scoping and does not read through the token inbox. Guard:
  `spec/requests/all_inboxes_lane_spec.rb`.
  **What a row opens (S4a, 14 November 2026):** no longer “is it a ticket”, but
  `Inbox::LaneKind.for(notification)` (`app/services/inbox/lane_kind.rb`), the SINGLE owner of
  this question for both inboxes: loader (`InboxLane`), row (`NeoInboxMasterItemComponent`), page above the organisations
  (`render_lane`, `open_lane_head`) and row-action responses. The EVENT determines the
  kind, not the type: a notification belongs to a ticket or a PROJECT, and for a project the
  subject is `Activities::ProjectTarget.call(activity)` (the activity from
  `payload['activity_id']`). ⚠️ There is no notification attached to a note: no row ever satisfies `notifiable.is_a?(Note)`.
  **A row about a conversation (since 2026-12-01, while conversations are on in the row's organisation:
  `Conversations.enabled_in?`, the instance switch or the organisation's own)** is a `:frame` kind
  WITHOUT a project, known by its TYPE (`LaneKind::TYPED`, keyed by
  `Notification::CONVERSATION_TYPE`): `for` never reads `notification.notifiable` for it, and the
  loader hands the conversation over after finding it through `policy_scope(Conversation)`
  (`#resolve!`). `project` is nil, the head names the organisation, `full_path`/`frame_path` are the
  organisation's conversation routes (`Inbox::ObjectFrame::PROJECTLESS_ROUTES`), and the lane
  draws no 5-second timer (the conversation books its own read). Switched off there, `for` answers
  nil as before; the lists preload the row's organisation, so asking it reads nothing per row.
  ⚠️ Since 2026-12-04 no lane opens that kind: where it exists the row is listed among the
  conversations, the loader answers `:missing` first and a page is led to the list. The kind is
  still asked for the head that a row action, the row redraw of an organisation's inbox
  (`NotificationsController#row`) or the redraw of `/inbox` draws for a tab that was open
  before, until the kinds of the lane are tidied up. The
  kind icon of every row is `Inbox::RowKind` (by type, and for one project event by the payload's
  object), never by loading the subject, drawn while the person who looks has conversations in one of
  their organisations (`kind_icons:`, `InboxHelper#inbox_conversations_for_viewer?`).
  Three answers: `:inline` (the ticket, rendered by the inbox as before),
  `:frame` (a subject with its own display, currently notes and documents (S4b): the lane holds
  `turbo-frame#ticket_display_frame` with the subject's frame URL as `src`, rendered
  by its own controller under its own policy; the inbox renders and copies none of that),
  `:card` (an event without a display: new member, permissions, deleted meeting; or the subject
  has been deleted or the activity removed by retention: a “no longer exists” card, never an empty
  frame). `nil` for a subject without an entry (person, time group, repository, old row attached to
  a note): the row leaves the page as before. The registry (`REGISTRY`, class →
  entry) is closed and fail-closed, never `constantize`. A new kind = one row there plus
  its audit (what the display requests and returns when embedded in another page).
  ⚠️ Known from the document audit, also on the activity page: “New version” and
  “Delete document” respond with a stream for `knowledge_display_frame`, which exists only on the
  knowledge page. In the lane, the form stays open or the deleted document remains visible until
  the row is reopened (then: the new version is visible or the “no longer exists” card appears).
  Same category: “Set as current” (stream for `knowledge_display_frame`) and “Delete
  version” (redirect to the display without `frame=content`).
  Fixed because it was wrong only in the `/inbox` lane: a version's “Text version” is a file
  and no longer changes the session's organisation (`DocumentsController#serves_pages?`).
  A version's preview adds `preview=` to the inbox URL and removes it again.
  The lane restores it on back/forward navigation and reload: through the
  authorized notification, then only through its document's versions (`InboxLane#inbox_lane_frame_path`).
  Missing versions or versions belonging to another document fall back to the document view. Version rows use
  `lane-link` and `_self` to determine their enclosing frame on click, including after a broadcast.
  `Inbox::ObjectFrame` builds the frame URL, also for a project's activity page.
  Permissions remain with the existing rules: the row through the notifications' policy scope (the event's
  area), the subject through `authorize target, :show?` in the loader; its controller checks
  again when loading the frame. Above the organisations, every rejection produces the same `pane_missing`.
  **Nothing is loaded per row:** `for` reads only the notification; the subject's title and name
  come from the payload (`Inbox::ActivityLine#object_title`, `#object_name`). The lane reads
  the activity and subject only under the row's tenant. A row for ONE event with a
  title in the payload shows that title; a bundle shows the project name. The lane redraws the open
  row with the same bundle size (`Inbox::MasterListPresenter.bundle_size`). “What was new”
  reads the unread notifications for the selected row's subject (ticket or project), still
  through the policy scope: an event in an area the person cannot read is not a
  row there. The lane header is ONE partial (`organisations/notifications/_pane`) around the
  kind's content. Guards: `spec/services/inbox/lane_kind_spec.rb` (also: every project event
  has an answer), `spec/requests/inbox_lane_kinds_spec.rb`, `all_inboxes_lane_spec.rb`.
  **Live (S2a):** after the switcher's dots, `UnreadSignals.call` sends
  a signal on `Streams.all_inboxes`: only `InboxQuery.stamp` (HMAC over ordered
  fingerprints of every in-app row within reach, including state and modification time).
  A maximum per state misses older writes that commit later.
  The page renders the same stamp
  with its list; if the signal differs, it fetches the counts (`GET /inbox` as turbo_stream,
  `part=counts`) and shows the banner. The list changes only when the banner is activated
  (`all_inboxes_live_controller`). `load_list` reads the stamp, counts and rows in a
  repeatable-read transaction; the request specs therefore use `:real_transactions`.
  The model trigger is broader than “unread
  yes/no”: every new row, every transition between unread, read and archived, a new
  event in a group (`last_event_at`), every deletion. **Row actions** (read, unread, archive, restore) have
  their own URLs (`PATCH /inbox/:id/...`) because every URL under `/org/:id` changes the session's
  organisation. `InboxQuery.row` finds the row (owned by the person, within reach, visible,
  otherwise 404); the policy and write run under the ROW's tenant. Writes go through
  `Actors::ChangeNotificationState`, the same actor as in an organisation's inbox: it
  includes the other notifications for the same subject (one ticket = one row), except for
  “unread”. The list state travels in the action URL, not in the referrer.
  **Bulk actions (S2b):** the organisation inbox's toolbar, on its own URLs
  (`PATCH /inbox/selection/{mark_read,archive}`, in `routes.rb` BEFORE the row's `:id` scope).
  Selection only: without IDs, 422; the page has no “all” option. Exceeding
  `AllInboxesController::MAX_SELECTION` (500) also returns 422. `selection.rb`
  (`Notifications::Selection`) finds the rows WITHOUT `without_tenant`: for each of the person's active organisations,
  it uses the notifications' policy scope under `with_tenant` (anything that is not an owned, visible
  in-app row there is silently skipped; the rest of the selection is changed). The entire bulk-action
  path, from lookup to write, therefore stays within tenant scoping; reading the LIST
  (`InboxQuery.reading`, `.stamp`, `.row`) still removes that scoping. The
  policy is checked under the tenant of every affected organisation. Writes go through
  `Actors::ChangeNotificationStates`, the same actor as the toolbar's IDs path within an
  organisation: one transaction across all organisations, ordered by their IDs, each
  under `with_tenant`; “read” changes only unread rows, “archive” only rows not already archived,
  so a repeated request changes nothing. **What a row includes and how locking works
  is defined once** in `subject_bundle.rb` (`Notifications::SubjectBundle`: visible
  in-app notifications for the same subject, ONE locking statement in ID order), for both the
  row actor and the bulk actor, and for the token inbox's row actor with `bundle: true`. The response reports the number of ROWS found (a ticket
  counts once) in the page's flash (`#flash`). The browser asks for confirmation before an action across multiple
  organisations (`inbox_bulk_select_controller`); the server does not require it.
  ⚠️ The path WITHOUT IDs within an organisation (entire inbox) and
  `Api::V1::NotificationsController#mark_all_as_read` still write directly through
  `bulk_transition!`, without bundling and without locking.
  Guards: `spec/requests/all_inboxes_spec.rb`, `spec/requests/all_inboxes_row_actions_spec.rb`,
  `spec/requests/all_inboxes_bulk_actions_spec.rb`,
  `spec/services/actors/change_notification_states_spec.rb` (also `_concurrency_spec.rb`),
  `spec/services/notifications/selection_spec.rb`,
  `spec/requests/all_inboxes_live_spec.rb`, `spec/services/notifications/inbox_query_stamp_spec.rb`,
  `spec/system/all_inboxes_spec.rb`.
* **One counting rule for “unread in organisation X”** (since 2 October 2026): cockpit tile,
  badge, mobile navigation, organisation switcher, inbox list and token inbox
  count through `Notification.inbox_unread` / `Notification.readable` (active projects the
  person can read, plus rows without a project). The sidebar and the phone bar show that number cut
  into notifications and messages (`unread_split.rb`). **Per area since 7 October 2026:** a notification
  for a ticket, note or document counts only while the person may read that
  area (`Notification::AREA_BY_NOTIFIABLE_TYPE`, a mapping also used by
  fanout, `gated_area_for`). **Since 8 October 2026, also notifications ABOUT THE PROJECT** (moved
  ticket, bulk change, new note, new meeting, new member): they count in their EVENT's area,
  `payload['action']` through `Activities::AreaRegistry`
  (`Notification.area_for(notifiable, action:)`, `.project_actions_by_area`). Project announcements
  (`project.updated`, etc.) apply to every area; an event without a rule applies to no one.
  Previously, a project notification applied to the entire project, and every member (automatically
  subscribed on joining) could read the titles and numbers of moved tickets through the token inbox.
  Everything else is checked against the whole project. **A row about a conversation** (since 30 November 2026)
  passes none of these terms: it is read by whoever reads the conversation (`Conversation.visible_to`, a
  participant row and an active membership) and by nobody else, also not through a token limited to some
  projects; guard `conversation_row_access_spec.rb` asks every reader, person by person.
  ⚠️ Every other row WITHOUT a project counts as a system notification and
  always passes: this is why `ProjectDeletionJob` deletes notifications for a deleted project
  (since 8 October 2026; previously, it only cleared `project_id`, making hidden content reappear), and
  the `notifications:purge_project_leftovers` backfill cleans up old leftovers. Exception: an
  email row with a mail log remains without a project because a later bounce or
  spam complaint can find the person only through it (`EmailWebhookProcessorJob`,
  `EmailLog#check_and_disable_notifications`). It is invisible because EVERY inbox reader
  filters on `channel_in_app`: a new reader without this filter would display it. Guards: `area_rights_spec.rb`,
  `fanout_service_area_gate_spec.rb`, `project_event_area_spec.rb`,
  `spec/requests/api/project_event_notifications_spec.rb`. **Who receives a project event**
  (since 31 October 2026; previously only subscribers, because of a nonexistent area):
  everyone who can read the event's area, including account admins and roles with
  access to all projects, plus subscribers; project announcements reach everyone with
  any permission in the project (`Project#users_with_any_access`). The lookup has no
  `rescue`: if it fails, the event fails. This applies to every run:
  `OutboxEvent#process!` rolls back a failed run completely and then reschedules it, so the retry
  starts from scratch (guard: `spec/models/outbox_event_failed_run_spec.rb`).
  Users can disable each event type in their settings; a subscription in
  `mute` mode stays silent. ⚠️ For these recipients, this is inbox-only: an email goes out immediately
  at a score of 80 or higher, and no project event reaches that score without a subscription. To ensure this,
  `project.created` is a `project_announcement`, not a `system_message` (base score 80). A new event
  belongs in the table in `fanout_service_project_event_recipients_spec.rb`. **Every reader** (list, count,
  badge, dot) goes through `inbox_unread` / `accessible_for` / `policy_scope`, never through
  bare `user.notifications` or `Notification.where`: enforced by
  `spec/architecture/notification_read_guard_spec.rb` (exception list with counts per file,
  may only shrink). Until 7 October 2026, eight locations bypassed the rule. Before then there were four rules: the tile
  excluded archived projects, the badge and token inbox did not, and navigation and the dropdown did not check
  at all. Guard: `spec/services/notifications/unread_count_parity_spec.rb`. Every new
  counting location belongs there as an example. The set of projects is resolved **once per request**,
  per area (`Current.notification_source_projects`); a spec that changes access midway through an
  example and counts again simulates the second request with `Current.reset`.
* `update_preferences_service.rb`, `index_outcome_notifier.rb`
* `conversation_notifier.rb` — writes its rows itself, like `index_outcome_notifier.rb` (no activity,
  no outbox event, no fanout): one in-app row per recipient and conversation, inside the post's
  transaction and under the conversation lock; hands back the created and reopened rows, which the
  actor broadcasts after the commit (`broadcast_creation` only), and apart from them the rows a post
  folded into (`Outcome#folded`): the web was told of those already, the push hears of every message
  (`PushAnnounce`). A fold hands in the post's time, never
  before the time the row already shows (`#leading_time`): the newest post of a conversation, by its
  position, leads the row whatever its clock says.
* **A row whose subject is the organisation** (since 2026-12-09): the request to hand over the
  conversations, written by `Actors::RequestConversationHandover` itself (no activity, no outbox, no
  fanout, no mail): `system_message`, `notifiable` the organisation, no project, payload
  `{ 'action' => 'conversation_handover_requested' }`, at most one per admin, member and day by the
  fingerprint (the actor asks nothing of its own and writes inside a savepoint: a save the uniqueness
  validation refuses with `:taken` counts as done, the index's `RecordNotUnique` is rescued, any other
  invalid row raises `RecordInvalid`). Its one owner is `Conversations::HandoverRequest`
  (`.row?`, `.on?`): its words (`Inbox::ActivityLine#label`), both target helpers. Every surface that
  reads `notifiable` draws it without raising (the title is the organisation's name); the cockpit and
  the presenter still call it "Systemnachricht". Guard:
  `spec/services/notifications/handover_request_row_spec.rb` (every surface). A new surface joins it.
* **The project a row is labelled with** is `Notification#label_project`: the row's own project, the
  one `.readable` measured, never `notifiable.project`, and nil for a conversation (its project is a
  label a participant may have no right on). The card, the list item, the inbox row, the overview
  line, the mail head and `Notifications::Serializer` ask it.

Important:
1. Event types/mappings live in `app/models/concerns/notifications/constants.rb` — always
   use fully qualified references in jobs/services (`Notifications::Constants::…`, thread safety).
2. Email delivery follows downstream: `EmailDeliveryJob` → `notification_mailer.rb` → `email_log`.
   Every OTHER mailer (invitations, Devise, data export, founder request) is logged by the
   delivery callback in `config/initializers/email_log.rb` through `EmailLogs::RecordDelivery`
   (since 2026-12-04): a row with `source` instead of a notification, never a body.
3. User preference checks go through the User facades (`app/models/user/notification_settings.rb`,
   via `delegate` in `user.rb`) — hot path; do not change signatures without checking fanout.
4. Testing pitfall: `after_create_commit` fanout fires unreliably in request specs —
   test fanout behavior directly through the service, not indirectly through the callback.
5. **Bulk state changes only through `Notification.bulk_transition!`**, never through a
   bare `update_all(state: …)`: `update_all` skips `after_commit`, leaving the dot on
   the organisation switcher incorrect until reload. Guard:
   `spec/models/notification_bulk_transition_guard_spec.rb`.
6. **Only `RowEvents` (`fold!`, `reopen!`, `read_up_to!`) writes the event fields of an existing row.** A new writer
   calls it instead of setting `group_count`, `first_event_at`, `last_event_at` or `happened_at`
   itself; the rule for the span (only widen it, since #274) is defined there once. The one exception:
   `read_up_to!` narrows a conversation row to the posts its reader was not shown. On creation, the
   fields are set by `create_new_group` (which asks `RowEvents.arrival` for `last_event_at`, as a new
   writer of a row with an event does) and `Notification#set_timestamps`. Guard:
   `spec/architecture/notification_row_events_guard_spec.rb` (reads `app/` and `lib/` with Prism; its
   header describes what it cannot see). The row lock is verified by `row_events_concurrency_spec.rb`,
   the group lock by `group_lock_concurrency_spec.rb` (both on two connections).
