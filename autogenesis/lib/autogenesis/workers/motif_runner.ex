defmodule Autogenesis.Workers.MotifRunner do
  @moduledoc """
  Generates an event's visual motif on its own bounded queue, CONCURRENTLY with
  the AST build.

  The two are independent by construction: a motif needs the occasion, the
  title and the time shape, all of which intake has already established, and
  none of which come from the generated tree. So this is enqueued from intake
  and runs alongside generation rather than after it.

  It is off the create path entirely. The event renders with its ordinary theme
  from the first paint and the artwork appears with it (this job is one cheap
  call; generation is many), so a slow or failed motif is invisible rather than
  a broken create.

  Failure policy: a motif is DECORATIVE. A deterministic failure (the model
  returned nothing usable) returns :ok, because retrying a bad shape just burns
  the same tokens again. Only a transport failure is worth a retry, and only
  one.

  ## The fallback (EVENT-IMAGE-PLAN)

  "Returns :ok" used to mean the event stayed permanently plain. Every
  offerable template now carries hand-authored artwork, so there is something
  better to do with a give-up: use the artwork of the exemplar this event was
  routed to, or failing that of a template of the same occasion shape.

  It is stored MARKED (`source: "template"`), which is what keeps it a safety
  net rather than an answer — `skip?/2` does not count a marked motif as the
  event already having artwork, so the next automatic pass can still replace it
  with one of the event's own.
  """

  use Oban.Worker, queue: :motifs, max_attempts: 2

  alias Autogenesis.Motif
  alias Autogenesis.Motif.Bank
  alias Autogenesis.Motif.Generator
  alias Autogenesis.Sandbox
  alias Autogenesis.Sandbox.Build
  alias Autogenesis.Templates

  require Logger

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"build_id" => build_id} = args} = job) do
    case Sandbox.get_build(as_id(build_id)) do
      nil ->
        :ok

      build ->
        forced? = args["force"] == true
        # A host asking for new artwork on an event that exists: it waits in
        # their draft like every page change (UX-AUDIT-11).
        Process.put(:motif_stage, args["stage"] == true)
        Process.put(:motif_last_attempt, job.attempt >= job.max_attempts)

        if skip?(build, forced?),
          do: :ok,
          else: run(build, args["request"], args["template"])
    end
  end

  def perform(_job), do: :ok

  # Oban args round-trip through JSON; a build id that went in as an integer
  # comes back as one, but a caller that passed a string must not silently
  # become a no-op build lookup.
  defp as_id(id) when is_integer(id), do: id

  defp as_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp as_id(_), do: nil

  # An event only gets ONE automatic motif: intake can run twice (the
  # clarification pause re-runs it), and a second pass must never quietly
  # overwrite artwork a host has already seen or picked.
  #
  # A host asking for new artwork is the opposite case — that IS the request —
  # so it comes through forced and skips the guard.
  defp skip?(build, forced?) do
    cond do
      forced? -> false
      # A stand-in is not artwork of this event's own, so it must not be the
      # reason the event never gets any. One transient model failure would
      # otherwise lock the exemplar's motif in forever.
      Motif.from_template?(build.motif) -> false
      true -> is_map(build.motif)
    end
  end

  defp run(build, request, slug) do
    case Generator.generate(brief(build, request)) do
      {:ok, [chosen | rest]} ->
        store(build, chosen, rest)

      {:error, reason} when reason in [:transport, :http_error, :exception] ->
        if requested?() and Process.get(:motif_last_attempt) == true, do: failed(build)
        {:error, reason}

      {:error, reason} ->
        Logger.info("Motif generation gave up for build #{build.id}: #{inspect(reason)}")
        # A host who ASKED for a drawing gets told it did not come, not handed
        # a template's artwork as if it were theirs – it would take one of
        # their five saved places.
        if requested?(), do: failed(build), else: fallback(build, slug)
    end
  end

  defp requested?, do: Process.get(:motif_stage) == true

  # The owner's open event says so, and Make new artwork is free to try again.
  defp failed(build) do
    Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build.id}", {:motif_failed, build.id})
    :ok
  rescue
    _ -> :ok
  end

  # The exemplar's artwork, when generation gave up.
  #
  # The routed template first — it is the event this one was modelled on, so
  # its artwork is the closest thing to a right answer. Otherwise any offerable
  # template of the same occasion shape, picked DETERMINISTICALLY off the build
  # id so it never changes under the host on a later pass.
  #
  # The other matches ride along as held alternates, so "show me a different
  # look" is still free on an event that never got its own artwork — which is
  # exactly the event most likely to want one.
  defp fallback(build, slug) do
    case choose(build, slug) do
      :none ->
        :ok

      {name, chosen, alternates} ->
        Logger.info("Motif fallback #{name} used for build #{build.id}")
        store(build, chosen, Enum.take(alternates, 2))
    end
  rescue
    e ->
      Logger.warning("Motif fallback failed for build #{build.id}: #{inspect(e)}")
      :ok
  end

  # The routed exemplar OUTRIGHT when there is one — it is not a candidate
  # among others, it is the event this one was modelled on. (The first version
  # of this put it in the list and then indexed by a hash, so the routed
  # template won only by luck; running the selection is what showed that.)
  #
  # Otherwise any offerable template of the same occasion shape, picked
  # deterministically off the build id so it never changes under the host.
  defp choose(build, slug) do
    siblings = Templates.motifs_for_archetype(build.archetype)

    case Templates.motif_for(slug) do
      %{} = spec ->
        {slug, spec, others(siblings, slug)}

      _ ->
        case siblings do
          [] ->
            :none

          list ->
            {name, chosen} = Enum.at(list, :erlang.phash2(build.id, length(list)))
            {name, chosen, others(list, name)}
        end
    end
  end

  defp others(list, name) do
    list |> Enum.reject(fn {s, _} -> s == name end) |> Enum.map(&elem(&1, 1))
  end

  defp brief(build, request) do
    %{
      title: build.title,
      prompt: build.prompt,
      lifecycle: build.lifecycle,
      lifecycle_param: build.lifecycle_param,
      archetype: build.archetype,
      setting: build.setting,
      # Bank.pick/2 only — every tie orders deterministically per event, so a
      # second call never moves the artwork under a host already looking at it.
      # The Generator reads named keys and ignores this.
      seed: build.id,
      # The host's own words, when they asked for something specific. This is
      # the whole difference between the automatic motif and a requested one.
      request: request
    }
  end

  # NOTHING ON THE PAGE IS LIVE UNTIL SAVED (owner, Sep 24 2026): new artwork
  # a host asked for lands in their draft – shown in edit mode, written by
  # Save, named on the desk's waiting row – rather than on the live event.
  defp store(build, chosen, rest) do
    if Process.get(:motif_stage) == true, do: stage(build, chosen, rest), else: write(build, chosen, rest)
  end

  # EVERY DRAWING IS KEPT (owner, Sep 25 2026) – it was paid for. It goes into
  # the event's strip at once, on the saved row: the strip is the host's own
  # tooling, not page content, so it does not wait for Save. What waits is the
  # drawing going ON the event.
  defp stage(build, chosen, _rest), do: keep(build, chosen)

  # Public for the test: the model call is the only part it cannot make.
  @doc false
  def keep(build, chosen) do
    # Its drawn bounds, measured once now (MEDIA-AUDIT V2), so the banner fits
    # the drawing rather than the roomy frame it was drawn in.
    drawing = chosen |> Autogenesis.Motif.Bounds.with_fits() |> own_id()

    # What it replaces – on the event, and in the draft when one is waiting –
    # goes back into the strip the way a pick puts it back.
    staged = Autogenesis.Builds.Draft.look(Autogenesis.Builds.Draft.get(build.id))["motif"]

    library =
      [build.motif, staged]
      |> Enum.reduce([drawing | Map.get(build, :motif_options) || []], fn current, held ->
        {:ok, _, kept} = Motif.choose(%{motif: current, motif_options: held}, drawing)
        kept
      end)

    {:ok, _} = build |> Build.motif_changeset(%{motif_options: library}) |> Autogenesis.Repo.update()

    Autogenesis.Builds.Draft.put_look(build.id, %{"motif" => drawing})
    Autogenesis.Builds.Draft.note_waiting(build.id, "New artwork")
    Logger.info("Motif #{drawing["id"]} staged for build #{build.id}")

    Autogenesis.Funnel.track("artwork_drawing_saved", %{
      user_id: build.owner_id,
      build_id: build.id,
      props: %{"drawn" => Motif.drawn_count(%{motif: build.motif, motif_options: library})}
    })

    # An edit-mode screen shows it at once (BuildChannel, owner sockets in
    # the edit session only).
    Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build.id}", {:draft_look_changed, build.id})
    announce(build)
    :ok
  rescue
    e ->
      Logger.warning("Motif stage failed for build #{build.id}: #{inspect(e)}")
      :ok
  end

  defp write(build, chosen, rest) do
    build
    |> Build.motif_changeset(%{motif: chosen, motif_options: rest})
    |> Autogenesis.Repo.update()
    |> case do
      {:ok, _} ->
        Logger.info("Motif #{chosen["id"]} stored for build #{build.id}")
        announce(build)
        :ok

      {:error, cs} ->
        Logger.warning("Motif store failed for build #{build.id}: #{inspect(cs.errors)}")
        :ok
    end
  end

  # A saved drawing is picked, kept and removed BY ID, so two drawings the model
  # happened to name alike ("drifting-confetti" twice) must not be one.
  defp own_id(spec) do
    base =
      case spec["id"] do
        id when is_binary(id) and id != "" -> String.slice(id, 0, 48)
        _ -> "drawing"
      end

    Map.put(spec, "id", base <> "-" <> (:crypto.strong_rand_bytes(4) |> Base.url_encode64(padding: false)))
  end

  # Tell the owner's client the artwork landed.
  #
  # This job used to finish silently, so a client only found out on its next
  # build push or channel join — which is fine for a page nobody is looking at
  # and useless while somebody is watching this event being made. The wait
  # screen's second beat is exactly this message.
  #
  # Best-effort by the same rule as the rest of the worker: a motif is
  # decorative, and a failed broadcast must never fail the job or trigger a
  # retry that regenerates artwork the event already has.
  defp announce(build) do
    if build.owner_id do
      Phoenix.PubSub.broadcast(
        Autogenesis.PubSub,
        "user_builds_#{build.owner_id}",
        {:build_artwork, build.id}
      )
    end

    :ok
  rescue
    e ->
      Logger.warning("Motif broadcast failed for build #{build.id}: #{inspect(e)}")
      :ok
  end

  # The chosen look plus three held alternates.
  #
  # DELIBERATELY SMALL, and it is a row-size decision: `motif_options` is a
  # jsonb column on EVERY build, and a strip of eight measured ~22 KB a row.
  # This column's job has not changed — it is what makes "show me a different
  # look" free after the fact, which was three specs when the generator filled
  # it and is four now.
  #
  # The WAIT-SCREEN PICKER does not read it. The bank is a compile-time
  # constant and `Bank.pick/2` is deterministic from the build id, so a strip
  # of any length can be recomposed for free at read time rather than carried
  # on the row for ever — and a bank pick is then addressed by its stable id
  # instead of an index into a column that `Motif.swap/2` reorders. That is
  # ARTWORK-PLAN §2's handler, not this.
  @strip 4

  @doc """
  Put BANK artwork on one build, SYNCHRONOUSLY, from intake.

  ARTWORK-PLAN §1. This is what replaced the automatic model call, and the
  change is smaller than it sounds: the bank fills exactly the columns the
  generator filled, so `list_motif_options`, `pick_motif`, `Motif.swap/2` and
  every one of the artwork section's controls carry on unchanged.

  It is synchronous because there is nothing to wait for — no HTTP, no queue,
  just a compile-time map read — and because artwork that exists at the first
  paint is the whole point of the picker. The old job existed to keep a
  30-second model call off the create path; there is no longer a call.

  Best-effort by the same rule as the rest of this worker: a motif is
  decorative, and every failure here means the event renders exactly as it did
  before artwork existed.
  """
  def seed(build_id, template_slug \\ nil) do
    case Sandbox.get_build(as_id(build_id)) do
      nil ->
        :ok

      build ->
        if skip?(build, false) do
          :ok
        else
          case Bank.pick(brief(build, nil), @strip) do
            # An EMPTY bank falls through to the exemplar's artwork, which is
            # what the give-up has always reached for. Not dead code: it is the
            # answer during a deploy where priv/motifs did not ship.
            {nil, _} -> fallback(build, template_slug)
            {chosen, rest} -> store(build, chosen, rest)
          end
        end
    end
  rescue
    e ->
      Logger.warning("Motif seed failed for build #{build_id}: #{inspect(e)}")
      :ok
  end

  # (The AUTOMATIC model pass, `enqueue/2`, was retired by ARTWORK-PLAN §1 and
  # deleted with no caller – CLEANUP-PLAN §9 row 21. `seed/2` took its place at
  # the one intake site. `perform/1` still reads a "template" arg so a job an
  # older deploy queued runs out cleanly.)

  @doc """
  Enqueue a HOST-REQUESTED pass: new artwork, optionally in their own words.

  Deliberately not unique — a host who asks twice means it, and the args differ
  by their words anyway. The drawing goes into the event's strip and onto the
  page in the host's draft; the artwork it replaces stays in the strip
  (`Motif.choose/3`), so nothing that was paid for is lost. The door caps the
  strip at `Motif.max_drawn/0`.
  """
  def enqueue_request(build_id, request \\ nil) do
    insert(%{
      "build_id" => build_id,
      "force" => true,
      "request" => clean(request),
      "stage" => true
    })
  end

  defp clean(request) when is_binary(request) do
    case String.trim(request) do
      "" -> nil
      text -> String.slice(text, 0, 400)
    end
  end

  defp clean(_), do: nil

  defp insert(args) do
    args
    |> __MODULE__.new()
    |> Oban.insert()
  rescue
    e ->
      Logger.warning("Motif enqueue failed for build #{inspect(args["build_id"])}: #{inspect(e)}")
      {:error, :enqueue_failed}
  end

  @doc """
  The surfaces a stored motif can be drawn on, for callers that want to know
  whether an event has artwork before asking for it.
  """
  def surfaces, do: Motif.surfaces()
end
