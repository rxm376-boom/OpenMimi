# A personal-agent MCP for Mimi

MCP adds delegated access to the existing Flutter product. Mimi continues to serve the native Create flow, visual editor, Ask Mimi, and background event operations. The table below describes the agent integration. The original migration proposal that follows is a historical design record. The decision to replace hosted authoring was superseded by keeping all three authoring paths.

## Follow an event through the implementation

| Step | Where to look | What the user or agent sees |
|---|---|---|
| Connect and discover | Phoenix `Autogenesis.MCP.Server`, `Autogenesis.AgentReference` | An assistant connects to `/mcp` with a delegated grant. Discovery fits in one tool list. The assistant can request the full schema for one tool, look up a single component, or retrieve a worked example. The same language reference exports as a static JSON file. |
| Design and edit | Phoenix `Autogenesis.AgentDrafts`, its compiler and impact checks | The host starts from a blank page or a starter, composes working recipes, or supplies an entire surface. Every change names a revision. Removing a section that people have used exposes the affected data for host review. |
| Review and publish | Phoenix `AgentPreviewController`, Flutter `lib/ui/agent_draft_preview.dart` | A private browser link opens the requested draft revision. The host can inspect the page from the host, new guest and attending guest perspectives. Publication checks the revision again, and sharing has its own operation. |
| Participate | Phoenix `Autogenesis.AgentEvents` and `AgentEvents.DeclaredControls` | Another person's agent opens a shared event with its own grant and discovers the actions available to that person. RSVP, claims, bids and supported custom form submissions return durable results. Device interactions can hand off to the page. |
| Run after the chat closes | Phoenix `Autogenesis.AgentAutomations`, `AgentEvents.Delivery` | The server enforces reminder consent, recipient limits and quiet hours, persists delivery receipts, and rechecks authority before delivery. Host-approved jobs belong to the event. The same countdown, host notices and transactional notifications apply to events made in Flutter or through MCP. |

Hosts can delegate moderation with `events:moderate`, roster access with `events:roster`, contact export with `events:roster:export`, and co-host management with `events:hosts`. Transferring the event requires `events:ownership` and acceptance by the incoming owner. Account-wide brand changes require `profile:brand`. Participants use `events:chat` for the event room and `notifications:read` or `notifications:write` for their own inbox. The server describes tools covered by the current grant and exposes full input schemas through the reference.

For current checkout instructions, the offline export, and the two-client login and participation check, see the [installation guide](README.md).

Host, co-host and guest describe the connected person's role. Flutter and MCP are two ways to exercise that role. A host's agent can lock a venue, decide a submission or publish a page under the same event authority as the host using Flutter. A host can also authorize Mimi to perform group work independently.

For less common controls, `Autogenesis.AgentNative` uses the real Phoenix socket and channel join. Its on-demand operation catalog exposes account and event operations without including the entire native protocol in every agent connection. `Autogenesis.AgentBrowser` issues a short-lived, revocable session for an agent operating the Flutter app in a browser.

## Original design and migration proposal

A host should be able to ask their own assistant to design an event from a blank page, share it at a normal Mimi address, and close the chat. A second person should be able to use that event from Flutter or their own assistant. A guest's action should have the same effect on the event, the host's desk, and subsequent reminders through either client. Page authoring through an agent uses that agent’s model. Mimi runs shared event operations, including the configured moderation service.

## What the audit found

| Layer | What Mimi does today | Consequence for the overhaul |
|---|---|---|
| Request to build | Intake, selection of a shell or full generation, copy, ideas, voice, edit routing and model repair are intertwined in `ai.ex`. Even shell composition can call a model. Gallery cloning follows a different path. | Have the personal agent choose the starting point and author the content. Extract the deterministic operations beneath both creation paths. A model switch in the existing builder is insufficient. |
| Page language | A document can contain screens, actions, seeds, schemas, derived values, mount behavior, triggers, schedules, scopes and semantic declarations. The initial screen and `after` give Plans and Memories shared data within a surface. Inner screens support cases like a particular auction lot. Older documents can use a single `ui` root. | Give advanced authors a complete document for the requested surface. Make each construct addressable and individually discoverable. Preserve older shapes on read. |
| Visual expression | Flutter implements 179 accepted component names. The current author index teaches 160. The renderer also implements layout, conditional display, local state and formatting. Some appearance lives outside the tree, including page artwork. Fifteen platform parts have explicit appearance contracts. | Cover tree, appearance and artwork in draft operations. An RSVP can have a poster treatment with a header, aside and footer while Mimi still owns the guest answer, party size and waitlist. |
| Event meaning | Pages can name their own collections and fields. Declarations such as `claims`, `agenda`, `poll` and `pulse` tell Mimi what those fields mean. Native features can carry that meaning themselves. | An agent-designed page must work with the desk, calendar, reminders and commitments. Expose the appropriate declarations and explain the consequences of adding or removing them. |
| Editing and persistence | The editor stages design in one draft per build. Stable node IDs, copy hoisting, decorations, seed reconciliation, collection migrations and draft undo preserve different parts of a host's work. Ordinary participant writes can remain live during editing. | Add a shared, revision-checked design transaction. Keep guest rows and independent live state outside the design replacement. Put migrations with data impact under explicit review. |
| Runtime | Phoenix serializes state changes per build, persists collection rows, projects per caller, and broadcasts. Flutter resolves local fields and navigation. A linked audience shares the base state. A forked external audience gets its own state and collection namespace. | Compile against the same engines. Re-resolve actor and surface on every call. Test the actual namespace implementation when documenting it. The older shared-state description in `audiences.ex` disagrees with `state_namespace/2`. |
| Identity, discovery and sharing | Owner, co-host, signed member, event-bound guest and visitor have different authority. Event admission, public host/team listing, roster visibility, address reveal and memory access have different rules. | Return a person's authorized events or resolve a link through its door. Return their projected facts and available actions. Name publish, share and directory listing separately. |
| Running the event | Watchers, lifecycle jobs, notification rules and page automations run offline. Holds, consent, pacing, audience selection, host controls and deliveries are platform functions. Some setup, replanning and media paths still invoke models. | Leave clocks and delivery on Mimi. Accept typed rules and externally drafted words. Publish the capability status of integrations and specialized features on each installation. |

The existing MCP plan describes a host's assistant sending a prompt into Mimi's builder, keeping page editing in the app, and excluding guest assistants. This proposal changes all three decisions. Its delegation, consent, egress and held-message work remains a useful starting point. See `MCP-PLAN.md` §§3–5 and 9.

## What replaces the doctrine

The measured doctrine body is **95,302 tokens**. The assembled generation catalog is **130,632**, the edit/fix catalog **124,232**, and today's scoped authoring reference **37,633**. In one captured potluck edit, a scoped addition consumed **41,510** tokens across instructions, tool schema and request. These are local `o200k_base` measurements at the pinned checkout. The catalog measurements exclude a particular user turn and provider framing. An opt-in relevance filter still left **95,870** catalog tokens in a simple edit case. The current builder benefits from a reusable cached prefix. A personal agent also has the person's conversation and other tools in context.

| What is in the doctrine | Where it should live | Concrete example |
|---|---|---|
| Mimi's product judgment | A short orientation plus examples of good and poor outcomes | Show what is happening, when, and what the arriving guest can do. Give an empty list an honest first action. Keep the host's language and the guest's language distinct. |
| Legal syntax and binding rules | Versioned, generated reference by symbol, available through MCP resources and a lookup tool | Ask for `Rsvp` to get supported presets, slots, props and one working example. Ask for a form to learn its submitted payload and the scope of its fields. |
| Common compositions | Named recipes which insert working fragments in one operation | `signup_slots` supplies a board and actions for taking a slot, returning one's own slot and freeing a slot as host. The server allocates collision-free keys. |
| Meaning that spans the page and the event | Domain contracts and diagnostics with small worked examples | A custom list of dishes identifies the course, quota and participant ID. An `agenda` maps time and title so the calendar can read the schedule. Turning on a group date choice changes the event fact and its page together. |
| Hard constraints and historical repair advice | Deterministic validation or normalization, with errors pointing to the failing path and reference | A control inside an RSVP display-only slot, an unresolved action reference, or an unbound row field gets an actionable diagnostic. Normalize documented aliases and disclose consequential rewrites. |
| Internal model orchestration | Retire after each consumer has a replacement | Intake classification, provider selection, prompt caching, copy passes, whole-document fix loops and suggestions generated merely to steer the next model call. |

Start the catalog from `ComponentReference`, `CapabilityRegistry`, action shape tables, theme/appearance contracts and executable examples. The tables already cover such things as enum values and payload shapes. They are incomplete as formal schemas. Fill the gaps against the executor and renderer. Publish the canonical spelling for each authoring operation. Identify which behaviors authors can configure and which require the server, a provider or a device. A client can filter by what its installed runtime supports.

The current insert palette has 51 instant entries, 13 that hand a prompt to Mimi, and two that change platform facts. Give the first group callable recipes. Give each of the 13 either a working recipe or enough discoverable DSL to build its intended feature. Route the last two through event operations. Keep a searchable index by intent as well as symbol, an optional full reference, and versioned examples. An agent looking for “let people pick a shift” should reach the same material as an agent that knows the name `SlotBoard`.

Preserve the long tail deliberately. Of the 160 taught component types, **43 never appear in the raw screen trees of the 65 routable templates**. Examples include `VoiceRecorder`, `RangeSlider` and `Carousel`. This measures raw template coverage, excluding inserts and macro expansion. Restoring every prop name would still leave an agent guessing how to make those features work. Mimi's own prompt inventory records a previous loss of 39 of 42 worked examples.

## The interface and what backs it

```mermaid
flowchart LR
  A[Personal agent] --> M[Phoenix MCP endpoint]
  M --> D[Delegated actor and event permissions]
  D --> Q[Event reads and interaction discovery]
  D --> W[Draft authoring and publish]
  D --> P[Participation and host operations]
  W --> C[Page compiler and validators]
  C --> S[Versioned event design in Postgres]
  Q --> R[Event runtime and per-viewer projection]
  P --> R
  S --> R
  F[Flutter] --> W
  F --> P
  R --> F
  R --> J[Jobs and delivery]
  M --> L[Versioned reference and recipes]
```

Use one remote Streamable HTTP MCP endpoint in Phoenix. Keep the tools small enough to list on connection. Use resources for versioned reference material and expose equivalent lookups as tools for clients with limited resource support. Flutter and MCP should call the same underlying operations. Proposed names below describe the wire contract.

The ordinary Mimi event URL is the handoff between people. A host's agent can give it to the host to share, or use a separately authorized invitation. A guest can open it in a browser or give it to their agent, which resolves it as that guest. When the guest comes back next week, the same URL returns what they can see and do then. A page's design revision and the guest's current outcome are distinct. Someone taking the last seat can alter the latter without editing the design.

| Tool family | What the agent needs |
|---|---|
| `list_events`, `get_event` | Events the actor can access, link resolution, current visible facts, phase, own status, available role and links. Compact default projection. Host desk and commitments available as requested sections under the applicable grant. |
| `search_reference`, `get_reference` | Intent or symbol search across templates, recipes and individual DSL contracts. Return a short match list, then only the requested example, type or dependency. Cache by version. |
| `create_draft`, `read_draft` | Start with structured facts and a template, an archetype shell, or a blank document. Return a private draft ID, revision and outline. Read a node, screen, surface, appearance settings or full author document on demand. |
| `apply_draft` | Stage a checked batch against a base revision. Support facts, words, art, style, recipe insertion, relocation, fragment replacement and complete surface replacement. Use stable node references and human-readable copy. Return the new revision, diff, diagnostics and any data or delivery consequences. |
| `check_draft`, `publish_draft` | Validate the design, offer revision-bound guest previews, and commit the exact reviewed revision under the actor's authority. Return canonical Mimi URL, effective access, version, and pending actions. Return a conflict if Flutter or a co-host edited since review. |
| `list_interactions`, `perform_interaction` | Discover and use this version of this event as this guest. Support native actions such as RSVP and voting, plus typed custom forms and claims. Return the actual outcome or a deep link for an action requiring a human/device. |
| Host actions and sharing | Offer typed operations for the current host or co-host, including audience changes, invitations, held messages and job settings. A publish affects the current audience. Broadening the audience or scheduling a message has its own authorization and receipt. |

**Authoring.** Factor a model-free page compiler out of template materialization, the generation finalizer and the editor. Expand macros, resolve canonical types, run validators and event-specific checks, reconcile node identity and live host copy, then compute a diff. Verify every screen, audience and relevant root declaration. Return diagnostics such as `node`, `path`, `code`, and `reference` to the calling agent. Run all checks on a new document. On older documents, identify pre-existing errors separately and reject regressions. Keep permission and data-isolation checks mandatory for every write.

The short path is an insert or edit by ID. The advanced path accepts a full declarative surface with screens, bindings, actions, derived data, scopes and semantic declarations, through the same compiler. The current structural editor cannot address every nested branch, and scoped fragments cannot replace every root construct. Preserve other audience forks, host styling, untouched live copy and ongoing participant records across replacement. Represent stored copy keys such as `_cN` as literal editable text associated with a stable handle. Treat a collection rename, removal of a live commitment, or a change to sealed data as an explicit data-impacting decision. Limit review to consequences that apply to the proposed change or the person's delegation.

A complete document can request work indirectly through mount actions, triggers and schedules. During compilation, follow referenced actions and classify their effects. Apply the same actor, installation and delivery policies when enabling a schedule or executing a nested step. For data changes compare the old and proposed documents against active collection bindings. Mimi already recognizes some unambiguous renames. Show an ambiguous remapping to the host before applying it to existing records.

**Participation.** A button name or an action ID rarely gives another agent enough information. On the existing silent auction, Flutter selects a lot, supplies a local bid amount, and the action checks the lot, phase, current bid and caller. A guest should be able to ask “bid 35 on the print.” The connector should return a descriptor for that lot, the amount input, and a reference restricted to this event, surface and operation. At submission Phoenix reloads the current conditions and applies the same guards as Flutter. The result says whether the bid took effect. A transport acknowledgment or a success toast alone cannot establish this.

Generate descriptors automatically for known native parts and standard form/recipe contracts. For custom compositions whose purpose, inputs or outcomes cannot be derived reliably, let the author declare a small interaction description bound to a real page action, its typed fields, row selection, and result. Validate its bindings and effect permissions. Resolve identity, roles, trusted event context and row targets on the server. Inputs may supply a bid amount. They cannot supply the bidder's identity or grant access to another person's row. Navigation, camera capture and payment-app handoffs may need a device. Advertise that distinction for each interaction. Existing custom pages can use a browser handoff until their interactions have verified descriptors.

For example, the conversation “give me a signup for Saturday's kitchen shift” can cross the interface in three small exchanges. These are proposed tool shapes.

```text
Host agent  → apply_draft(draft, base_revision=7, insert_recipe="signup_slots", anchor=crew_section)
Mimi        → revision 8, inserted board and its actions, review link

Guest agent → list_interactions(event, query="kitchen shift")
Mimi        → Saturday 5 pm, available, interaction reference bound to this shift

Guest agent → perform_interaction(reference, request_id)
Mimi        → confirmed for this guest, or already taken if another guest claimed it first
```

The first exchange assumes the host already staged the draft. The guest exchanges occur after the host populated the shift and published the revision. There is no model hop inside Mimi in any of the three.

**Trust between people.** The connector acts for a person. Ship account consent, revocation, scoped tokens and current event authorization first. An account-less participant needs an event-specific grant linked to their proved guest identity. A forwarded invite grants only what the event door permits. Apply egress rules after normal role, surface, state and privacy projection, even for a host. In particular, omit contact details from model-bound results, preserve independent address and roster reveals, protect sealed and derived data, and keep guest-authored text as user content. An event owner cannot make an agent acting for a guest send a message on the guest's behalf by putting instructions on the page.

## Drafts, previews and writes

Three current behaviors make a direct socket wrapper unsuitable.

1. Gallery cloning creates a real private build and synchronizes schedules. Applying creation declarations can invite co-hosts. Build an inert draft creation path that may reuse the materializer. Stage effects and activate them only on the authorized operation.
2. The editor can resolve a draft-only action against live runtime data. The new/going guest previews provide useful read-only visual projections. The publish smoke path writes the AST, syncs schedules and mounts. Start with pure validation and a read-only preview bound to an immutable revision. For interactive play-through, isolate state, collections, clock, jobs, providers and delivery. Test that checking a draft leaves live records and deliveries untouched.
3. Current publish can ship the page and leave some facts or settings held. Its page signature omits parts of the draft. Add a whole-design revision shared by Flutter and MCP. Preflight the complete proposed change, then commit the reviewed design atomically. Enqueue authorized effects with the commit and report delivery status separately. Recheck permissions and data-sensitive conditions at commit. Give retriable writes durable, actor-scoped idempotency keys and result receipts. Today's two-minute socket deduplication cannot cover a disconnected agent resuming tomorrow.

## Authoring and running an event

| Responsibility | Behavior |
|---|---|
| Design and edit | People can create and edit directly. Their personal agents can supply page designs, content and typed rules through MCP. Mimi validates and publishes the approved revision. |
| Guest activity | Flutter and MCP submit actions under the participant’s own authority. Mimi evaluates bids, claims, RSVP limits and guest contributions against the event’s current state. |
| Shared review | Mimi can screen submissions against the host’s policy. Hosts can review manually or authorize their agent to review for them. The platform controls visibility and records the decision. |
| Live data and event features | Mimi runs published model actions, reads structured data sources, and can select a host-approved answer for a guest. Model-backed features use the installation’s platform credentials. |
| Notifications and schedules | Publication installs the event’s declared actions. A later action or clock triggers delivery under the event’s current settings. Expiry of the session used to create the event does not cancel its approved work. Hosts retain their native switches and cancellation controls. |

Exercise these paths with the author disconnected. Verify delivery, visibility and moderation for the guest, the host and an independently authorized participant. Test model-assisted outcomes with a controlled provider response and ordinary event actions with the provider absent.

## Build order and release gates

| Milestone | Deliverable | Exit test |
|---|---|---|
| 1. Extract the contract | Versioned catalog and references, scope/compatibility metadata, short orientation, deterministic compiler, and diagnostics. Give each doctrine rule an owner in runtime code, catalog, recipe or product guidance. | Existing templates still validate. Every supported symbol is discoverable and has a checked minimal example or a documented compatibility disposition. Measure the assembled MCP tool list and references in actual clients. |
| 2. Prove one complete event | Delegated account actor, inert draft creation, recipe insert, stable read/edit, revision-bound preview, publish to existing visibility, native RSVP, one custom claim interaction. Route both clients through the extracted guards. | A host creates the event through MCP. A browser guest and a different guest's agent participate. The host desk sees the right commitments. Disconnect both agents and run the event's scheduled work. No model requests or unintended sends. |
| 3. Prove creative parity | Blank and complete-surface authoring, inner screens, Plans/Memories, forked surfaces, custom interactions, artwork and semantic pointers. Extend coverage to conditional layouts, data scopes, triggers and schedules. | An agent builds a novel event from a blank draft and changes an existing shared event while another actor participates. Check appearance, behavior, data preservation and published-version conflicts. |
| 4. Switch the product over | Reconnect remaining host actions, team and guest grants, sharing, moderation and running-event workflows. Migrate or explicitly retire each model-backed dependency and work queue. Keep the native prompt entry points and direct controls alongside the agent connection. | Exercise real clients with credentials absent and background work drained. All supported paths produce an outcome, a recoverable diagnostic or a precise human handoff. |
| 5. Release publicly | Publish the contract, examples, conformance runner and a runnable, licensed source checkout. Test the same path on a clean self-host with its own domain. | A new integrator can connect a personal agent, build an event, share its URL, use it from a second identity, and verify the result from the source and tests. |

Use one flagship test throughout. Build a neighborhood supper from a blank draft with a custom poster RSVP, a dish list grouped by course, a carpool signup on its own screen, and a Memories page. Have a guest claim a dish from an agent and another take a ride in Flutter. Have a co-host change the headline or artwork during an agent redesign. Check the stale-write response, preserve both guests' records and the co-host's work, and verify the desk knows who owes what. If the dish claimant later declines, assert the correct claim reopens. When the host removes that section, assert its reminders stop and the records survive. This exercises the reason to keep the DSL.

Add the silent auction for row-bound actions and concurrent bids, the sealed ballot for privacy of derived results, and a recurring event for round reset, calendar and time zone behavior. Create fresh events to exercise linked and forked audiences, a guest with limited visibility, a device handoff, and revocation of agent access. Preserve coverage beyond the template corpus with construct-level tests. Compare the same fixture from Phoenix, MCP and Flutter, including actual participant outcomes. Existing client parity checks can silently skip when the frontend is in a differently named directory. Release jobs should require both checkouts and assert nonzero test counts.

Proposed initial budget is **2,500 Mimi-supplied tokens at connection** for server instructions and tool schemas combined, and **8,000 cumulative Mimi-supplied tokens** for an ordinary create, customize and publish task on the benchmark. These are targets to test. Record search results, fetched references, retries, draft reads and tool responses, as well as full input/output usage, completion, repair rounds and first-paint quality. Advanced page imports can legitimately take more. If an agent meets the budget but produces a page guests cannot use, the migration fails.

Run the same briefs in at least two personal-agent clients, including one unfamiliar with Mimi, from a cold start. Compare the pages against the existing working examples and the product's first-paint rubric. Move visual grades to the authored revision. The current capture code attaches them to a generation-cost row and skips a build without one.

## Evidence and verification

Source paths below are relative to the named repository.

| Area | Starting points for implementation |
|---|---|
| Prompt and creation | Phoenix `lib/autogenesis/ai.ex` lines 1373, 1602, 2453, 6317, 6421, 14082. `scripts/dump_prompt.exs`. `lib/autogenesis/templates.ex` line 829. `lib/autogenesis/sandbox.ex` line 2173. `lib/autogenesis/builds.ex` line 802. |
| Expressive and semantic contracts | Phoenix `lib/autogenesis/component_reference.ex` lines 54, 396, 1979, 2254. `capability_registry.ex` lines 22 and 75. `insert_templates.ex` lines 78, 526 and 1084. `event_pages.ex`, `pointers.ex`, `claims.ex`, `claim_release.ex`. Flutter `lib/renderer/ast_renderer.dart` line 3281, `lib/renderer/part_looks.dart`, `lib/widgets/page_artwork.dart`. |
| Editing and persistence | Phoenix `lib/autogenesis/structural_edit.ex` line 183, `scoped_edit.ex` lines 157 and 338, `node_identity.ex`, `validator_suite.ex`, `data_contract.ex` line 341, `audiences.ex` line 97, `builds/draft.ex` lines 216 and 1291. `lib/autogenesis_web/channels/build_channel.ex` lines 9393 and 9603. `build_channel/support.ex` line 192, `build_channel/preview.ex` line 67. |
| Participation and authority | Phoenix `lib/autogenesis_web/channels/build_channel.ex` lines 2167, 3700 and 4554. `build_channel/writes.ex` line 1482. `lib/autogenesis/state_projection.ex`, `guest_privacy.ex`, `visibility.ex`, `identity.ex`, `public_memories.ex` line 544. Flutter `lib/services/build_channel_service.dart` line 5090 and `lib/ui/platform_intents.dart` line 118. `priv/templates/silent-auction.json` line 138 and `secret-ballot.json` line 93 in Phoenix. |
| Jobs, spends and receipts | Phoenix `lib/autogenesis/running.ex`, `intents.ex`, `spam_guard.ex` line 190, `automation_edit.ex` line 286, `automation_router.ex` line 158, `llm_result.ex`, `answers.ex` line 407, `builds.ex` line 3555, `screening.ex` line 1954, `screening/gemini.ex` line 102. |
| Verification | Phoenix `scripts/validate_templates.exs`, `test/autogenesis/capability_parity_test.exs` line 46, `test/autogenesis_web/contract_fixtures_test.exs` line 10, `lib/autogenesis/generation_floor.ex`. Flutter `test/contract_fixtures_test.dart` and `test/render_robustness_test.dart`. |

I ran the backend validator over all 71 stored templates. Each reported OK on the script's raw and materialized checks. The Flutter fixture replay passed all 16 tests against stored Phoenix responses. I also materialized a potluck and used the editor's actual `Draft.apply_node_op` to insert `signup_slots`. The result had a `SlotBoard`, new `take_slots`, `release_slots` and `free_slots` actions, the original screen set and claims declaration, and zero validator findings. This was an in-memory design edit. The MCP workflows, revised publish semantics, budget targets and end-to-end guest tests above are proposed release criteria.

For an open-source release, fix the fresh-checkout experience first. The parent pins both source trees as gitlinks and lacks a tracked `.gitmodules` file, and these checkouts lack root license files. Choose a license and verify rights for distributed assets and fixtures. A model credential is embedded in the backend source and a signing private-key file is tracked in the parent. Revoke or rotate the credentials, inspect history and fixtures, and publish sanitized source. Make the catalog and conformance fixtures public alongside the server so an agent integrator can test behavior against a particular version.
