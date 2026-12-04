defmodule Autogenesis.Workers.AdditionRunner do
  @moduledoc """
  ONE-PASS — ONE accepted addition, start to finish, off the host's clock.

  The lane that makes the other three pieces do something:

      claim (the channel, before this job)
        -> ScopedEdit.attempt_fragment/3 with PendingAdds.taken/2
        -> PendingAdds.record_names/3
        -> ScopedEdit.apply_fragment/2 against the tree AS IT IS NOW
        -> PendingAdds.landed/2, or failed/3

  The host is not waiting on any of it. They fill the form, restyle, edit copy
  and share the link while this runs, and the block appears when it appears.

  ## Why the re-read between planning and applying

  Planning is an LLM call and takes seconds. In that time a SIBLING addition
  may have landed, so the document this fragment was planned against is not
  the document it must be spliced into. So the build row is read again, and the
  fragment is applied to what is there now — which is the whole reason
  `apply_fragment/2` exists as its own step.

  ## Why a collision re-plans instead of failing

  Two additions planned in the same second cannot see each other's names:
  `taken/2` only knows names that have already been recorded, and neither had
  been. The loser's splice escalates on the collision, and escalating is the
  safe outcome but a silent one — the host accepted something and would get
  nothing. So it plans ONCE more, and by then the sibling's names ARE recorded,
  so the second plan routes around them. One retry, not a loop: if it collides
  twice the request is not a naming race, it is something else, and the host
  should see the failure rather than a job quietly spending tokens.

  ## Where it lands (AI-DOOR-PLAN, Sep 22 2026)

  NOTHING ON THE PAGE IS LIVE UNTIL SAVED (owner, Sep 24 2026 – UX-AUDIT-11;
  until then it was "once guests have the event"). The block this lane adds
  carries words the planner wrote, and guests only ever get words the host
  approved. So the target is decided AT LANDING (`GuestsHaveIt.target/2`):

    * `:draft` – every add the host accepted. Planned against and spliced
      into the DRAFT, and the desk keeps a row naming it until they save or
      discard.
    * `:live` – Mimi's own add under "let Mimi shape the page" (the host's
      standing consent) with no draft open, or an add the host let through on
      leaving edit mode. Lands on the page, "Added … · Undo", as it always did.

  ## Why max_attempts is 1

  A retry is a PRODUCT surface here, not an Oban concern. By the time anything
  can fail, the planning call is usually already paid for, and re-running would
  re-spend it for a failure that is normally deterministic — the same reasoning
  `Builds.handle_build_crash/7` applies to generation. So any failure is
  recorded on the pending record, the host sees "that didn't work" with a
  retry, and the retry is their tap.
  """

  use Oban.Worker, queue: :additions, max_attempts: 1

  require Logger

  alias Autogenesis.{Builds, PendingAdds, Sandbox, ScopedEdit}

  # One extra plan when the splice hits a name a sibling took. See the
  # moduledoc for why one and not more.
  @max_replans 1

  @doc """
  START ONE ADDITION: claim the pending record and queue the job. The one way
  in, for both doors — the host's tap (`accept_addition`, which checks the
  owner and the quota first) and Mimi's own add under "let Mimi shape the page"
  (`Care.act/4`, `auto: true`).

  THE DESK'S ADDS HAPPEN IN THE BACKGROUND (owner, Sep 17 2026). Mimi's
  automatic add used to run the full evolve; it runs this lane now, so it
  shows on the desk while it builds, lands without replanning the page, and
  its "What Mimi did" Undo takes out exactly that block.

  Returns `{:ok, record}`, `{:error, :unknown_card}` or `{:error, :busy}`.
  """
  def start(build, card_id, owner_id, opts \\ []) do
    auto? = Keyword.get(opts, :auto, false) == true

    cond do
      is_nil(Autogenesis.Shape.card(card_id)) ->
        {:error, :unknown_card}

      PendingAdds.in_flight(build.id) >= PendingAdds.max_in_flight() ->
        {:error, :busy}

      true ->
        card = Autogenesis.Shape.card(card_id)

        # A THEMED IDEA builds what it said (Sep 23 2026): the event's stored
        # media idea for this card carries the title the host tapped and the
        # request naming the theme ("…the Studio Ghibli soundtrack…"). Read
        # from the ROW, never from the client – the same rule as the card's
        # own prompt. Every other card, and every older event, is unchanged.
        {label, prompt} =
          case Autogenesis.IdeasPass.media_for(build, card_id) do
            %{"title" => t, "request" => r} -> {t, r}
            _ -> {card.title, card.prompt}
          end

        case PendingAdds.claim(build.id, label, card_id, auto: auto?) do
          {:ok, record} ->
            %{
              "build_id" => build.id,
              "pending_id" => record["id"],
              "prompt" => prompt,
              "owner_id" => owner_id || build.owner_id,
              # WALK-LOG journey 7: an idea that changes what is there skips
              # the add lane, which can only insert (CapabilityCards).
              "change" => Autogenesis.CapabilityCards.changes_page?(card_id)
            }
            |> __MODULE__.new()
            |> Oban.insert()

            broadcast_pending(build.id)
            {:ok, record}

          _ ->
            {:error, :store_failed}
        end
    end
  end

  @doc """
  AI-DOOR-PLAN step 5 — ONE SENTENCE, SEVERAL ADDS. Each of `additions`
  (`%{"request", "label"}`, from intake) becomes its own add on this queue:
  the request is the planner's prompt, the label is what the host sees while
  it builds, and `phase_tab` puts it in the phase they were looking at. The
  caller has already checked they all fit (`AI.fan_out/3`). Returns how many
  started.
  """
  def start_requests(build, additions, owner_id, opts \\ []) do
    tab = Autogenesis.EventPages.tab(Keyword.get(opts, :phase_tab))

    started =
      Enum.count(additions, fn %{"request" => request, "label" => label} ->
        case PendingAdds.claim(build.id, label, nil) do
          {:ok, record} ->
            %{
              "build_id" => build.id,
              "pending_id" => record["id"],
              "prompt" => request,
              "owner_id" => owner_id || build.owner_id,
              "phase_tab" => tab
            }
            |> __MODULE__.new()
            |> Oban.insert()

            true

          _ ->
            false
        end
      end)

    broadcast_pending(build.id)

    Autogenesis.Funnel.track("adds_fanned_out", %{
      user_id: owner_id || build.owner_id,
      build_id: build.id,
      props: %{"count" => started, "asked" => length(additions), "tab" => tab || "page"}
    })

    started
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"build_id" => build_id, "pending_id" => pending_id} = args}) do
    prompt = args["prompt"]
    owner_id = args["owner_id"]
    # AI-DOOR-PLAN: the phase tab an edit-box add came from (nil otherwise).
    Process.put(:addition_phase_tab, Autogenesis.EventPages.tab(args["phase_tab"]))

    cond do
      not (is_binary(prompt) and String.trim(prompt) != "") ->
        fail(build_id, pending_id, "no prompt")

      is_nil(PendingAdds.get(build_id, pending_id)) ->
        # The host dismissed it, or a retry superseded it, while this sat in the
        # queue. Nothing to do and nothing to report.
        Logger.info("addition #{pending_id}: record gone before the run — dropping")
        :ok

      # An idea that changes what is there: no add-lane plan, which could
      # never splice it – the small-change rungs straight away.
      args["change"] == true ->
        escalate(build_id, pending_id, prompt, "changes what is there", :change)

      true ->
        run(build_id, pending_id, prompt, owner_id, 0)
    end
  end

  def perform(%Oban.Job{args: args}) do
    Logger.warning("AdditionRunner: unusable args #{inspect(Map.keys(args))}")
    :ok
  end

  # THE COST ROW. An addition spends two model calls — the plan and the voice
  # pass — and wrote nothing, because this lane calls `ScopedEdit` directly
  # rather than through `AI.evolve_code`, which is where every other
  # `record_generation_cost/3` lives. ONE-PASS's whole argument was built by
  # querying `generation_costs`, so the lane the plan introduced being absent
  # from that table was the one hole that made the plan unable to check itself.
  #
  # `kind: "addition"` rather than an evolve kind: it IS an evolve in the
  # ladder's terms (`rung: "scoped"` says so, and it persists as a version like
  # any edit), but it is the only one nobody asked for in a sentence, and
  # "what does accepting a suggestion cost" is a question about that lane
  # alone.
  #
  # OUTSIDE the re-plan recursion, so one accepted addition is one row however
  # many times it plans — a second plan is more spend on the same request, not
  # a second request, and `calls` already counts the difference.
  defp run(build_id, pending_id, prompt, owner_id, replans)

  defp run(build_id, pending_id, prompt, owner_id, 0) do
    Autogenesis.AI.Cost.reset_usage()
    Process.put(:gen_rung, "scoped")
    Process.put(:gen_prompt, String.slice(prompt || "", 0, 2000))

    result = do_run(build_id, pending_id, prompt, owner_id, 0)

    # `fail/3` returns `:ok` on purpose, so Oban does not re-run a failure that
    # is normally deterministic — which means the RETURN VALUE cannot say
    # whether this worked. What it recorded can: `fail/3` stamps
    # `:gen_fail_reason`, which is the same key `record_generation_cost/3`
    # already reads for the row's `fail_stage` and `fail_reason`, so the
    # failure is queryable in the same place and the same words as every other
    # lane's.
    Autogenesis.AI.Cost.record_generation_cost(
      build_id,
      "addition",
      Process.get(:gen_fail_reason) == nil
    )

    result
  end

  defp run(build_id, pending_id, prompt, owner_id, replans),
    do: do_run(build_id, pending_id, prompt, owner_id, replans)

  defp do_run(build_id, pending_id, prompt, owner_id, replans) do
    build = Sandbox.get_build!(build_id)
    record = PendingAdds.get(build_id, pending_id) || %{}
    # AI-DOOR-PLAN: where this lands – see "Where it lands" in the moduledoc.
    target =
      Autogenesis.GuestsHaveIt.target(build_id,
        auto: record["auto"] == true,
        consented: record["live_ok"] == true
      )

    base = base_json(build, target)

    with :approved <- if(still_approved?(build, record), do: :approved, else: :revoked),
         true <- usable_ast?(base),
         {:ok, fragment} <-
           ScopedEdit.attempt_fragment(base, prompt,
             library_actor_id: if(record["auto"] != true && Sandbox.host?(build, owner_id), do: owner_id),
             taken: PendingAdds.taken(build_id, pending_id),
             phase_tab: Process.get(:addition_phase_tab),
             # UX-AUDIT-3 H2: on a series the addition says what of its own
             # state resets each round.
             recurring: build.lifecycle == "recurring"
           ) do
      # ONE LANDING AT A TIME PER EVENT (WALK-LOG journey 7). Plans run in
      # parallel; from the re-read to the write they must not. "Add a
      # schedule for the day and a photo wall for after" fanned out into two
      # adds that both re-read the same draft, both spent seconds in the
      # revoice call, and the second write replaced the first – the schedule
      # was announced as landed and was nowhere. The hoist allocates `_cN`
      # keys from the tree it read, so two landings off one read would also
      # have shared keys.
      landed =
        land_after_rewrite(build_id, fn ->
          # The re-read. See the moduledoc. The draft is re-read too: the host
          # may have kept editing while this was planned.
          current = Sandbox.get_build!(build_id)
          with %{} = live_record <- PendingAdds.get(build_id, pending_id),
               true <- still_approved?(current, live_record) do
            target = Autogenesis.GuestsHaveIt.target(build_id,
              auto: live_record["auto"] == true, consented: live_record["live_ok"] == true)
            current_base = base_json(current, target)
            fragment = hoist_fragment(fragment, current_base) |> revoice_fragment(current)
            PendingAdds.record_names(build_id, pending_id, names_of(fragment))

            case ScopedEdit.apply_fragment(current_base, fragment) do
              {:ok, new_json, summary} ->
                {:done,
                 if(target == :draft,
                   do: land_in_draft(current, pending_id, current_base, new_json, summary, fragment),
                   else: land(current, pending_id, new_json, summary, owner_id, fragment)
                 )}

              :escalate -> :escalate
            end
          else
            nil -> {:done, :ok}
            false -> {:done, fail(build_id, pending_id, "The host turned off automatic additions.")}
          end
        end)

      case landed do
        {:done, result} ->
          result

        :escalate when replans < @max_replans ->
          Logger.info("addition #{pending_id}: splice escalated — re-planning once")
          run(build_id, pending_id, prompt, owner_id, replans + 1)

        :escalate ->
          escalate(build_id, pending_id, prompt, "splice escalated after #{replans} re-plan(s)", :change)
      end
    else
      :revoked -> fail(build_id, pending_id, "The host turned off automatic additions.")
      false -> fail(build_id, pending_id, "no usable page to add to")
      :escalate -> escalate(build_id, pending_id, prompt, "planning escalated", :change)
      other -> fail(build_id, pending_id, "unexpected: #{inspect(other)}")
    end
  rescue
    e ->
      Logger.error("addition #{pending_id} crashed: #{Exception.message(e)}")
      fail(build_id, pending_id, Exception.message(e))
  end

  # A lock per event across the cluster; the same process may take it again.
  # Public because an ask's landing takes the same one (`Builds.run_evolution`):
  # an add and an edit landing off one read would replace each other.
  @doc false
  def with_landing_lock(build_id, fun),
    do: :global.trans({{__MODULE__, :landing, build_id}, self()}, fun, [node() | Node.list()])

  # A WHOLE-PAGE REWRITE OWNS THE PAGE while it runs (`Draft.rewriting?/1`):
  # it answers with a new tree built from the draft it read, so an add landed
  # meanwhile would be replaced. The add waits and lands on the rewritten page
  # instead – it re-reads inside the lock, so it lands on whatever is there.
  # The check is repeated INSIDE the lock because the rewrite marks itself and
  # reads its base inside the same lock: either this landing is in that base,
  # or it sees the mark. Bounded – the mark ages out – so a crashed rewrite
  # delays an add, never strands it.
  @rewrite_poll_ms 2_000
  @rewrite_wait_ms 300_000

  defp land_after_rewrite(build_id, fun, waited \\ 0) do
    cond do
      waited < @rewrite_wait_ms and Autogenesis.Builds.Draft.rewriting?(build_id) ->
        Process.sleep(@rewrite_poll_ms)
        land_after_rewrite(build_id, fun, waited + @rewrite_poll_ms)

      true ->
        case with_landing_lock(build_id, fn ->
               if waited < @rewrite_wait_ms and Autogenesis.Builds.Draft.rewriting?(build_id), do: :rewriting, else: fun.()
             end) do
          :rewriting -> land_after_rewrite(build_id, fun, waited)
          other -> other
        end
    end
  end

  # The document an addition is planned against and spliced into: the live
  # page, or the host's draft (the live page when the draft holds no tree of
  # its own yet – an empty session is the live page).
  defp base_json(build, :draft), do: Autogenesis.Builds.Draft.ast_json(Autogenesis.Builds.Draft.get(build.id)) || build.raw_code
  defp base_json(build, _live), do: build.raw_code

  # AI-DOOR-PLAN — LANDED IN THE DRAFT. Nothing reaches a guest: the tree is
  # staged in the owner's draft (opened if there was none – that is what makes
  # it "waiting in your edits"), the owner's open screens get the draft, and
  # the landing notice says it is waiting rather than live. No Undo record:
  # a draft's own Discard, or editing the block, is how it comes back out,
  # and the desk row stays until the host publishes or discards.
  defp land_in_draft(build, pending_id, base_json, new_json, summary, fragment) do
    record = PendingAdds.get(build.id, pending_id) || %{}
    label = record["label"] || summary || "Something new"

    Autogenesis.Builds.Draft.start(build.id)
    Autogenesis.Builds.Draft.put_ast(build.id, new_json, "addition")
    Autogenesis.Builds.Draft.append_prompt(build.id, "Added #{String.downcase(label)}")
    Autogenesis.Builds.Draft.note_waiting(build.id, label)
    PendingAdds.landed(build.id, pending_id)

    Phoenix.PubSub.broadcast(
      Autogenesis.PubSub,
      "build_#{build.id}",
      {:addition_landed, build.id,
       %{
         "id" => pending_id,
         "label" => label,
         "card" => record["card"],
         "nid" => ScopedEdit.added_root_nid(base_json, new_json, fragment),
         "lane" => "draft"
       }}
    )

    Autogenesis.Funnel.track("addition_landed", %{
      user_id: build.owner_id,
      build_id: build.id,
      props: %{"card" => record["card"] || "", "lane" => "draft", "marked" => false}
    })

    # The owner's open screens take the draft (Keep / Publish are theirs);
    # quiet, because the landing notice above already says what happened.
    Phoenix.PubSub.broadcast(
      Autogenesis.PubSub,
      "build_#{build.id}",
      {:draft_evolved,
       %{
         build: build,
         ast: Jason.decode!(new_json),
         changes: %{"added" => [label], "changed" => [], "removed" => []},
         placed: nil,
         quiet: true
       }}
    )

    broadcast_pending(build.id)
    Logger.info("addition #{pending_id} landed in the draft of build #{build.id}: #{summary}")
    :ok
  end

  # The same success shape as `Builds.publish_draft_quick/3`: persist as a
  # version so the addition is undoable like any other edit, then tell the open
  # page and the launcher.
  #
  # `smoke: :no_llm` for the same reason that path uses it — the diff is a
  # platform-applied fragment that has already cleared `no_new_errors`, so any
  # surviving smoke issue is pre-existing and burning an LLM loop on it would
  # make an addition take 30s for something it did not cause.
  #
  # THE LANDING IS TOLD BEFORE THE PAGE (Sep 17 2026). `addition_landed` goes
  # out ahead of `build_evolved` on the same topic, which keeps its order to the
  # socket: the owner's screen knows which block is new BEFORE the page that
  # contains it arrives, so the render that draws the block is the one that
  # can mark it — no second pass over the tree to find it afterwards.
  defp land(build, pending_id, new_json, summary, owner_id, fragment) do
    user_id = owner_id || build.owner_id
    record = PendingAdds.get(build.id, pending_id) || %{}

    result =
      Builds.persist_evolution(build, new_json, summary || "Added a section", user_id,
        smoke: :no_llm
      )

    PendingAdds.landed(build.id, pending_id)

    announce_landing(build, %{
      "id" => pending_id,
      "label" => record["label"],
      "card" => record["card"],
      "nid" => ScopedEdit.added_root_nid(build.raw_code, new_json, fragment),
      "names" => stringify_names(names_of(fragment)),
      "lane" => "quick",
      "auto" => record["auto"] == true
    })

    if record["auto"] == true, do: note_auto_add(build, pending_id, record)

    Phoenix.PubSub.broadcast(
      Autogenesis.PubSub,
      "build_#{build.id}",
      {:build_evolved, result}
    )

    Phoenix.PubSub.broadcast(
      Autogenesis.PubSub,
      "user_builds_#{build.owner_id}",
      {:evolution_persisted, result}
    )

    broadcast_pending(build.id)
    Logger.info("addition #{pending_id} landed on build #{build.id}: #{summary}")
    :ok
  end

  # A failure is RECORDED, never raised: the record is what the host's retry
  # hangs off, and an Oban error would only re-run a deterministic failure.
  #
  # TWICE, in two places, on purpose. The pending record is what the HOST sees
  # (a row saying "that didn't work" with Try again); `:gen_fail_reason` is
  # what the COST ROW sees, and it is the key every other lane already stamps,
  # so an addition's failures group with theirs rather than needing their own
  # query. `run/5` reads it to decide the row's `success`.
  defp fail(build_id, pending_id, reason) do
    PendingAdds.failed(build_id, pending_id, reason)
    Process.put(:gen_fail_reason, {"addition", reason})
    broadcast_pending(build_id)
    Logger.info("addition #{pending_id} failed on build #{build_id}: #{reason}")
    :ok
  end

  # THE FULL BUILDER RUNS INSTEAD. ScopedEdit's planner is told that escalating
  # "is free and correct – the full builder runs instead and nothing is lost",
  # and for Edit with AI it is. Here it was not: the host accepted a suggestion,
  # the planner judged it bigger than an addition, and the row said "That didn't
  # work" with a Try again that made the same judgement a second time. An
  # escalation is a verdict on the LANE, not on the request, so the card's
  # prompt goes to the ordinary evolve – the way Care's manager adds run.
  #
  # The pending record goes: the evolve has its own progress on the page and
  # its own failure. `source: "platform"` because the prompt is the card's, not
  # words the host typed, so no fact change is read out of it. An open draft
  # session gets the result staged rather than published over it. The cost row
  # still records this lane as not having done the work.
  #
  # THE SAME ENDING (Sep 17 2026): the evolve carries `addition`, so when it
  # lands live the host gets the same "Added … · Undo" as the quick lane
  # (`landed_by_evolve/2`). Staged into an open edit session instead, it has
  # that session's own Keep / Undo and says nothing of its own.
  # WHERE AN IDEA GOES WHEN THE ADD LANE CANNOT TAKE IT (WALK-LOG journey 7).
  # `:change` – the small-change rungs first (a prop splice, then structural
  # ops; cents), and the whole-page builder only when they cannot express it.
  # Before this, every idea the add lane could not splice went straight to
  # the whole-page builder: "Let people react to things" spent $0.89
  # rewriting the page for a change to one list.
  defp escalate(build_id, pending_id, prompt, why, mode) do
    build = Sandbox.get_build!(build_id)

    case PendingAdds.get(build_id, pending_id) do
      nil -> :ok
      record ->
        if still_approved?(build, record) do
          escalate_authoring(build, pending_id, prompt, why, mode, record)
        else
          fail(build_id, pending_id, "The host turned off automatic additions.")
        end
    end
  end

  defp still_approved?(build, %{"auto" => true}) do
    is_nil(build.cancelled_at) and Autogenesis.Manager.shapes?(Autogenesis.Manager.settings_for(build), "add")
  end

  defp still_approved?(_build, _record), do: true

  defp escalate_authoring(build, pending_id, prompt, why, mode, record) do
    build_id = build.id
    card = record["card"]

    PendingAdds.landed(build_id, pending_id)
    broadcast_pending(build_id)

    # Mimi's own add keeps the manager's marks on the full lane, so
    # `note_manager_add/2` logs it and tells the hosts as it always did.
    auto? = record["auto"] == true

    # AI-DOOR-PLAN: the full builder's result waits in the draft on the same
    # rule the quick lane follows. The evolve job only stages into a draft
    # that exists when it lands, so it is opened here, before the job.
    draft? = Autogenesis.GuestsHaveIt.target(build_id, auto: auto?, consented: record["live_ok"] == true) == :draft
    if draft?, do: Autogenesis.Builds.Draft.start(build_id)

    Builds.evolve(build, prompt, %{}, [], [], %{
      source: if(auto?, do: "manager", else: "platform"),
      auto: auto?,
      card: card,
      from_suggestion: true,
      suggestion_text: if(is_binary(card), do: "idea:#{card}"),
      draft: draft?,
      phase_tab: Process.get(:addition_phase_tab),
      addition: %{"id" => pending_id, "label" => record["label"], "card" => card, "auto" => auto?},
      change_only: mode == :change
    })

    Autogenesis.Funnel.track("addition_escalated", %{
      user_id: build.owner_id,
      build_id: build_id,
      props: %{"card" => card || "", "why" => why, "draft" => draft?, "to" => Atom.to_string(mode)}
    })

    Process.put(:gen_fail_reason, {"addition", "#{why} – handed to the edit ladder"})
    Logger.info("addition #{pending_id} escalated on build #{build_id} (#{why}): the edit ladder runs it")
    :ok
  end

  @doc """
  Tell every open page what is pending now. One shape for landed, failed and
  claimed, so the client has a single place to reconcile from and can never
  hold a badge the server has forgotten.
  """
  def broadcast_pending(build_id) do
    Phoenix.PubSub.broadcast(
      Autogenesis.PubSub,
      "build_#{build_id}",
      {:pending_adds, build_id, PendingAdds.list(build_id)}
    )
  end

  # ====================================================================
  # LANDED, AND UNDO (Sep 17 2026)
  # ====================================================================
  #
  # The host accepts from the desk, and the desk shows the work as it runs. The
  # page is where it LANDS, so the landing is told to the owner's open screen,
  # which draws a short-lived "Added … · Undo" and marks the new block. Undo is
  # a quick "oops": it takes out exactly what this addition put in.

  # MIMI ADDED IT BY HERSELF: the same record `Builds.note_manager_add/2`
  # writes for a full-evolve add — a "manager_shape" row in "What Mimi did"
  # (which is also what `Workers.ShapeCheck` looks for to know it landed), a
  # push to the hosts, and the day's one page change spent. Its Undo is this
  # lane's (`%{"addition" => id}`), so it takes out the block, not a version.
  defp note_auto_add(build, pending_id, record) do
    title =
      case record["card"] && Autogenesis.Shape.card(record["card"]) do
        %{title: t} when is_binary(t) -> String.downcase(t)
        _ -> "what the event needed"
      end

    summary = "Added #{title}"

    Autogenesis.AutomationLog.record("manager_shape", %{
      build_id: build.id,
      user_id: build.owner_id,
      detail: %{
        "summary" => summary,
        "auto" => true,
        "card" => record["card"],
        "undo" => %{"addition" => pending_id}
      }
    })

    Autogenesis.HostNotify.hosts(build, "Mimi: #{summary} – open the event to see it, or undo it from the desk", %{
      "kind" => "manager_shaped",
      "open" => "desk"
    })

    Sandbox.Store.put_quiet(build.id, "shape_day", %{"for" => Date.to_iso8601(Date.utc_today())})
  rescue
    e -> Logger.warning("addition: auto-add note failed (#{Exception.message(e)})")
  end

  # Remember it (Undo needs the nid and names), tell the owner, count it.
  defp announce_landing(build, rec) do
    PendingAdds.remember_landed(build.id, rec)

    Phoenix.PubSub.broadcast(
      Autogenesis.PubSub,
      "build_#{build.id}",
      {:addition_landed, build.id, Map.take(rec, ["id", "label", "card", "nid", "lane"])}
    )

    Autogenesis.Funnel.track("addition_landed", %{
      user_id: build.owner_id,
      build_id: build.id,
      props: %{"card" => rec["card"] || "", "lane" => rec["lane"], "marked" => is_binary(rec["nid"])}
    })
  rescue
    e -> Logger.warning("addition: landing notice failed (#{Exception.message(e)})")
  end

  @doc """
  The FULL-BUILDER half of the same ending: an escalated addition's evolve
  landed live (`Builds.run_evolution/3` calls this for a job carrying
  `addition`). There is no single new block to point at after a full evolve,
  so the record carries the version count instead, and Undo puts the previous
  version back — but only while nothing else has changed the page since.
  """
  def landed_by_evolve(build, %{"id" => id} = addition) when is_binary(id) do
    announce_landing(build, %{
      "id" => id,
      "label" => addition["label"],
      "card" => addition["card"],
      "nid" => nil,
      "versions" => Sandbox.count_app_versions_for_build(build.id),
      "lane" => "full",
      "auto" => addition["auto"] == true
    })
  end

  def landed_by_evolve(_build, _addition), do: :ok

  @doc """
  Take one landed addition back out. Owner-checked by the caller.

  Returns `{:ok, summary}`, or `{:error, reason}`:

    * `:gone`    — too long ago, or already undone;
    * `:changed` — the page moved on in a way this Undo cannot safely step
      around (the block was deleted or rewired, or a full-lane addition has
      had other changes land on top). The version history still has it.
  """
  def undo(build_id, id, user_id) when is_integer(build_id) and is_binary(id) do
    case PendingAdds.get_landed(build_id, id) do
      %{"nid" => nid} = rec when is_binary(nid) -> undo_block(build_id, rec, user_id)
      %{"versions" => n} = rec when is_integer(n) -> undo_version(build_id, rec, n, user_id)
      _ -> {:error, :gone}
    end
  rescue
    e ->
      Logger.warning("addition undo #{id} failed: #{Exception.message(e)}")
      {:error, :changed}
  end

  def undo(_, _, _), do: {:error, :gone}

  defp undo_block(build_id, rec, user_id) do
    build = Sandbox.get_build!(build_id)

    case ScopedEdit.remove_fragment(build.raw_code, rec["nid"], rec["names"]) do
      {:ok, json} -> publish_undo(build, rec, json, user_id)
      :escalate -> {:error, :changed}
    end
  end

  # Only while this addition is still the LAST change: rolling back past a
  # later change would take that one out too, behind the host's back.
  defp undo_version(build_id, rec, n, user_id) do
    build = Sandbox.get_build!(build_id)
    versions = Sandbox.list_app_versions_for_build(build_id)

    if length(versions) == n and n >= 2 do
      # FACTS WIN, as in select_version: a version protects the page, not the
      # event's facts.
      json = Autogenesis.GroupPicks.reconcile_json(build_id, Enum.at(versions, n - 2).raw_code)
      publish_undo(build, rec, json, user_id)
    else
      {:error, :changed}
    end
  end

  defp publish_undo(build, rec, json, user_id) do
    label = rec["label"] || "the new section"

    result =
      Builds.persist_evolution(build, json, "Took out #{label}", user_id || build.owner_id,
        smoke: :no_llm
      )

    PendingAdds.forget_landed(build.id, rec["id"])
    Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build.id}", {:build_evolved, result})
    Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_builds_#{build.owner_id}", {:evolution_persisted, result})

    Autogenesis.Funnel.track("addition_undone", %{
      user_id: user_id || build.owner_id,
      build_id: build.id,
      props: %{"card" => rec["card"] || "", "lane" => rec["lane"], "within_s" => seconds_since(rec["at"])}
    })

    {:ok, "Took it out."}
  end

  defp seconds_since(at) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, t, _} -> DateTime.diff(DateTime.utc_now(), t)
      _ -> nil
    end
  end

  defp seconds_since(_), do: nil

  defp stringify_names(names) do
    %{
      "state" => Map.get(names, :state, []),
      "actions" => Map.get(names, :actions, []),
      "derived" => Map.get(names, :derived, [])
    }
  end

  @doc """
  TAP-TO-EDIT PARITY: move a fragment's literal copy into fresh `_cN` seeds
  before it is spliced, so an added block is editable the moment it lands.

  The planner writes its copy as LITERALS in the subtree. Every other lane
  hoists those into `$state._cN` seeds so the owner can tap a word and change
  it — the ladder does it at `do_evolve_code`'s splice, and skipping it there
  was described as making "every tap-to-edit content slot in the app go dead".
  A block added through THIS lane was landing with literals, so it alone was
  not editable.

  `AI.hoist_content/1` is the wrong tool here: it documents that it "assumes
  the input has no _cN yet ... so the 0-based counter can't collide". That
  holds on the ladder, whose input is the LOWERED tree, and is false here —
  this lane splices into the LIVE tree, which already carries `_c0.._cN`.
  Hoisting the merged document from 0 would re-issue keys the page is already
  bound to and overwrite the host's own text.

  So hoist the SUBTREE alone, counting from above the document's highest key
  — the same allocate-upward rule `InsertTemplates.content_key_allocator/1`
  uses for a materialized insert.
  """
  def hoist_fragment(fragment, ast_json) do
    subtree = Map.get(fragment, "subtree")

    if is_map(subtree) do
      {hoisted, seeds, _n} =
        Autogenesis.AI.ContentPasses.hoist_node(subtree, %{}, next_key(ast_json), false)

      fragment
      |> Map.put("subtree", hoisted)
      # Existing-wins, matching the merge the splice itself does. The keys are
      # fresh by construction, so there is nothing to lose either way.
      |> Map.put("new_state", Map.merge(seeds, Map.get(fragment, "new_state") || %{}))
    else
      fragment
    end
  rescue
    e ->
      # A block that lands un-editable is worse than one that does not land at
      # all only if you cannot tell. Log it and splice the literals: the block
      # works, the owner edits it through the normal evolve instead of a tap.
      Logger.warning("addition: hoist failed (#{Exception.message(e)}) — splicing literals")
      fragment
  end

  @doc """
  THE VOICE GAP, closed. Put the block's words in the page's voice before it
  is spliced.

  `ScopedEdit`'s contract summary hands the planner state KEYS and shapes and
  never the page's COPY — deliberately, because copy is not what a planner
  needs and paying for it on every plan would be the prefix all over again. So
  a fragment arrives correct and in the planner's own register, which on a page
  written by `CopyPass` reads as a block somebody else wrote.

  AFTER THE HOIST, because the hoist is what turns the subtree's literals into
  a flat `%{"_cN" => text}` map — and a flat string map with no tree in it is
  the only thing the copy pass will touch. BEFORE THE SPLICE, for the reason
  the create path words a page before first paint: a block that lands and then
  re-words itself changes labels under somebody already reading them.

  It cannot reach the page's own copy. `revoice/3` only writes keys that are
  already in the map it is given, and that map is this fragment's fresh keys —
  so a host's tapped-and-rewritten wording is not addressable from here.

  Fails open like every other step: no seeds, the switch off, a refusal or a
  timeout and the block lands in the planner's words, exactly as it did before.

  THE PAGE'S FONTS TOO (LLM-CALLS-PLAN E, owner Sep 26 2026): a new block
  may reuse a font the page already shows, never bring one of its own – the
  page's fonts were chosen for the page, and a planner that reaches for a new
  face an hour later is the ransom note one block at a time (`page_fonts_only/2`).
  """
  def revoice_fragment(fragment, build) do
    fragment = page_fonts_only(fragment, build)
    seeds = Map.get(fragment, "new_state")

    if is_map(seeds) and seeds != %{} do
      Map.put(
        fragment,
        "new_state",
        Autogenesis.CopyPass.revoice(
          seeds,
          Autogenesis.CopyPass.page_voice(build.raw_code),
          Autogenesis.CopyPass.facts_from_build(build)
        )
      )
    else
      fragment
    end
  rescue
    e ->
      Logger.warning("addition: voice pass failed (#{Exception.message(e)}) — planner's words")
      fragment
  end

  @doc """
  The fragment with every block `font` the page does not already use taken
  off (the block then shows the page's own fonts). A font the page shows – its
  theme's, or one on another block – stays, in its real spelling.
  """
  def page_fonts_only(fragment, build) when is_map(fragment) do
    ast =
      case Jason.decode(Map.get(build, :raw_code) || "") do
        {:ok, %{} = a} -> a
        _ -> %{}
      end

    theme = Map.get(ast, "theme") || %{}

    on_page =
      [theme["font"], theme["heading_font"], theme["body_font"] | block_fonts(ast, [])]
      |> Enum.map(&Autogenesis.ThemeTokenValidator.family_value/1)
      |> Enum.reject(&is_nil/1)
      |> MapSet.new()

    keep_fonts(fragment, on_page)
  end

  def page_fonts_only(fragment, _build), do: fragment

  defp block_fonts(%{} = node, acc) do
    acc = if is_binary(node["type"]) and is_binary(node["font"]), do: [node["font"] | acc], else: acc
    node |> Map.values() |> Enum.reduce(acc, &block_fonts/2)
  end

  defp block_fonts(list, acc) when is_list(list), do: Enum.reduce(list, acc, &block_fonts/2)
  defp block_fonts(_, acc), do: acc

  defp keep_fonts(%{"type" => t, "font" => f} = node, on_page) when is_binary(t) do
    node = Map.new(node, fn {k, v} -> {k, keep_fonts(v, on_page)} end)

    case Autogenesis.ThemeTokenValidator.family_value(f) do
      family when is_binary(family) -> if MapSet.member?(on_page, family), do: Map.put(node, "font", family), else: Map.delete(node, "font")
      _ -> Map.delete(node, "font")
    end
  end

  defp keep_fonts(%{} = node, on_page), do: Map.new(node, fn {k, v} -> {k, keep_fonts(v, on_page)} end)
  defp keep_fonts(list, on_page) when is_list(list), do: Enum.map(list, &keep_fonts(&1, on_page))
  defp keep_fonts(other, _), do: other

  # One past the highest `_c<digits>` anywhere in the document, forks included.
  defp next_key(ast_json) when is_binary(ast_json) do
    ~r/_c(\d{1,6})/
    |> Regex.scan(ast_json)
    |> Enum.map(fn [_, n] -> String.to_integer(n) end)
    |> Enum.max(fn -> -1 end)
    |> Kernel.+(1)
  end

  defp next_key(_), do: 0

  defp names_of(fragment) do
    %{
      state: fragment |> Map.get("new_state", %{}) |> map_keys(),
      actions: fragment |> Map.get("new_actions", %{}) |> map_keys(),
      derived: fragment |> Map.get("new_derived", %{}) |> map_keys()
    }
  end

  defp map_keys(m) when is_map(m), do: Map.keys(m)
  defp map_keys(_), do: []

  defp usable_ast?(code), do: is_binary(code) and code not in ["", "bad_code"]
end
