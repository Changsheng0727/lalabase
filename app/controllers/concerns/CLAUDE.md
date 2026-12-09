# Map: app/controllers/concerns (as of 2026-12-09)

> For the ticket **domain** (attribute system, Kanban, actors, pitfalls), also consult
> `docs/architektur/tickets_lesepfad.md`. This map describes only the **stack**.

This directory contains the **ObjectListController stack**, which drives list features (especially tickets).
Reading order for understanding a list page:

1. `object_list_controller.rb` (~470 LOC) — defines its own default `index`/`show`, transitively includes
   `Sortable`, `Pageable`, `Searchable`, `AdHocFilterable` via
   `included do`, and registers 5 before_actions (`set_project`, `set_objects`, `set_object`,
   `authorize_project_access`, `set_smart_folders`) that are NOT visible in the including
   controller. Since 8 September 2026, `filtered_objects` (folder, then ad hoc, search,
   sorting) is the SINGLE owner of the filtered list: `index` paginates it, and
   bulk editing (`doc/ticket_bulk_edit_plan.md`, S0) resolves “all matches” from it. Kanban,
   `show` and page calculation still reproduce the pipeline manually (finding in the
   reading guide, separate workstream).
2. **The including controller may override `index`/`show` — TicketsController does.**
   Always read BOTH versions (concern default + controller override) to get an accurate picture.
3. Frame IDs and partial paths are built through string interpolation (`results_partial_path`,
   `object_show_partial`, `results_frame_id` — including the hardcoded ticket special case
   `tickets_list_frame`). Do NOT search for frames/partials by literal grep — evaluate these methods.
4. `sortable.rb` (~390 LOC) — whitelist sorting DSL (`setup_sortable`, `add_sortable_columns`),
   ORDER BY via `Arel.sql`, hardcoded DISTINCT-JOIN special cases per table.
5. `ad_hoc_filterable.rb` — reads `filter[]`, `filter_op[]`, `filter_drop[]`. Since the
   filter-bar redesign (S3a, `doc/filterleiste_s1_s4_plan.md`), the rule is: if the URL contains a
   resolvable saved view AND changes to it (`edited_saved_view?`), the
   list applies the EFFECTIVE set (`list_filter_params`) instead of folder query ∩ URL. The same
   rule lives on the client in `lib/filter_bar/change_set.js`; anyone changing one side must change
   both. Folder-query callers check `edited_saved_view?` (`apply_smart_folder_filter`,
   `TicketsController#find_objects`, `KnowledgeController#index` via `apply_folder_query`).
6. `ticket_list_columns.rb` (7 September 2026, `doc/spaltenwahl_plan.md` S1): ONE method,
   `ticket_list_columns(project)`, for every stream that rerenders a ticket row or the list outside
   `index` (Tickets + Posts). Calls `Tickets::ResolveColumns` (URL `cols[]` takes precedence over
   folder, then base view). Previously, the two controllers calculated this manually in six places.
   Since 8 September 2026, also `ticket_list_selectable?` (helper_method, memoized per request): whether the
   row has a selection checkbox (`doc/ticket_bulk_edit_plan.md`, slice 1).
   Since 29 September 2026, also the row stream itself: `ticket_list_row_streams(ticket, selected_ticket:)`
   (desktop and mobile row, each with its own partial). Anyone streaming a ticket row uses this
   method. Since 30 September 2026, also `Tickets::RelationsController` (“Waiting” column, card and
   mobile row of the OPEN ticket after adding/removing a relation). No one streams the row of
   ANOTHER ticket there, including a waiting ticket's row when its
   blocker is completed (`doc/ticket_relations_plan.md` §4, `ticket_waiting_visibility_spec.rb`).
   It appends `ticket_list_parent_streams` (only on quick-add and deletion): for each
   column in `ViewConfiguration::CHILDREN_COLUMN_KEYS` (currently `subtask_count`), ONLY the cell and
   entry below the parent ticket's title (also the old parent's on a move), never its entire row.
   A full row needs information only `index` knows (the active folder's columns, which no form
   submits; unread notifications), and lost both. This is why “no value” for the
   entry below the title is called `:empty` (CSS); `hidden` means only “not pinned”.
7. The rest: `pageable.rb` (without a gem since 18 November 2026: `#paginate` passes page and page size to
   `Pagination::Page.of`; map in `app/services/CLAUDE.md`; a new application list
   paginates through this, never through its own calculation), `searchable.rb`,
   `viewport_switchable.rb` (mobile/desktop switching), `project_controller.rb`
   (project-scoping base, used by MeetingsController, for example), `ai_feature_gate.rb`
   (`ensure_ai_enabled`, org level; extracted from `project_controller.rb` in S3a T2
   so the projectless Assistant controllers can use the same gate),
   `meeting_in_project.rb` (24 October 2026: `with_meeting_in_project { ... }`, the controller-level lock
   for a meeting write path; section on `Meeting#lock_in_project!` in the
   root `CLAUDE.md`; the guard checks every write action of the meeting controllers),
   `organisations/management_return.rb` (11 November 2026, in `Organisations::BaseController`):
   on entering management, remembers the app page the person came from for “‹ Back”
   in the management sidebar. ⚠️ A `before_action` must never call `helpers` here: the proxy
   is memoized and would retain the instance variables from that moment (before the subclass's `@project`
   and others); `NavigationHelper.section_key_for` answers the section question.
   `account_return.rb` (15 November 2026, in `ApplicationController`): the same for the account area,
   “Back” on an account page (`NavigationHelper#account_return_path`). It remembers the first account page's Referer;
   another account page retains it, entry from elsewhere replaces it, and
   without a valid Referer it falls back to `user_home_path`. `NavigationHelper::ACCOUNT_PAGES` identifies
   account pages (module function `account_page?`, no `helpers`).
   Both share `return_path.rb` (`ReturnPath`): same host, a path only, never a path starting
   with `//`, the single size limit `MAX_RETURN_PATH_BYTES` for the session cookie.
   A third return-path implementation must include `ReturnPath` instead of copying the checks.

Alongside these are **patches to Rails' own controllers**, attached through a `to_prepare`
initializer rather than an `include` in an application controller: `direct_uploads_guard.rb` →
`ActiveStorage::DirectUploadsController` (initializer `config/initializers/direct_uploads_guard.rb`,
pattern: `active_storage_tenant_patch.rb`), and since 2026-12-06 `media_refusal_response.rb` →
`ActiveStorage::Representations::BaseController` (initializer
`config/initializers/active_storage_media_limits.rb`): both representation routes answer an image
that is not decoded (`MediaLimits::Refused`) with a redirect to a placeholder picture; root
`CLAUDE.md`, "An image is measured before it is decoded". These controllers inherit from `ActionController::Base`,
not `ApplicationController`; none of the application's `before_action` callbacks apply there, so every rule must
be added explicitly.

Current state (deliberately documented): The five master-detail features use five different
foundations — Tickets = this stack, Knowledge = `Pageable`+`AdHocFilterable`+
`ViewportSwitchable`+`ProjectController` with `KnowledgeSearchQuery` (UNION over
`Knowledge::TypeRegistry`, no `ObjectListController`), TimeSessions = `Sortable`+`Pageable`
directly, Notifications = bespoke + `MasterListPresenter`, Meetings =
`ProjectController`+`ViewportSwitchable`+`meeting_list.rb`.
`meeting_list.rb` (17 October 2026) is the SINGLE owner of the meeting list: project page
(`meeting_list_project` = `@project`) and “All meetings” (`nil`). Since PR 3, the
overview also opens the meeting in the lane; details and write paths remain nested under the project
(`MeetingsController`), and the lane carries `list_context=organisation`
(`Meetings::ListState`, one allowed value, only compared). It is carried in two ways: the
server writes it into links and forms rendered for a request WITH context
(`meeting_lane_state`), and `layout-toggle` appends it to every lane request on click and submit
(`laneContext`, from `meeting_list_page_data`). The second catches anything rendered without context:
broadcasts, section updates, controller replacements. `meeting_organisation_list?`
is the SINGLE question “which list?” for streams, redirects and return paths (the former
`context=overview_modal` has been incorporated into it). Since PR 4, the overview's “+” also opens in
the lane: `?new=meeting` at its own URL returns a project picker
(`meetings_overview/_new_meeting_lane`); below it, a separate frame loads the chosen project's
form from `MeetingsController#new`. There is no meeting route without a project. The context selects only the
list; permissions remain those of the project (`set_meeting`, area gate). A
meeting view belongs to its project's list, or to the overview without a project. The filter bar, saving views and column selection
accept `project: nil` as “organisation-wide”; Tickets and Knowledge still pass a project.
`ViewConfiguration.for_list` selects the base column view (without a project, only `meetings`,
route `meetings_view_configuration`, the same controller as the project route).
The people list (`Organisations::PeopleController`, 26 October 2026) is the sixth lane:
`ViewportSwitchable` + `People::Directory`, without a filter bar or column selection, the same
Stimulus controllers (`layout-toggle`, `index-page`, `list-row`, `lane-link`); save and
delete leave the lane (`_top`) and return to the list with `?person_id=`. Two
selection parameters are mutually exclusive: `person_id` (a row) and `member_id` (a member without
their own row, `PeopleController#member`); `user_id` belongs to the form group.
Since 17 November 2026, the page has a fourth lane state: `?edit=<person id>` opens a
row's form on a full-page request (the entry from outside: the pencil on a card
above the organisations; `#edit` without a frame redirects there). Only for a row in the
policy scope that the reader may edit; everything else (read-only user, foreign, hidden or missing
row, malformed ID) shows the list, and the parameter is listed among the unresolved ones
(`people_unresolved_lane_params`), just like an unreadable `person_id`. `person_id` and
`member_id` take precedence over `edit`, and `edit` over `new`. ⚠️ The lane scripts recognize `edit`
only where the URL contains it (`PeopleHelper#people_form_params`): nothing on the page
writes it; it arrives with a request. The exit from a form opened this way
is a page request with the person open (`@form_cancel_url`), so the URL no longer
says “edit”. Guard: `spec/requests/organisations/people_edit_state_spec.rb`.
Since 17 November 2026, people above the organisations (`AllPeopleController`, `GET /people`)
are the eighth lane, with the same Stimulus controllers: `?card=<organisation id>:<entry address>`
(never `organisation_id`) opens a person's card; the lane requests the
page's own URL with its frame's header (`all_people_card`) and receives only the card.
An address identifying no one gets ONE response (404). The row is a table row
(`list-row` on the `<tr>`, checkbox and menu carry `no-click`). ⚠️ In the list column,
the ticket table's rules affect every table (`layout.css`, `.list table`: one row height,
clipped cells); `.all-people-table` overrides them for itself.
The glossary (`Organisations::GlossaryController`, K4a, 4 November 2026) is the seventh lane, built
like the people list (the same Stimulus controllers and `people-*` classes), with `term_id` as
the only selection and the filters `project_id`, `category`, `status` (`LIST_PARAMS`, unknown
values are discarded). Meeting titles only through `policy_scope(Meeting)`, never preloaded. A speaker
has a name only if the reader may see it on the members or people page
(`MembershipPolicy::Scope`, `PersonPolicy::Scope`); otherwise a neutral word appears. Links require
`view_people` and point only to active members (the people page lists only those).
The decision on ONE canonical list architecture is still pending; until then, new
list features must follow the most similar existing feature and explain the choice in the PR.
Since 10 September 2026, Tickets and Knowledge at least share the list-with-lane INTERFACE
(`doc/wissen_als_bahn_plan.md`): `NeoTwoColumnGridComponent` with `lane: true`, the single
opener `list_row` (URL rules in `lib/list_row/address.js`), the `.selected-row` highlight
and the lane header. The underlying list foundation still differs by area.

## Mobile ticket display (PR #807)

`ViewportSwitchable` accepts the explicit `viewport` parameter. Only
`TicketsController#set_viewport_mode` evaluates the `X-Viewport` header.
This must not switch other lists to the wider ticket breakpoint.
The mobile list uses `tickets_list_frame`, and the detail uses `ticket_display_frame`,
as on desktop. `ticket_display_frame_mobile` no longer exists.
Mobile full-list requests retain their page number; the existing
desktop page-1 redirect remains. Ticket and Post streams must handle mobile
list rows as well as table rows.

## Conversations behind their switch: `ConversationsSwitch` (since 30 November 2026, per organisation since 2 December 2026)

* Included by every controller of the conversations. It answers 404 before anything else while
  conversations are off for the organisation in the address (`ConversationsSwitch.shut?`, which asks
  `Conversations.doors_shut?`: `LALABASE_CONVERSATIONS` or the organisation's own switch, the id read
  as ActiveRecord reads it), also for a request sent by hand; the routes ask the same question in a
  constraint, finding the person through `ConversationsSwitch.person_of` (it marks a live load before
  the user is loaded). Only somebody with a membership row in that organisation hears the 404:
  anybody else goes on to the sign-in or the picker, as on any page of an organisation they cannot
  open, the same way whether it is on or off. Only doors
  hang on the switch, never a right: who reads is `Conversation.visible_to` (root `CLAUDE.md`,
  conversation section, "The switch").
* `InboxLane#lane_conversations_on?`: the lane of an organisation's inbox asks that organisation
  (`Conversations.enabled_in?`); `LaneAboveOrganisations` answers it with the person
  (`Conversations.enabled_for?`) for both pages above the organisations that hold a lane. The lane
  parameters are read before the question.
* `LaneAboveOrganisations` (`lane_above_organisations.rb`, since 2026-12-05): what the inbox and the
  conversations above the organisations share (`AllInboxesController`, `AllConversationsController`).
  It includes `InboxLane` and holds the three things that are different without an organisation:
  that question, `conversation_lane_organisation` (the organisation the person reads
  `?conversation=` in: `Conversations::Locate`, then `Conversations.enabled_in?`) and
  `in_lane_organisation` (the tenant, `@current_organisation`, the membership and
  `Current.organisation` for as long as the lane is drawn, put back afterwards; the session keeps
  its organisation). The only file of the two pages that asks the switch
  (`spec/services/conversations_spec.rb`, "is asked by the doors").


## The head of an open conversation: `ConversationHead` (since 2026-12-08)

* Included by `Organisations::ConversationsController` (title, label, mute, archive),
  `Organisations::ConversationParticipantsController` ("+ Person") and
  `Organisations::ConversationSuccessorProposalsController` ("Zustimmen", "Ablehnen" at a
  proposed successor, since 2026-12-09: it answers with the head and the notice, a refusal
  said in the notice, `alone_error`). `conversation_head` builds
  what the head shows (`Head`: the label project the reader may see, whether the label is hidden
  from them, the projects to choose, their own mute and archive). The label is read through
  `Conversations::Label`, the rule `Actors::ChangeConversationHead` decides by as well: a reader
  who may not see the labelled project sees no label and cannot change it (one refusal for every
  project they may not choose); an archived label stays chosen in the form (`Head#label_options`).
* `answered_head_failure?` answers an actor's failure that shows no reason: `:forbidden` (the
  reader left between the lookup and the lock) is the 404, `:internal_error` a 500 without its
  text. Every other failure is a reason shown at the form or the panel, and below the marks of the
  head where no form is drawn for it (mute, archive, a label hidden from the reader meanwhile).
* `answer_head_change` is the one answer to a change from the head: the conversation again
  through `policy_scope(Conversation)`, the head drawn into the opening that sent it
  (`conversation_view`, `ConversationsHelper::OPENING_ANSWERS`), and the header
  `X-Conversation-Changed`, which makes the open list beside the lane ask for its rows
  (`conversation_list_live_controller`). Without a script, a redirect to the conversation.
* `participants_panel_locals(conversation, error:)` is what the participants panel draws (the
  people, the candidates, whether the reader may add and remove). The panel's controller answers
  with it, and `ConversationsController#show` draws the panel with the page when the address asks
  `people=1` (a row of the handover list) and the reader may add somebody (since 2026-12-09).

## What counts as a page: `full_page_request?` (since 14 November 2026)

`ApplicationController#full_page_request?` is the SINGLE answer to “is a page being
opened”: GET or HEAD, requests HTML, no Turbo Stream (`text/vnd.turbo-stream.html` counts
as HTML to Rails, hence the explicit exclusion), no script (`xhr?`), no `Turbo-Frame` header, and
the controller serves pages (`serves_pages?`, true by default). Three consumers:

* `load_tenant_from_session` still sets the tenant from the URL on EVERY request, but writes
  `session[:current_organisation_id]` only for an organisation page with active
  membership. A frame, write, stream, JSON response or file under `/org/B/`
  operates in B while leaving “Back to organisation” and
  help where the person is (the combined inbox's lane, `doc/cross_org_inbox_s3_plan.md` §5.1).
  `OrganisationsController#redirect_to_organisation` and `Users::SessionsController` still write
  the session themselves.
* `Organisations::ManagementReturn#remember_management_return` remembers the return path only for
  a page in the management area.
* `page_above_organisations?` (combined inbox): A page declares its own context. A fragment
  (comment, ticket edit, frame from the `/inbox` lane, answered by an
  organisation controller) retains the context of the page into which it is rendered, identified by the
  referrer: same host, same port, exactly the path `/inbox`. Otherwise, the fragment renders
  the assistant button into a page without an assistant. Every near match (different port,
  an organisation's inbox, malformed URL) leaves the fragment in its ticket's context.
  Guard: `spec/requests/all_inboxes_lane_spec.rb` (“assistant context after lane writes”).
  Since 16 November 2026, a second page declares this context: people above the organisations
  (`AllPeopleController`, `GET /people`). Since 17 November 2026, its card embeds an organisation
  fragment (the “Copy to another organisation” dialog,
  `Organisations::PersonTakeoversController`), and the referrer rule recognizes both paths,
  `/inbox` and `/people`. Guard: `spec/requests/organisations/person_takeovers_spec.rb`
  (“the dialog on the people page above the organisations”). When opened from there
  (`from=all_people`, `PersonTakeoversController::FROM_ALL_PEOPLE`, a word, not a URL),
  every dialog response returns to a card there, never to an organisation's
  people page. ⚠️ Any additional page above the
  organisations that displays fragments from an organisation controller must be added to this list;
  otherwise, the fragment renders the assistant button into a page without an
  assistant. A new page above the organisations also needs an entry in
  `NavigationHelper::LEVEL_PAGES` (guard: `spec/architecture/sidebar_mode_guard_spec.rb`)
  and must never call an organisation parameter in its URL `organisation_id` (here: `org`).
  Since 2026-12-05 a third page: the conversations above the organisations
  (`AllConversationsController`, `GET /conversations`). Its lane holds fragments of the
  conversation controllers (a reply, a timeline page, the read that draws its row again, the form
  that starts one), and the referrer rule knows three paths: `/inbox`, `/conversations`, `/people`.
  `ConversationsHelper#conversation_list_above?` asks this same question to decide which list a
  row, the "+" and the refetch address belong to. Guard: `spec/requests/all_conversations_spec.rb`
  ("the answer of a read, drawn into this page").

`InboxLane` (`inbox_lane.rb`, both inbox controllers): since S4a
(14 November 2026), the lane loader asks `Inbox::LaneKind` what the row opens instead of “is it a ticket”. States:
`:ticket` (inline), `:kind` (subject with its own display in the inner frame, after
`authorize target, :show?`), `:card` (event card), `:unauthorized`, `:non_ticket` (no
entry), `:missing`. ONE partial (`organisations/notifications/_pane`) renders the first three.
Two states hold no row: `:compose` (the form that starts a conversation, `_pane_compose`) and,
since 2026-12-09, `:settings` (the settings of the notifications at `?settings=1`, set by
`NotificationsController#load_settings_lane`, `_pane_settings`; a row named beside it wins).
`inbox_pane_partial` picks the partial for each state.
The including controller provides `filter_params` (the lane request's list state, for the
redrawn row's bundle size). That bundle is read through the seam of the list
(`Inbox::MasterListPresenter.narrow`), with `listed_elsewhere_here`: the lane's organisation while
a conversation row has a place of its own there (`Inbox::ListedElsewhere`); the inbox of an
organisation uses the same method for its list, its numbers and its actions on everything. Since 2026-12-04 an inbox
shows no conversation. Where a conversation has a kind (switched on) its row is listed elsewhere, and
the three lane addresses of the conversations (`?notification=<row of one>`, `?conversation=<id>`,
`?new=conversation`, read in that order, `inbox_lane_requested?`) are doors to the list of the
conversations. `messages_door` answers the address there for a PAGE (`full_page_request?`): the
inbox of an organisation in `InboxLane`, above the organisations in `AllInboxesController`. There
it leads a person with several active organisations to the list above them (`/conversations`, since
2026-12-05; `messages_door_to(ABOVE_ORGANISATIONS, ...)`), and a person with one to the list of
that organisation (the row's organisation, `Conversations::Locate`, the one organisation of
`Conversations.organisations_for`); the door stands before the way of a person with one
organisation into its inbox, which keeps no word of the address. `messages_door_to` is the one
builder of that address, also for the
address of a row (`open`, `show`): the lane and the `viewport`, nothing else of the request.
The row comes through the policy scope and the conversation through the read rule: an id the
person does not read yields no address and gets the answer of an id that names nothing. A frame is
never redirected (the whole target page would be drawn into the lane): `load_inbox_pane_context`
answers `:missing` for the three. Where conversations are off they name nothing, as before.
`load_conversation_lane` and the conversation parts of
`_pane` are reached by no address and stay until the kinds of the lane are tidied up.
`lane_kind_for_head` resolves the
conversation of a row whose head an action redraws; it lives here because a controller that names
a conversation model must not also broadcast (conversation guard, refusal 4). A note's inner frame is rendered by its own
controller and checks the switch above through the referrer, like any fragment.
Since 2026-12-04 the list of conversations (`Organisations::ConversationsController#index`) is a
list with a lane as well and includes `InboxLane` for its two loaders without a row:
`load_conversation_lane_by_id` (`?conversation=<id>`; not found, not read, another organisation's
and a malformed id are the one missing lane, status 200) and `load_compose_lane(lane:, list:)`
(`?new=conversation`). `COMPOSE_LANES` names the three places the form can come from:
`organisation`, `above` (`ABOVE_LANE`), `messages` (`MESSAGES_LANE`). The two lists draw it:
`messages` the list of an organisation, `above` the list above the organisations
(`AllConversationsController#render_compose_lane`, with "In"); `organisation` is what a tab of an
inbox that was open before still sends. A start leads to a list with the new conversation open
(`Organisations::ConversationsController#after_start_path`): the list above the organisations for
`above` (with `org` where that list was narrowed), the organisation's own for the other two.
A form of the two lists (`LIST_LANES`: `messages`, `above`) leaves the lane's frame
(`data-turbo-frame="_top"`): its answer is a visit of the list, the first page with the new
conversation open. Until 2026-12-05 the form of `above` stayed in the frame, and the list beside it
and the browser's history went out of step with the address. A controller of an organisation cannot
draw the page above them, so a refusal of `above` sent to the whole page comes back as a stream
that puts the form into the lane again (`render_compose_lane`); a refusal of `messages` draws the
organisation's own list around the form. The frame of an old tab's lane (a form sent into the
frame) follows the answer into the frame of the same id the list has; for a person with one
organisation the list above them leads that frame on into the list of the organisation.
`AllConversationsController#narrowing_unknown?` asks `org` before the lane and a phone's way on
are answered: a narrowing that names no organisation of the list opens no form and no conversation.
The lane of a conversation without a row is ONE partial for the inbox and the
list (`organisations/conversations/_lane`); `_pane` renders it. On a phone the list has no lane.

A controller that does not serve pages declares this itself (`serves_pages?` → `false`), currently
`Organisations::FileDownloadsController`: an image makes a request like a page. No comparison of
controller names in `ApplicationController`. A single file action in a page-serving controller
makes this declaration for itself: `DocumentsController#download_plain_text` (since S4b, 14 November 2026: the document
is in the `/inbox` lane, on a page outside its organisation, and the
“Text version” link requests it without Turbo like a page). Known and accepted: the time-group CSV export
counts as a page; it appears only on pages of the same organisation. A form outside
all frames that responds with a redirect counts only from the next click (Turbo follows with
Stream-Accept); accepting an invitation (`AcceptInvitationsController#update`) therefore also lands
in the new organisation without changing the session until the first page there. The rule determines only where a return path leads,
never a permission. Guard: `spec/requests/session_organisation_follows_pages_spec.rb`.

`Api::TokenAuthenticatable` (`api/token_authenticatable.rb`, `/api/v1` and `/api/mcp`): authentication
through an access token. A token works only while its owner is allowed to sign in; otherwise,
it returns the same 401 as an unknown token. `PersonalAccessToken#record_use!` records usage at most once per minute
(since K6a, 16 November 2026): `last_used_at`, and for a device token
(`kind` `app_session`), in the same statement, the expiry that advances with usage. Changing the
throttle also changes how often a device extends its expiry. Guard:
`spec/requests/api/v1/me_spec.rb` (“with a device token”).

The clients' sign-in entry point (`Api::Auth::BaseController`, K6b, 16 November 2026) uses NONE of these
concerns: no `Api::TokenAuthenticatable`, no `Api::V1::Idempotent`, no Pundit. It shares only the
error shape (`Api::V1::ErrorBody`). Guard: `spec/architecture/auth_api_contract_guard_spec.rb`.
Sign-out (`Api::V1::AppSessionsController`, K6c, 16 November 2026), by contrast, goes through all `/api/v1` concerns:
token, read-only gate, Pundit, `idempotent :destroy`. ⚠️ Plus the one `/api/v1` step BEFORE token authentication
(`replay_stored_sign_out`): signing out revokes the token a retry would use, so
this action looks for its stored response first, only for a revoked token, its own key and
the same request. Do not extend this to other actions (`spec/requests/api/v1/app_session_spec.rb`).

`translation_answer.rb` (2026-12-06): how a translation is answered as JSON (`render_translation`:
the text, or a status and one sentence), for both doors of the translate button, the draft's
(`Organisations::TranslationsController`) and a message's
(`Organisations::ConversationPostTranslationsController`). The page reads both with one function.
