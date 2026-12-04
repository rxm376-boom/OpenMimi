defmodule Autogenesis.Manager do
  @moduledoc """
  MANAGER-PLAN — the two approvals and the bounded verbs.

  THREE LEVELS. The manager READS (the brief), ACTS (product actions) and
  BUILDS (a mechanism the event needs). Level 2 and Level 3 each sit
  behind their own owner-only switch, off by default:

      "act"    Let Mimi act — messages, reminders, RSVP switches, waitlist
               admissions, answering when/where from the details. Per
               FAMILY underneath (weather · coverage · waitlist ·
               questions · …); the family row the host already approved
               (`auto_care`) keeps its storage and its approved words —
               this module reads it, never rewrites it.
      "shape"  Let Mimi shape the page — add a mechanism from a capability
               card, hide a block the event evidently does not need. One
               change a day, never on the day of the event, always with a
               note and an Undo.

  Without a switch every proposal is a desk row with one tap: the manager's
  suggestions are the same objects whether they run by themselves or wait
  for the host. Turning a switch on never moves the DATE — `set_when` and
  lock-in are approval-only forever (everything else hangs off the date).

  THE VERBS (`verbs/0`) are the platform's own channel paths, run in owner
  context with `source: "manager"` and logged (`AutomationLog` kind
  "manager"). Nothing here can do what a host tap cannot.

  Setting (Store row "manager"):
      %{"act" => %{"on" => bool, <family> => bool, …},   # @act_families
        "shape" => %{"on" => bool, "add" => bool, "tidy" => bool},
        "cohosts" => bool}

  Weather and coverage keep their own row (`auto_care`, with the approved
  coverage words); `Autogenesis.Jobs` is the ONE reader and writer of a
  job's position across all of them.

  THE CHASE LEFT THIS TABLE (ASKING-PLAN, owner, Sep 25 2026). Asking the
  people who haven't answered is the job "People who haven't answered": On
  or Off, on by default, like the countdown whose "are you coming?" lines it
  took over (`Autogenesis.AutoChase`). It had been a family here with an
  approve-once wording; that wording is the event's own lines in `Words`
  now, which the host reads and edits like every other message, so there is
  nothing left to hand over.

  WHO MAY FLIP THEM (Sep 16 2026): the owner; co-hosts only while the owner's
  one "cohosts" privilege is on (`may_hand_over?/2`), and never "shape".
  Turning a job OFF is any host's.
  """

  require Logger

  alias Autogenesis.{ActionExecutor, Care, HostNotify, Rsvps, Sandbox}

  @settings_key "manager"
  # FLOOR-PLAN. `shortfall` is the only family whose act CHANGES WHETHER THE
  # EVENT HAPPENS,
  # and it is here rather than left as a permanent one-tap for one reason: the
  # host declared both halves of the rule themselves -- the floor and the date
  # it is judged by -- so the sweep is executing their sentence, not Mimi's
  # judgement. That is the same argument that already lets `rsvp_closed` flip
  # by itself at a deadline the host set.
  #
  # It is also the least irreversible act in the table despite sounding like
  # the most: `Sandbox.set_cancelled/3` destroys nothing (the page, the
  # answers, the chat and the guest list are all where they were) and the same
  # call puts it back on. A delete this is not.
  #
  # `announce` and `nudge` joined Sep 17 2026 (owner, "let Mimi handle it
  # all"): the change notice after the host moves the day, time or place, and
  # the one private line to each person who took something on. Both had been
  # tap-only forever on the argument that the host authored the change but not
  # the telling. The owner's answer is that this is the HOST's call, not the
  # platform's: off by default like every other family, and a host who hands
  # it over has authored the telling too.
  #
  # `roundup` (the plan for tomorrow) joined the same day: Mimi drafts the
  # day-before message to everyone coming, and a host who hands it over has it
  # sent in those words (Care.act/4, the same blast the desk row opens).
  #
  # `screen` joined Sep 18 2026 (owner): Mimi checking what guests add. On
  # "Handle it" she keeps a flagged photo hidden and takes a flagged message
  # out of the chat by herself (Autogenesis.Screening). It does NOT run
  # through the verb table or Care's sweep — the check acts at the moment the
  # thing arrives, which no read-time watcher can — but it is handed over
  # here like every other family, so the one switch means one thing.
  # ASSISTANT-BLUEPRINT §3.2 (Sep 21 2026, owner: "Handle it all means all"):
  # `maybes` (asking the maybes to decide – split from `chase` so it has its
  # own position), `transport` (who's driving), `asks` (the people who owe an
  # answer to one of the host's questions), `guests` (the people bringing
  # unnamed guests) and `met` (thanking the people who got the host to their
  # number). Each sends a template from `Words` the host can change – never a
  # model writing to a guest – and each is off until handed over.
  @act_families ~w(weather coverage waitlist questions alerts shortfall announce nudge roundup screen maybes transport asks guests met)
  @opt_in_families ~w(alerts shortfall announce nudge roundup screen maybes transport asks guests met)

  # The verbs a HOST'S OWN ALERT may pull when it fires (the `alerts` family).
  #
  # TWO, and the shortness is the argument. Everything in this table that
  # SPEAKS — send_blast, post_chat, announce_send, nudge_send — stays out,
  # because a threshold a host typed once is not the same thing as a host
  # approving words to their guests, and that rule does not bend for
  # convenience. `set_when` and `set_event_details` are out because the date is
  # the fact everything else hangs on, and `reuse_fork` makes a second event,
  # which is not a thing a threshold should do.
  #
  # `admit_next` is the one that looks like it belongs here and does not:
  # do_run/3 calls notify_admitted/2, so admitting somebody SENDS THEM A
  # MESSAGE. That breaks the invariant this family is built on — an alert
  # reports to the person who asked for it and to nobody else — and it costs
  # nothing to leave out, because automatic admission already has a home under
  # the `waitlist` act family, where the host approved exactly that.
  #
  # What is left is the door: close it, open it.
  @alert_verbs ~w(rsvp_close rsvp_open)
  @shape_kinds ~w(add tidy)

  # The closed verb table: name → {auto-eligible?, label}. `set_when` is
  # deliberately auto: false — the date is the one fact everything hangs on.
  @verbs %{
    "send_blast" => {true, "Send"},
    "post_chat" => {true, "Post it"},
    "rsvp_close" => {true, "Close RSVPs"},
    "rsvp_open" => {true, "Reopen RSVPs"},
    "admit_next" => {true, "Let them in"},
    # FACTS-HANDOFF §3: answer a question a guest asked in the page's own Q&A
    # box, on the page. Auto: true, and it is the SAME trust as the post_chat
    # this sits beside — both are the "questions" family, both put a Mimi-voiced
    # answer drafted from the event's own declared details in front of guests,
    # and the only difference is which surface the asker is watching. A host who
    # handed Mimi the chat answer and not this one would be drawing a line the
    # guest cannot see.
    "answer_question" => {true, "Answer it"},
    # UX-AUDIT-2 M5: a guest's private question, answered privately. NEVER
    # automatic, and not negotiable: it is the host's words to one guest, and
    # a guest never gets an interlocutor. A drafted answer from the event's
    # details is only ever a draft in the host's box.
    "reply_private" => {false, "Reply"},
    # TIME-SHAPE-PLAN §4: tap-only, like `set_when` below. The place, the
    # time and what it costs are what guests planned around exactly as much
    # as the day, and nothing reached this automatically anyway — the table
    # now says what the platform already did.
    "set_event_details" => {false, "Update details"},
    "set_when" => {false, "Set the date"},
    # THE FLOOR: the event did not reach the number the host said it needed.
    # auto:true, but ONLY ever reachable through the `call_off` family, which
    # is off by default like every other. Any host may run it (Sep 16 2026).
    "call_off" => {true, "Call it off"},
    # ANNOUNCE-PLAN §1: relay a change the host already made. [Until Sep 17
    # 2026: auto: false and no "announce" family, so it could never run without
    # a tap — see the note at the foot of this entry.] The host authored the
    # CHANGE; they did not author the TELLING, and
    # those are different acts with different blast radii — editing a field is
    # private, and this is a push and an email to everyone invited. The place
    # the platform actually asks is the save that caused it; this verb is what
    # the desk row taps when that moment was missed.
    #
    # Calling the event OFF is deliberately not a verb at all: every other verb
    # changes an event the host decided to have, and that one un-decides it. It
    # lives on the channel next to fork and reset (any host, since Sep 16 2026);
    # `call_off` below is only the floor's automatic door into the same act.
    #
    # Auto since Sep 17 2026, reachable ONLY through the `announce` family
    # (off by default). See @act_families.
    "announce_send" => {true, "Blast"},
    # ARC: the last word's button. Auto: false, and not negotiable — every
    # other verb changes an event the host already decided to have, and this
    # one brings a new event into existence. That is a host's decision even
    # when they have handed Mimi everything else.
    "reuse_fork" => {false, "Run it again"},
    # GOOD-CASE §2: one private line to each person who took something on.
    # [Until Sep 17 2026: auto: false and no "nudge" family, the same double
    # lock the change notice had.] Every family that IS auto-eligible is a CHORE — a
    # response to something wrong that the host would obviously want handled.
    # This is speech in the host's name when nothing is wrong, addressed to
    # named individuals, and the failure mode is not a missing message but a
    # message their friend did not expect from them.
    #
    # Auto since Sep 17 2026 through the `nudge` family alone (off by default).
    "nudge_send" => {true, "Remind them"}
  }

  # Verbs a CO-HOST may not run, even though every other verb on the desk is
  # theirs to tap. `fork_event` on the channel is owner-only for a stated
  # reason — "a co-host forking someone else's event into their own is not a
  # thing anyone asked for" — and `manager_act` gates on host?/2, so without
  # this the desk row would have been a way around that check.
  #
  # `call_off` left this list on Sep 16 2026 (owner ruling): any host may call
  # an event off, since it destroys nothing and can be put back on.
  @owner_only ~w(reuse_fork)

  def act_families, do: @act_families

  @doc "The verbs a host's own alert may run when it fires."
  def alert_verbs, do: @alert_verbs

  @doc """
  May a host's alert run this verb?

  Both halves matter: it has to be in the small allow-list AND auto-eligible in
  the table, so a verb that is later marked auto:false stops being reachable
  from an alert without anyone having to remember this list exists.
  """
  def alert_verb?(verb) when is_binary(verb),
    do: verb in @alert_verbs and auto_eligible?(verb)

  def alert_verb?(_), do: false
  def shape_kinds, do: @shape_kinds
  def verbs, do: Map.keys(@verbs)

  @doc "Verbs only the OWNER may run, even from a co-host's desk."
  def owner_only?(verb), do: verb in @owner_only

  @doc """
  The act that NATURALLY FOLLOWS one the host just ran, ready to offer, or nil.

  DESK-PLAN §5. Moving a date is the case this exists for: the move is private
  until somebody is told, and until now the telling was a row the host had to
  notice on a desk they had just closed. The change notice is already a desk
  row (`Watchers.announce/3`) and stays one — this is the same act offered at
  the moment it is obviously wanted, not a second way of doing it. Declining it
  loses nothing.

  It is a PROPOSAL like every other: the same action map shape, through the
  same `manager_act` path, with the same confirm words (`Announce.confirm/1`),
  and nothing here runs by itself. Takes the RELOADED build, because the
  watermark diff it reads is the whole point and the caller's copy predates
  the change.
  """
  def follow_on(%{} = build, "set_when") do
    case Autogenesis.Announce.pending(build) do
      %{draft: draft} when is_binary(draft) and draft != "" ->
        %{
          "label" => "Blast",
          "action" => %{
            "kind" => "act",
            "verb" => "announce_send",
            "args" => %{"message" => draft},
            "topic" => "announce",
            "draft" => draft,
            "voice" => "host",
            "confirm" => Autogenesis.Announce.confirm(draft)
          }
        }

      _ ->
        nil
    end
  end

  def follow_on(_build, _verb), do: nil

  # Verbs that must be confirmed before they run, and the words to confirm
  # them with. The COPY LIVES HERE, not in the client, because "Run it again"
  # already exists in the event details sheet and the two must not drift into
  # saying different things about the same operation — the desk row and the
  # sheet are two doors into one `Reuse.fork/3`. A verb with no entry here
  # runs on the tap, as every verb did before.
  #
  # Note this is a different thing from the blast/chat confirm the desk
  # already does: that one shows the host the WORDS about to go to guests, so
  # its content is the draft. This one is about the act itself.
  @confirm %{
    "reuse_fork" => %{
      "title" => "Run it again?",
      "body" =>
        "Makes a fresh copy on your home – the same page and details, with nothing filled in yet. This event is left exactly as it is.",
      "ok" => "Make a copy",
      # RUN-IT-AGAIN: the confirm is a CHOICE, not a yes/no — who comes along
      # (the people who came, everyone who said yes, or nobody), asked with
      # counts from `fork_people`. The client's one Run-it-again sheet reads
      # this flag, so the desk row and Settings ask the same question.
      "choose_people" => true
    }
  }

  @doc "The confirm dialog a verb needs before it runs, or nil."
  def confirm(verb), do: Map.get(@confirm, verb)

  @doc "May this verb ever run without a tap?"
  def auto_eligible?(verb), do: match?({true, _}, Map.get(@verbs, verb))

  @doc "The button label for a verb."
  def label(verb) do
    case Map.get(@verbs, verb) do
      {_, l} -> l
      _ -> "Do it"
    end
  end

  # ── settings ───────────────────────────────────────────────────────────────

  @doc "The desk's view of the two switches and their families."
  def settings_for(build) do
    id = Map.get(build, :id)

    stored =
      case is_integer(id) && Sandbox.Store.get_raw(id, @settings_key, nil) do
        %{} = m -> m
        _ -> %{}
      end

    act = Map.get(stored, "act") || %{}
    shape = Map.get(stored, "shape") || %{}
    care = Care.settings_for(build)

    %{
      "act" => %{
        "on" => act["on"] == true,
        # The families: weather and coverage keep their own row + approved
        # words; the rest live here.
        "weather" => care["weather"] == true,
        "coverage" => care["coverage"] == true,
        "waitlist" => act["waitlist"] != false,
        "questions" => act["questions"] != false,
        # OFF until asked for, unlike the two above it. Those are Mimi acting
        # on her own watchers, whose thresholds the platform wrote and tested.
        # This one runs on a threshold a HOST typed once and a model translated
        # once — so it is opt-in, and it stays opt-in.
        "alerts" => act["alerts"] == true,
        # FLOOR-PLAN: calling it off when the host's own floor is missed.
        # Opt-in like alerts. It was in @act_families but never read or
        # written here, so no host could ever hand it over.
        "shortfall" => act["shortfall"] == true,
        # Sep 17 2026: opt-in, like the two above.
        "announce" => act["announce"] == true,
        "nudge" => act["nudge"] == true,
        "roundup" => act["roundup"] == true,
        # Sep 18 2026: Mimi's calls on what guests add. Opt-in.
        "screen" => act["screen"] == true,
        # Sep 21 2026 (ASSISTANT-BLUEPRINT §3.2): opt-in, like the rest.
        "maybes" => act["maybes"] == true,
        "transport" => act["transport"] == true,
        "asks" => act["asks"] == true,
        "guests" => act["guests"] == true,
        "met" => act["met"] == true
      },
      # The host's own words on what isn't okay at this event (Screening), for
      # the Moderate content job's editor. "" when there are none.
      "screen_rules" => Autogenesis.Screening.rules(build) || "",
      # BLUR (Sep 27 2026): the host's say on blurring instead of keeping out,
      # and whether this server can do it at all (libvips).
      "screen_blur" => Autogenesis.Screening.blur_on?(build),
      "screen_blur_works" => Autogenesis.Screening.blur_works?(),
      "shape" => %{
        "on" => shape["on"] == true,
        "add" => shape["add"] != false,
        "tidy" => shape["tidy"] != false
      },
      # May co-hosts hand jobs to Mimi? ONE owner-set privilege for every
      # co-host, never per person, off by default (owner ruling, Sep 16 2026).
      "cohosts" => stored["cohosts"] == true,
      # Whether there is anyone the switch is about (the desk hides it if not).
      "has_cohosts" => is_integer(id) and Sandbox.cohost_user_ids(id) != [],
      "log" => recent_log(id)
    }
  rescue
    _ ->
      %{"act" => %{"on" => false}, "shape" => %{"on" => false}, "cohosts" => false, "log" => []}
  end

  @doc """
  May this person hand a job TO Mimi (let her act)?

  The owner always. A co-host only when the owner has allowed co-hosts in
  general – the owner controls what co-hosts can hand over, and it is one
  switch for all of them, not a grant per co-host. Taking a job BACK is any
  host's (the channel does not ask this for an off), so a co-host can always
  stop Mimi. "Let Mimi shape the page" stays the owner's either way.
  """
  def may_hand_over?(build, user_id) do
    cond do
      is_integer(user_id) and Map.get(build, :owner_id) == user_id -> true
      Sandbox.host?(build, user_id) -> cohosts_allowed?(build)
      true -> false
    end
  end

  defp cohosts_allowed?(%{id: id}) when is_integer(id) do
    match?(%{"cohosts" => true}, Sandbox.Store.get_raw(id, @settings_key, nil))
  end

  defp cohosts_allowed?(_), do: false

  @doc "Does a switch write turn anything ON? (An all-off write is always a host's to make.)"
  def hands_over?(params) when is_map(params) do
    Enum.any?(params, fn
      {"coverage_template", _} -> false
      {_k, true} -> true
      {_k, %{} = nested} -> hands_over?(nested)
      _ -> false
    end)
  end

  def hands_over?(_), do: false

  @doc """
  Owner-set: %{"act" => %{"on" => bool, "waitlist" => bool, "questions" =>
  bool, "weather" => bool, "coverage" => bool}, "shape" => %{"on" => bool,
  "add" => bool, "tidy" => bool}}. Chase keeps its own approve-once flow
  (ASKING-PLAN: the asks are their own On/Off job now); weather/coverage write through Care so their approved
  words stay where they are.
  """
  def set(build, params) when is_map(params) do
    stored =
      case Sandbox.Store.get_raw(build.id, @settings_key, nil) do
        %{} = m -> m
        _ -> %{}
      end

    act_in = Map.get(params, "act") || %{}
    shape_in = Map.get(params, "shape") || %{}

    act =
      Enum.reduce(["on", "waitlist", "questions" | @opt_in_families], Map.get(stored, "act") || %{}, fn key, acc ->
        maybe_put(acc, key, act_in[key])
      end)

    shape =
      (Map.get(stored, "shape") || %{})
      |> maybe_put("on", shape_in["on"])
      |> maybe_put("add", shape_in["add"])
      |> maybe_put("tidy", shape_in["tidy"])

    # The channel lets only the owner send "cohosts".
    cohosts =
      case params["cohosts"] do
        v when is_boolean(v) -> v
        _ -> stored["cohosts"] == true
      end

    Sandbox.Store.put_quiet(build.id, @settings_key, %{"act" => act, "shape" => shape, "cohosts" => cohosts})

    care_params = Map.take(act_in, ["weather", "coverage"])
    if care_params != %{}, do: Care.set(build, care_params)

    {:ok, settings_for(build)}
  end

  defp maybe_put(map, key, v) when is_boolean(v), do: Map.put(map, key, v)
  defp maybe_put(map, _key, _), do: map

  # ── let Mimi handle it all ─────────────────────────────────────────────────

  @doc """
  LET MIMI HANDLE IT ALL (owner, Sep 17 2026). A SHORTCUT, not a mode: it
  turns every automatic job on in one call and stores nothing of its own, so
  the per-job switches stay the one truth and the host can take any single job
  back afterwards. "Extremely fluid" was the brief — full control, all Mimi,
  and anything between are the same switches in different positions.

  What it turns on:

    * every act family, including the change notice and the bring-list
      reminders (see @act_families);
    * the asks to people who haven't answered – resumed if the host paused
      them, like every job of Mimi's own below (they are not an act family);
    * "let Mimi shape the page", add and tidy — only when `owner?`, because the
      page is the owner's (co-hosts get everything else);
    * and every job the host had PAUSED that is Mimi's own (the watchers, the
      countdown, the room, the page's automations) — a paused job cannot act.
      Never the host's own alerts, and never the news of what guests did:
      those are the host's, not Mimi's.

  What it cannot touch, by the verb table: moving the date or the details
  (the host's own facts), and Run it again (a new event, not this one).
  """
  def handle_all(build, opts \\ []) do
    owner? = Keyword.get(opts, :owner?, true)

    act = @act_families |> Map.new(&{&1, true}) |> Map.put("on", true)
    params = %{"act" => act}
    params = if owner?, do: Map.put(params, "shape", %{"on" => true, "add" => true, "tidy" => true}), else: params

    {:ok, _} = set(build, params)
    resume_mimis_jobs(build)
    {:ok, settings_for(build)}
  end

  defp resume_mimis_jobs(build) do
    build
    |> Autogenesis.Running.list()
    |> Enum.filter(&(&1.kind in [:watch, :arc, :room, :automation] and &1.pausable and not &1.enabled))
    |> Enum.each(&Autogenesis.Running.set_enabled(build, &1.id, true))
  rescue
    e -> Logger.warning("Manager.handle_all: resuming jobs failed (#{Exception.message(e)})")
  end

  @doc """
  WHAT GUESTS MAY GET FROM MIMI, for the "Let Mimi handle it all" preview: the
  messages the switch would let her send by herself, in the words she would
  use on THIS event (`Words.for_row/2`, the same source the desk's words sheet
  and the senders read). The change notice and the bring-list reminder are
  written per case, so those two are described rather than quoted.
  """
  def handle_all_preview(build) do
    rows = [
      {"watch:maybes", "People still saying maybe"},
      {"watch:coverage", "Something on the bring list nobody took"},
      {"watch:transport", "People who need a lift"},
      {"watch:asks", "People who haven't answered one of your questions"},
      {"watch:guests", "People bringing guests without names"},
      {"watch:weather", "Bad weather on the day"},
      {"watch:waitlist", "A spot opening for someone waiting"},
      {"watch:questions", "A question you've already answered"}
    ]

    quoted =
      Enum.flat_map(rows, fn {row, title} ->
        case Autogenesis.Words.for_row(build, row) do
          [%{} = m | _] -> [%{"row" => row, "title" => title, "text" => m["preview"] || m["text"]}]
          _ -> []
        end
      end)

    quoted ++
      [
        %{
          "row" => "watch:announce",
          "title" => "When you change the day, time or place",
          "text" => "A short note to everyone saying what changed, sent a few minutes after your last edit."
        },
        %{
          "row" => "watch:roundup",
          "title" => "The day before",
          "text" => "The plan for tomorrow to everyone coming – when, where and what's still needed."
        },
        %{
          "row" => "watch:nudge",
          "title" => "People who took something on",
          "text" => "A private reminder to each of them, with what they said they'd bring."
        }
      ] ++
      # SCREENING sends guests nothing – listed so the host knows the switch
      # also lets Mimi keep things out of the event.
      if(Autogenesis.Screening.available?(build),
        do: [
          %{
            "row" => "watch:screen",
            "title" => "Moderate content",
            "text" => "Nothing is sent. Mimi keeps photos, messages and entries that aren't okay out of the event, and tells you why."
          }
        ],
        else: []
      )
  rescue
    e ->
      Logger.warning("Manager.handle_all_preview failed: #{Exception.message(e)}")
      []
  end

  @doc "Is this family handed to Mimi (the master switch AND the family)?"
  def acts?(settings, family) when family in @act_families do
    act = settings["act"] || %{}
    act["on"] == true and act[family] == true
  end

  def acts?(_, _), do: false

  @doc """
  `acts?/2` off the stored switch row alone, for a hot path that must not pay
  for `settings_for/1` (which also reads Care and the log) — the
  screening check runs on every guest message.
  """
  def handed_over?(%{id: id}, family) when is_integer(id) and family in @act_families do
    case Sandbox.Store.get_raw(id, @settings_key, nil) do
      %{"act" => %{"on" => true} = act} -> act[family] == true
      _ -> false
    end
  rescue
    _ -> false
  end

  def handed_over?(_, _), do: false

  @doc "Is this kind of page change handed to Mimi?"
  def shapes?(settings, kind) when kind in @shape_kinds do
    shape = settings["shape"] || %{}
    shape["on"] == true and shape[kind] == true
  end

  def shapes?(_, _), do: false

  # ── verbs ──────────────────────────────────────────────────────────────────

  @doc """
  Run a verb as the platform, in owner context. `args` is the proposal's
  args map (strings). Returns {:ok, summary} | {:error, reason}. Every run
  is logged as a "manager" AutomationLog entry the desk shows.
  """
  def run(build, verb, args, opts \\ [])

  def run(%{} = build, verb, args, opts) when is_binary(verb) and is_map(args) do
    if Map.has_key?(@verbs, verb) do
      case do_run(build, verb, args) do
        {:ok, summary} ->
          log(
            build,
            verb,
            summary,
            Keyword.get(opts, :concern),
            Keyword.get(opts, :auto, false),
            Keyword.get(opts, :measure),
            Keyword.get(opts, :notify, true)
          )
          {:ok, summary}

        other ->
          other
      end
    else
      {:error, :unknown_verb}
    end
  rescue
    e ->
      Logger.warning("Manager.run #{verb} failed for build #{build.id}: #{Exception.message(e)}")
      {:error, :failed}
  end

  def run(_, _, _, _), do: {:error, :bad_args}

  # TO NAMED PEOPLE (ASSISTANT-BLUEPRINT §3.2): the asks and guests jobs
  # address exactly the people who owe the host something. The keys arrive
  # with the proposal and are RE-CHECKED against the roster here, like
  # `nudge_send`'s: "send this to these keys" must never reach somebody who is
  # not on this event.
  defp do_run(build, "send_blast", %{"text" => text, "keys" => [_ | _] = keys} = args) when is_binary(text) and text != "" do
    roster = roster_keys(build.id)

    case Enum.filter(keys, &(is_binary(&1) and MapSet.member?(roster, &1))) do
      [] ->
        {:error, :nobody_to_remind}

      targets ->
        ActionExecutor.execute(
          %{
            "type" => "notify_all",
            "message" => text,
            "audience" => "everyone",
            "only_keys" => targets,
            "subject" => args["subject"] || "#{build.title} – from #{host_name(build)} (sent by Mimi)",
            "written_by" => args["written_by"],
            "broadcast_id" => args["broadcast_id"]
          },
          %{},
          context(build)
        )

        {:ok, "Sent to #{length(targets)} #{if length(targets) == 1, do: "person", else: "people"}: “#{String.slice(text, 0, 80)}”"}
    end
  end

  defp do_run(build, "send_blast", %{"text" => text} = args) when is_binary(text) and text != "" do
    # One list with the executor and the composer (Rsvps.blast_audiences/0). An
    # audience off it sends nothing – it used to become everyone.
    case Rsvps.blast_audience(args["audience"]) do
      :unknown ->
        {:error, :bad_args}

      {:ok, audience} ->
        subject = args["subject"] || "#{build.title} – from #{host_name(build)} (sent by Mimi)"

        ActionExecutor.execute(
          %{
            "type" => "notify_all",
            "message" => text,
            "audience" => audience,
            "subject" => subject,
            # PASSED THROUGH, never assumed: this verb runs from three doors —
            # Care's sweep, a desk row's "Do it", and a host's own composer — and
            # only the caller knows whose words these are.
            "written_by" => args["written_by"],
            # A host's desk send carries an id so it can be corrected later
            # (SentMessages); Care's sweep sends none.
            "broadcast_id" => args["broadcast_id"]
          },
          %{},
          context(build)
        )

        {:ok, "Sent to #{audience_word(audience)}: “#{String.slice(text, 0, 80)}”"}
    end
  end

  defp do_run(build, "post_chat", %{"text" => text}) when is_binary(text) and text != "" do
    case Autogenesis.BuildMessages.post_as_mimi(build.id, text) do
      {:ok, _} -> {:ok, "Posted in the chat: “#{String.slice(text, 0, 80)}”"}
      _ -> {:error, :chat_failed}
    end
  end

  # The answer lands on the row the question came in on. Everything that makes
  # this safe is in `Autogenesis.Questions`: the collection must belong to a
  # QABox on this page, the patch is the same one the owner's own tap makes,
  # and the write goes through StateServer so every open page repaints.
  defp do_run(build, "answer_question", %{"collection" => coll, "id" => id, "text" => text})
       when is_binary(coll) and is_binary(text) do
    case Autogenesis.Questions.answer(build, coll, id, text) do
      :ok -> {:ok, "Answered on the page: “#{String.slice(text, 0, 80)}”"}
      {:error, reason} when is_atom(reason) -> {:error, reason}
      _ -> {:error, :failed}
    end
  end

  defp do_run(build, "reply_private", %{"key" => key, "text" => text} = args)
       when is_binary(key) and is_binary(text) and text != "" do
    # The host who ran it, when a door said so (the desk does); the owner
    # otherwise, which is who Mimi's own drafts belong to. A private answer
    # carries its author's name to the guest, so a co-host's words must not
    # arrive signed by somebody else.
    by =
      case args["acting_host_id"] do
        id when is_integer(id) -> id
        _ -> build.owner_id
      end

    case Autogenesis.HostMessages.reply(build, by, key, text) do
      # Who it went to (WALK-LOG journey 3): two answers on one topic read as
      # duplicates in Done without the name.
      {:ok, _} ->
        case args["name"] do
          n when is_binary(n) and n != "" -> {:ok, "Answered #{n}: “#{String.slice(text, 0, 80)}”"}
          _ -> {:ok, "Answered: “#{String.slice(text, 0, 80)}”"}
        end

      {:error, msg} when is_binary(msg) -> {:error, msg}
      _ -> {:error, :failed}
    end
  end

  defp do_run(build, "rsvp_close", _args) do
    with {:ok, updated} <- Rsvps.set_closed(build.id, true) do
      broadcast(build.id, {:details_changed, updated})
      {:ok, "Closed RSVPs"}
    end
  end

  defp do_run(build, "rsvp_open", _args) do
    with {:ok, updated} <- Rsvps.set_closed(build.id, false) do
      broadcast(build.id, {:details_changed, updated})
      {:ok, "Reopened RSVPs"}
    end
  end

  # The first person in line takes the open seat (the host's "Let them in").
  #
  # DAYS-AND-SLOTS-PLAN §A2: the first person in line who CAN come in now –
  # somebody waiting for a day with its own limit gets in on the days that
  # have room (`DayCapacity.admissible/3`), added to any they already hold.
  #
  # MANUAL-LIFECYCLE-AUDIT F86 (Journey 67): `key` names ONE person – the
  # waiting card's "Let them in" on that person's row. It answered Going for
  # them, which left somebody already going on other days still waiting for
  # the full one. Now the card comes here, held to that person's row, so it
  # admits on the day they wait for, under the same room check and wait
  # cleanup as the desk – and never lets in somebody else.
  defp do_run(build, "admit_next", args) do
    ast = decode(build.raw_code)
    coll = Rsvps.waitlist_collection(ast)
    rows = if coll, do: Rsvps.waitlist_rows(build.id, coll), else: []

    rows =
      case args do
        %{"key" => k} when is_binary(k) and k != "" ->
          Enum.filter(rows, &(to_string(&1["customer_token"] || &1["created_by"] || "") == k))

        _ ->
          rows
      end

    cond do
      rows == [] or Enum.all?(rows, &(to_string(&1["customer_token"] || &1["created_by"] || "") == "")) ->
        {:error, :no_one_waiting}

      true ->
        case Autogenesis.DayCapacity.admissible(build, ast, rows) do
          nil when is_map_key(args, "key") ->
            {:error, "No room for them yet – raise the limit first."}

          nil ->
            {:error, :full}

          {row, days} = pick ->
            with {:ok, key} <- Autogenesis.DayCapacity.admit(build, ast, pick) do
              Rsvps.mirror_headcount(Sandbox.get_build!(build.id), ["internal"])
              broadcast(build.id, {:rsvp_changed, build.id})
              # Offered the spot under the chip-in gate: they are told what to
              # send, the email every held Going gets, not "you're in".
              held? = Autogenesis.Payment.waiting_on_it?(build, Rsvps.get(build.id, key))
              if held?, do: Autogenesis.GuestConfirm.send(build, key, "chip_in"), else: notify_admitted(build, key)

              if days != [],
                do: Autogenesis.Funnel.track("waitlist_day_admitted", %{build_id: build.id, props: %{"days" => length(days)}})

              on = if days == [], do: "", else: " for " <> Enum.map_join(days, ", ", &Autogenesis.PerDay.label(build, &1))
              if held?,
                do: {:ok, "Offered #{row["name"] || "the next person"} the open spot#{on} – theirs once their chip-in arrives"},
                else: {:ok, "Let #{row["name"] || "the next person"} in off the waitlist#{on}"}
            end
        end
    end
  end

  # WHAT MIMI MAY WRITE is `details_fields/0` minus the two that are not
  # details at all:
  #
  #   * `rsvp_closed` has its own switch (rsvp_close / rsvp_open).
  #   * `retro` (PAST-PLAN §4) is a DECLARATION about what this event IS, made
  #     once on the create sheet's past-event door. Flipping it changes who the
  #     platform says was there — the guest list becomes the attendance record
  #     instead of the RSVP — and that is not a detail the manager should be
  #     able to decide. The changeset already refuses it on an event that has
  #     not happened; this refuses it on one that has.
  #
  # Both are subtracted HERE rather than left out of `details_fields/0`,
  # because that list is also what the changeset casts and what the host's own
  # Event details sheet writes through.
  defp do_run(build, "set_event_details", %{"details" => details}) when is_map(details) do
    #   * outcome_floor is the line under which the host has said the event is
    #     OFF. A manager that can move it can decide the event's fate by moving
    #     the goalposts -- lower it and nothing is ever cancelled, raise it and
    #     everything is. Same reasoning that keeps `set_when` off the automatic
    #     list: everything hangs from it.
    #   * memory_public puts who came on strangers' screens once it is over
    #     (PUBLIC-MEMORIES-PLAN). A privacy call about the guests is the
    #     host's to make with a tap, never Mimi's to make alone.
    #
    # share_with "everyone" (PUBLIC-PAGE-PLAN) is NOT subtracted: this verb is
    # auto: false, so it only ever runs on a host's tap, and the desk's "Put
    # it on your public page" row IS that tap (`Watchers.public_page/3`).
    allowed =
      Enum.map(Autogenesis.Sandbox.Build.details_fields(), &Atom.to_string/1) --
        ["rsvp_closed", "retro", "outcome_floor", "memory_public"]

    with {:ok, updated} <- Sandbox.set_event_details(build.id, Map.take(details, allowed)),
         :ok <- Autogenesis.EventDetails.settle(build, updated, build.owner_id) do
      if Map.get(build, :photo_approval) != updated.photo_approval,
        do: broadcast(build.id, {:media_gate_changed, updated})

      broadcast(build.id, {:details_changed, updated})
      AutogenesisWeb.BuildChannel.Hosting.track_details_save(build, updated, build.owner_id, "desk")
      if Map.has_key?(details, "location"), do: Autogenesis.GroupPicks.sync(build.id, build.owner_id)
      if Map.get(details, "share_with") == "everyone",
        do: {:ok, "It's on your public page and your website now."},
        else: {:ok, "Updated the details: #{details |> Map.keys() |> Enum.join(", ")}"}
    else
      :error -> {:error, "Couldn't turn photo approval on just now – nothing changed."}
      other -> other
    end
  end

  # THE FLOOR (scenario: "it only runs if six of us commit", "the house is
  # £800"). Records the call-off and tells the guests, in that order, because
  # `Announce` reads the build and must see it already off.
  #
  # Nothing here decides ANYTHING: the watcher decided, off facts the host
  # declared. This is the hands.
  defp do_run(build, "call_off", args) do
    reason = args["reason"] || args[:reason]

    case Sandbox.set_cancelled(build.id, true, reason) do
      {:ok, updated} ->
        # The comment above always said "and tells the guests" and the reply
        # below always claimed it — but nothing here sent anything, so a
        # call-off Mimi made by herself left every guest holding a live event.
        # The same notice the host's own cancel sends (`cancel_event`), which
        # also posts it to the room.
        told? = match?({:ok, _}, Autogenesis.Announce.send_cancelled(updated, reason))
        broadcast(build.id, {:details_changed, updated})

        {:ok,
         if(told?,
           do: "Called it off. Everyone on the event has been told.",
           else: "Called it off – but couldn't tell everyone, so let them know yourself."
         )}

      {:error, e} ->
        {:error, "Could not call it off: #{inspect(e)}"}
    end
  end

  # SKELETON §7 had `Reuse.fork/3` with no way for a host to reach it. The
  # new event carries the page, the details and the shape and none of the
  # history — deliberately including the date, so it lands on the rail as an
  # undated event waiting to be told when. Nothing is destroyed: `reset/2`
  # is the destructive twin and is NOT a verb, because the manager should
  # never be able to empty an event's guest list.
  #
  # RUN-IT-AGAIN: `args` carries the host's pick from the confirm — "people"
  # and, optionally, "lifecycle"/"lifecycle_param" — the same three keys
  # `fork_event` accepts, so the two doors cannot take different options.
  defp do_run(build, "reuse_fork", args) do
    opts = args |> Map.take(Autogenesis.Reuse.fork_options()) |> Map.put("door", "desk")

    case Autogenesis.Reuse.fork_with(build, build.owner_id, opts) do
      {:ok, new_build, people} ->
        broadcast(new_build.id, {:details_changed, new_build})

        invited =
          case {people.invited, Map.get(people, :waiting, 0)} do
            {_, 1} -> " – 1 person is invited when you set the date"
            {_, n} when n > 1 -> " – #{n} people are invited when you set the date"
            {0, _} -> ""
            {1, _} -> " – 1 person invited"
            {n, _} -> " – #{n} people invited"
          end

        # Only when it IS waiting: a series keeps its cadence and a copy given
        # a new date already has one.
        waiting =
          if new_build.lifecycle == "tbd" or
               (new_build.lifecycle in [nil, "dated"] and new_build.lifecycle_param in [nil, ""]),
             do: ", waiting for a date",
             else: ""
        {:ok, "Started another #{new_build.title} – it's on your events#{waiting}#{invited}"}

      {:error, reason} when is_binary(reason) ->
        {:error, :failed}

      _ ->
        {:error, :failed}
    end
  end

  # ANNOUNCE-PLAN §1. `message` is the host's own words when they edited the
  # draft on the way through; nil takes the drafted line. Sending marks the
  # audience told, which is what stops the desk row and the save confirm from
  # both delivering the same notice.
  defp do_run(build, "announce_send", args) do
    case Autogenesis.Announce.send_notice(build, args["message"]) do
      {:ok, summary} ->
        broadcast(build.id, {:details_changed, Sandbox.get_build!(build.id)})
        {:ok, summary}

      {:error, :nothing_to_tell} ->
        {:error, :nothing_to_tell}

      _ ->
        {:error, :failed}
    end
  end

  # GOOD-CASE §2. `people` is [%{"key", "name", "text"}] — one set of words
  # per person, because there is no one message here: each recipient hears
  # about their own commitment and nobody else's.
  #
  # THE KEYS ARE RE-CHECKED AGAINST THE ROSTER. They arrive from the client
  # (the desk row carries the proposal's args back), and "send this text to
  # this member key" is exactly the shape that must never be able to address
  # somebody who is not on this event. `notify_contact` already resolves
  # participants of this build only; the account path does not, so the check
  # happens here for both.
  defp do_run(build, "nudge_send", %{"people" => people}) when is_list(people) do
    roster = roster_keys(build.id)
    # The reminders are the watcher's drafts – Mimi's words, whoever tapped –
    # so they carry her signature, and her introduction on a first contact.
    intro = Autogenesis.MimiIntro.plan(build, "mimi")

    sent =
      people
      |> Enum.filter(fn
        %{"key" => k, "text" => t} ->
          is_binary(k) and is_binary(t) and String.trim(t) != "" and MapSet.member?(roster, k)

        _ ->
          false
      end)
      |> Enum.map(fn %{"key" => k, "text" => t} = p ->
        nudge_one(build, k, t, intro)
        Map.get(p, "name") || "someone"
      end)

    case sent do
      [] -> {:error, :nobody_to_remind}
      [one] -> {:ok, "Reminded #{one} what they're on"}
      names -> {:ok, "Reminded #{length(names)} people what they're on: #{Enum.join(names, ", ")}"}
    end
  end

  defp do_run(build, "set_when", args) do
    # `ends_on` and `deadline` too: extending a series and moving a goal's
    # deadline are the same "when" the Settings sheet writes (TIME-SHAPE-PLAN).
    when_args = Map.take(args, ["date", "cadence", "next_date", "ends_on", "deadline"])

    # MULTIDAY-PLAN §1: a dated event's last day is checked by the same rule
    # Settings and Ask Mimi use before anything is written.
    refusal =
      if build.lifecycle == "dated",
        do: Autogenesis.FactChange.last_day_refusal(build, when_args, Autogenesis.FactChange.owner_today(build))

    with nil <- refusal,
         {:ok, updated} <- Sandbox.set_when(build.id, when_args) do
      broadcast(build.id, {:lifecycle_changed, updated})

      Autogenesis.FactChange.track(
        "fact_change_applied",
        build,
        build.owner_id,
        when_args,
        Map.merge(%{"door" => "desk"}, Autogenesis.FactChange.last_day_props(build, updated, when_args))
      )

      Autogenesis.GroupPicks.sync(build.id, build.owner_id)
      {:ok, set_when_summary(updated, args)}
    else
      msg when is_binary(msg) -> {:error, msg}
      other -> other
    end
  end

  # SAY WHAT IT IS NOW. "Set when it happens" is true of every branch of this
  # verb and tells a host who just moved a date nothing about whether it
  # landed on the day they picked — and the confirm they tapped named that day
  # ("Move it to Saturday, Nov 21?"), so the answer has to name it too. Same
  # formatter as the confirm, deliberately (ShareCopy.day_phrase/1).
  #
  # MULTIDAY-PLAN §1: an event that runs several days says its span ("Moved
  # to Fri, Oct 3 – Sun, Oct 5"), and a changed last day says that.
  defp set_when_summary(updated, args) do
    range = if Autogenesis.Occurrence.multi_day?(updated), do: Autogenesis.Occurrence.range_words(updated)
    end_only? = updated.lifecycle == "dated" and Map.has_key?(args, "ends_on") and not Map.has_key?(args, "date")

    case Autogenesis.ShareCopy.day_phrase(Autogenesis.Occurrence.next_iso(updated)) do
      nil ->
        "Set when it happens"

      _phrase when end_only? ->
        if range, do: "Now runs #{range}", else: "Now one day"

      _phrase when is_binary(range) ->
        "Moved to #{range}"

      phrase ->
        if Map.has_key?(args, "next_date"),
          do: "This round moves to #{phrase}",
          else: "Moved to #{phrase}"
    end
  end

  defp do_run(_build, _verb, _args), do: {:error, :bad_args}

  defp context(build) do
    %{
      "caller_id" => build.owner_id,
      "build_id" => build.id,
      "is_owner" => true,
      "automation" => true,
      "suppress_triggers" => true,
      "source" => "manager"
    }
  end

  # THROUGH THE ONE DOOR that also tells the event's alerts and Mimi's own
  # lane that something moved (`Components.broadcast_build/2`). A raw PubSub
  # broadcast here meant Mimi's own acts – letting someone in, closing RSVPs,
  # moving the date – were invisible to both until the next poll.
  defp broadcast(build_id, msg), do: AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, msg)

  # Everybody this event can legitimately address, in the unified key space
  # $context.caller_id uses: an account id as a string, or a joined guest's
  # token. Deliberately the ROSTER and not the RSVP list — somebody can claim
  # a dish before they answer, and a reminder is exactly what they need.
  defp roster_keys(build_id) do
    accounts = Sandbox.audience_user_ids(build_id) |> Enum.map(&to_string/1)
    guests = Autogenesis.Participants.list_joined(build_id) |> Enum.map(& &1.token)

    MapSet.new(accounts ++ guests)
  rescue
    _ -> MapSet.new()
  end

  # One person, whichever way the platform can reach them: an account gets the
  # ordinary push, a guest gets the participant email with their rejoin link
  # and unsubscribe. Same fork as `notify_admitted/2`, which is the only other
  # place the platform speaks to one named person about an event.
  defp nudge_one(build, member_key, text, intro) do
    stamped = Autogenesis.Attribution.stamp(text, "mimi", build)
    {dressed, introduced?} = Autogenesis.MimiIntro.dress(stamped, intro, member_key)

    case Integer.parse(member_key) do
      {uid, ""} ->
        data = Autogenesis.MimiIntro.data(%{"kind" => "nudge", "open" => "event"}, "mimi", introduced?)
        HostNotify.user(uid, build, dressed, data)
        if introduced?, do: Autogenesis.MimiIntro.record(intro, [member_key], "app")

      _ ->
        ActionExecutor.execute(
          %{
            "type" => "notify_contact",
            "to_token" => member_key,
            "message" => dressed,
            "subject" => "#{event_subject_prefix(build)}#{String.slice(stamped, 0, 80)}"
          },
          %{},
          context(build)
        )

        if introduced?, do: Autogenesis.MimiIntro.record(intro, [member_key], "email")
    end

    :ok
  rescue
    _ -> :ok
  end

  # WORDS-PLAN: ONE sentence for both doors, in this event's words. The push
  # and the email used to differ by a "!", and the email carried no sign of
  # whose words they were — so it is stamped the way every other Mimi line is.
  defp notify_admitted(build, member_key) do
    # UX-AUDIT-2 L3: the when and the where, from the same facts every
    # confirmation reads.
    line = Autogenesis.Words.text(build, "waitlist.admitted", Autogenesis.GuestConfirm.fact_vars(build))

    case Integer.parse(member_key) do
      {uid, ""} ->
        # The push is the same sentence as the email, so it is signed the same way.
        intro = Autogenesis.MimiIntro.plan(build, "mimi")
        stamped = Autogenesis.Attribution.stamp(line, "mimi", build)
        {text, introduced?} = Autogenesis.MimiIntro.dress(stamped, intro, member_key)
        HostNotify.user(uid, build, text, Autogenesis.MimiIntro.data(%{"kind" => "waitlist_let_in"}, "mimi", introduced?))
        if introduced?, do: Autogenesis.MimiIntro.record(intro, [member_key], "app")

      _ ->
        # WHO IS MIMI: this email is stamped as Mimi's, so it can be her first
        # contact with this guest. Dressed HERE rather than in notify_contact,
        # which a generated page may dispatch and must not be able to declare.
        intro = Autogenesis.MimiIntro.plan(build, "mimi")
        stamped = Autogenesis.Attribution.stamp(line, "mimi", build)
        {text, introduced?} = Autogenesis.MimiIntro.dress(stamped, intro, member_key)

        # UX-AUDIT-2 L3: the confirmation email – the event's button with their
        # code, the calendar file, Reply-To – carrying Mimi's stamped line. It
        # went through notify_contact, which has none of those.
        Autogenesis.GuestConfirm.send(build, member_key, "admitted", text: text)

        if introduced?, do: Autogenesis.MimiIntro.record(intro, [member_key], "email")
    end

    :ok
  rescue
    _ -> :ok
  end

  # ActionExecutor's own subject prefix for a notify_contact with none: the
  # event's name, or "Mimi: " when it has no usable title.
  defp event_subject_prefix(build) do
    case String.trim(to_string(Map.get(build, :title) || "")) do
      "" -> "Mimi: "
      name -> String.slice(name, 0, 60) <> ": "
    end
  end

  defp audience_word("everyone"), do: "everyone"
  defp audience_word("not_responded"), do: "whoever hasn't answered"
  defp audience_word("coming"), do: "everyone who's coming"
  defp audience_word("unconfirmed"), do: "whoever hasn't said since the date moved"
  defp audience_word("not_voted"), do: "whoever hasn't picked days yet"
  defp audience_word("not_voted_place"), do: "whoever hasn't voted on the place"
  defp audience_word(a), do: a

  # ── the log ("What Mimi did") ──────────────────────────────────────────────

  # CHECKBACK-PLAN §1: `measure` (may be nil — every door but Care's sweep
  # arrives without a brief in hand) says which platform fact this verb was
  # trying to move and what it read then.
  defp log(build, verb, summary, concern, auto?, measure, notify?) do
    Autogenesis.AutomationLog.record("manager", %{
      build_id: build.id,
      user_id: build.owner_id,
      detail:
        Map.merge(
          %{"verb" => verb, "summary" => summary, "concern" => concern, "auto" => auto?},
          measure || %{}
        )
    })

    # `notify?` is false for a send from the queue: the host had the heads-up
    # before it went, and it is in Done after. A second push says nothing new.
    if auto? and notify? do
      HostNotify.hosts(build, "Mimi: #{summary}", %{"kind" => "manager_acted", "open" => "desk", "verb" => verb})
    end
  rescue
    _ -> :ok
  end

  @doc """
  The desk's "What Mimi did".

  RUNNING-PLAN §1b: this used to read three of AutomationLog's nineteen kinds
  — manager, care and manager_shape — so the panel that claimed to say what ran
  omitted every scheduled action, every rule fire, every due-date reminder and
  the countdown itself. It now delegates to the ONE complete history, which
  also labels each entry with the row in "Runs by itself" that produced it.
  """
  def recent_log(build_id) when is_integer(build_id), do: Autogenesis.Running.log(build_id, 8)
  def recent_log(_), do: []

  defp decode(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode(_), do: %{}

  defp host_name(build) do
    case Autogenesis.Repo.get(Autogenesis.Accounts.User, build.owner_id) do
      %Autogenesis.Accounts.User{} = u -> Autogenesis.Accounts.User.signature_name(u)
      _ -> "the host"
    end
  rescue
    _ -> "the host"
  end
end
