defmodule Autogenesis.EditFacts do
  @moduledoc """
  TIME-SHAPE-PLAN §1 — A FACT CHANGE TYPED INTO THE EVENT'S EDIT BOX.

  The owner types "move it to the 12th", "make it $15", "it's at Rosa's now"
  or "make it weekly" into the box that edits the page. Those are not page
  edits: the date, the place, the price, the spots, who can get in and the
  event's shape are PLATFORM FACTS that the calendar file, the reminders, the
  share card and the guests all read. Before this module the edit model was
  handed the sentence and did the only thing it could — typed "Oct 12" into
  the page, next to a live date that still said Nov 30. The owner's rule is
  that this never happens again.

  The evolve intake now splits the request (`fact_change` + `page_request`,
  see `Autogenesis.Intake`), and this module is where the fact half goes.
  The response matches the door:

    * IN EDIT MODE (a draft is open) the change is STAGED in the draft next
      to the page changes (`Draft.put_facts/2`), shown as its own lines in
      the Publish step, written on Publish, dropped on Discard. Publish is
      the confirmation. A SHAPE change also stages the page rebuild it needs
      as a draft evolve, told the new shape, so the host publishes the page
      and the shape together.
    * OUTSIDE A DRAFT the owner gets the same confirm card Ask Mimi shows
      (`FactChange.confirm/2`), and one tap sends `apply_fact_change`.

  Every outcome reaches the owner's sockets as ONE push, `edit_facts`, whose
  `"kind"` says which: `staged`, `proposal`, `clone`, `refused` or `same`.

  The platform's own rebuild instruction (source "platform") and the
  manager's adds never come through here — `detect?/1` — because reading the
  platform's words back as another change to make would loop.
  """

  require Logger

  alias Autogenesis.{FactChange, Occurrence, ShapeChange}
  alias Autogenesis.Builds.Draft

  @no_detect ~w(platform manager)

  @doc "Does an evolve from this source read fact changes out of its words?"
  def detect?(source), do: source not in @no_detect

  # ── the intake's view of the event ────────────────────────────────────────

  @doc """
  The EVENT FACTS block the evolve intake reads: what each fact is now, so
  "push it back a week" and "the 12th" resolve against the event and not
  against nothing. Never raises; an unreadable build gives nil.
  """
  def facts_note(build) do
    lifecycle = Map.get(build, :lifecycle)
    param = Map.get(build, :lifecycle_param)

    rows =
      [
        # AI-DOOR audit (Sep 29 2026): the name is a fact too ("rename it").
        {"name", Map.get(build, :title)},
        {"kind", kind_words(lifecycle, param)},
        {"date", if(lifecycle == "dated", do: day_words(Occurrence.date_of(param)))},
        {"next meeting", if(lifecycle == "recurring", do: day_words(Occurrence.next_iso(build)))},
        {"last day", if(lifecycle == "recurring", do: day_words(Map.get(build, :lifecycle_end)))},
        # MULTIDAY-PLAN §1: a dated event's own last day – `ends_on` changes
        # it ("make it run till Sunday"), "none" makes it one day again.
        {"last day (ends_on)", if(lifecycle == "dated", do: day_words(Occurrence.last_day(build)) || "none – one day")},
        {"starts", Map.get(build, :start_time)},
        {"ends", Map.get(build, :end_time)},
        {"place", get_in(Map.get(build, :location) || %{}, ["name"])},
        {"address", get_in(Map.get(build, :location) || %{}, ["address"])},
        {"cost per person", money(build)},
        {"capacity", Map.get(build, :capacity)},
        {"who can get in", Map.get(build, :visibility)}
      ]
      |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)
      |> Enum.map(fn {k, v} -> "  #{k}: #{v}" end)

    "EVENT FACTS (stored by the platform – what fact_change changes; a key not listed is not set):\n" <>
      Enum.join(rows, "\n")
  rescue
    _ -> nil
  end

  defp kind_words(nil, _), do: "not set"
  defp kind_words("recurring", p) when is_binary(p), do: "recurring (#{p})"
  defp kind_words(l, _), do: l

  defp day_words(%Date{} = d), do: "#{Date.to_iso8601(d)} (#{weekday(d)})"

  defp day_words(iso) when is_binary(iso) and iso != "" do
    case Date.from_iso8601(String.slice(iso, 0, 10)) do
      {:ok, d} -> day_words(d)
      _ -> nil
    end
  end

  defp day_words(_), do: nil

  defp weekday(d), do: Enum.at(~w(Monday Tuesday Wednesday Thursday Friday Saturday Sunday), Date.day_of_week(d) - 1)

  defp money(build) do
    case Map.get(build, :cost_per_person) do
      nil -> nil
      %Decimal{} = d -> String.trim("#{Decimal.to_string(d, :normal)} #{Map.get(build, :cost_currency) || ""}")
      v -> "#{v}"
    end
  end

  # ── routing ───────────────────────────────────────────────────────────────

  @doc """
  AI-DOOR audit (Sep 29 2026) – WHAT DOES NOT WAIT FOR SAVE, and who may ask.

  Asking Mimi and doing it by hand must mean the same thing (SETTINGS-PLAN
  §2: Save is for what guests see on the event; the settings that are not
  the page write at once). So before the rest of a fact change is staged:

    * the NAME is written now, through the hand door's own rename
      (`Builds.save_title/4`, which carries the page's big title with it) –
      renaming by hand has never waited for Save;
    * WHO CAN GET IN is not staged either: it is the one-tap card the hand
      door's own write sits behind (`propose/3` – the link-review step comes
      with the tap), since that switch writes at once by hand too;
    * what kind of event it is (the SHAPE) is the owner's alone; a co-host
      asking is told so rather than having it staged.

  Returns `{rest_raw, notes}` – what is left to route through `handle/3`,
  and the reply's lines about what was done or refused here.
  """
  def apply_live(build, raw, actor_id) when is_map(raw) do
    {title, raw} = Map.pop(raw, "title")
    {visibility, raw} = Map.pop(raw, "visibility")

    notes = rename(build, title, actor_id)

    {raw, notes} =
      if Map.has_key?(raw, "shape") and actor_id != build.owner_id do
        {Map.delete(raw, "shape"), notes ++ ["Only the event's owner can change what kind of event it is."]}
      else
        {raw, notes}
      end

    if is_binary(visibility) and visibility != "" do
      # The same card an ask outside the editor gets; its tap is the write.
      handle(build, %{"visibility" => visibility}, draft: false)
    end

    {raw, notes}
  rescue
    e ->
      Logger.warning("EditFacts.apply_live failed for build #{inspect(Map.get(build, :id))}: #{Exception.message(e)}")
      {Map.drop(raw, ["title", "visibility"]), []}
  end

  defp rename(build, title, actor_id) when is_binary(title) do
    title = title |> String.trim() |> String.slice(0, 80)

    cond do
      title == "" or title == build.title ->
        []

      true ->
        case Autogenesis.Builds.save_title(build.id, title, build, actor_id) do
          {:ok, result} ->
            Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build.id}", {:title_changed, result.active_build || Autogenesis.Sandbox.get_build!(build.id)})
            Autogenesis.Funnel.track("event_renamed", %{user_id: actor_id, build_id: build.id, props: %{"door" => "ask"}})
            ["Renamed it \u201c#{title}\u201d"]

          {:error, msg} when is_binary(msg) ->
            [msg]

          _ ->
            ["Couldn't rename it – try it in Details."]
        end
    end
  end

  defp rename(_build, _title, _actor_id), do: []

  @doc """
  Route a fact change the intake read out of the owner's words, tell the
  owner's sockets, and return the outcome:

    * `{:staged, facts, lines, rebuilding?}` — in the draft
    * `{:proposal, change, confirm}`         — outside one
    * `{:clone, to}` · `{:refused, message}` · `:same`

  Opts: `draft: true` for an edit-mode evolve, `today:` for tests.
  """
  def handle(build, raw, opts \\ []) when is_map(raw) do
    today = Keyword.get(opts, :today) || FactChange.owner_today(build)

    outcome =
      if Keyword.get(opts, :draft) == true,
        do: stage(build, raw, today),
        else: propose(build, raw, today)

    broadcast(build, payload(build, outcome))
    track(build, raw, outcome, Keyword.get(opts, :draft) == true)
    outcome
  rescue
    e ->
      Logger.warning("EditFacts.handle failed for build #{inspect(Map.get(build, :id))}: #{Exception.message(e)}")
      broadcast(build, %{"kind" => "refused", "message" => "Couldn't read that change – try it in Settings."})
      {:refused, "Couldn't read that change – try it in Settings."}
  end

  # One funnel row per outcome, door `edit_box`. The edit box is owner-only, so
  # the owner is the actor.
  defp track(build, raw, outcome, draft?) do
    who = Map.get(build, :owner_id)
    base = %{"door" => "edit_box", "draft" => draft?}

    case outcome do
      {:staged, facts, _lines, rebuilding} ->
        FactChange.track("fact_changes_staged", build, who, facts, Map.put(base, "rebuild", rebuilding))

      {:proposal, change, _confirm} ->
        FactChange.track("fact_change_offered", build, who, change, base)

      {:clone, to} ->
        FactChange.track("fact_change_refused", build, who, raw, Map.merge(base, %{"code" => "clone", "clone_to" => to, "step" => "intake"}))

      {:refused, _msg} ->
        FactChange.track("fact_change_refused", build, who, raw, Map.merge(base, %{"code" => "invalid", "step" => "intake"}))

      :same ->
        FactChange.track("fact_change_refused", build, who, raw, Map.merge(base, %{"code" => "same", "step" => "intake"}))

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  @doc false
  # Outside a draft: nothing is written — the owner is shown the card.
  def propose(build, raw, today) do
    case FactChange.normalize(build, raw, today) do
      {:ok, change} when map_size(change) == 0 -> :same
      {:ok, change} -> {:proposal, change, FactChange.confirm(build, change, today)}
      {:clone, to} -> {:clone, to}
      {:error, msg} -> {:refused, msg}
    end
  end

  @doc false
  # In a draft: merge with what is already staged, re-check the WHOLE set
  # against the live event, and stage the result as one undoable step.
  def stage(build, raw, today) do
    staged = Draft.facts(Draft.get(build.id))

    with {:ok, fresh} <- FactChange.normalize(build, raw, today) do
      # Keys the host just asked about replace what was staged for them —
      # including by vanishing, when the new value is what the event already
      # says ("actually leave it on the 5th").
      merged = staged |> Map.drop(requested_keys(build, raw)) |> Map.merge(fresh)

      case FactChange.normalize(build, merged, today) do
        {:ok, facts} when facts == staged ->
          :same

        {:ok, facts} ->
          Draft.put_facts(build.id, facts)
          rebuilding = stage_shape_rebuild(build, Map.get(fresh, "shape"))
          {:staged, facts, FactChange.describe(build, facts), rebuilding}

        {:clone, to} ->
          {:clone, to}

        {:error, msg} ->
          {:refused, msg}
      end
    else
      {:clone, to} -> {:clone, to}
      {:error, msg} -> {:refused, msg}
    end
  end

  # The keys a raw request names, as `FactChange.normalize` will file them:
  # a plain day is a series' next meeting and a goal's deadline, and a shape
  # change carries the time keys beside it.
  defp requested_keys(build, raw) do
    keys = raw |> Map.keys() |> Enum.map(&to_string/1) |> Enum.filter(&(&1 in FactChange.keys()))

    # "deadline" stays in the strip-list though nothing produces it any more:
    # an edit staged before the `goal` shape went (UX-AUDIT-9, Sep 20 2026)
    # can still be sitting in a draft, and a key nothing recognises would ride
    # through into the change set.
    if "shape" in keys do
      keys -- ~w(date cadence next_date ends_on deadline)
    else
      Enum.map(keys, fn
        "date" ->
          if Map.get(build, :lifecycle) == "recurring", do: "next_date", else: "date"

        k ->
          k
      end)
    end
  end

  # A staged shape needs the page rebuilt around it. The rebuild lands in the
  # draft, and the edit model is told the NEW shape — the build row still has
  # the old one until Publish writes it.
  defp stage_shape_rebuild(_build, nil), do: false

  defp stage_shape_rebuild(build, %{"to" => _} = shape) do
    next = prospective(build, shape)
    stage_mechanical_page(build, next.lifecycle)

    case ShapeChange.page_instruction(build, next) do
      nil ->
        false

      instruction ->
        :ok =
          Autogenesis.Builds.evolve(build, instruction, %{}, [], [], %{
            draft: true,
            audience: "internal",
            source: "platform",
            lifecycle: [next.lifecycle, next.lifecycle_param],
            shape_rebuild: true
          })

        true
    end
  end

  defp stage_shape_rebuild(_build, _), do: false

  # The page's half of a staged shape, mechanically (`ShapeChange.page_for/2`):
  # into the draft beside the facts, so Publish ships the page that matches.
  defp stage_mechanical_page(build, lifecycle) do
    raw = (Draft.get(build.id) || %{})["ast"] || build.raw_code

    with {:ok, %{} = ast} <- Jason.decode(raw || ""),
         %{} = page <- ShapeChange.page_for(ast, lifecycle) do
      Draft.put_ast(build.id, Jason.encode!(page), "facts", facts_page: true)
    end

    :ok
  rescue
    _ -> :ok
  end

  @doc "The event as it will be once a checked shape change is written."
  def prospective(build, %{"to" => to} = shape) do
    param =
      case to do
        "recurring" -> shape["cadence"]
        "dated" -> shape["date"]
        _ -> nil
      end

    # The end the new shape carries is the one the change names (a series'
    # last day, or a dated event's – MULTIDAY-PLAN §1): the column's old value
    # meant something else under the old shape, and ShapeChange writes it so.
    last = if to in ["dated", "recurring"], do: shape["ends_on"]

    Map.merge(build, %{lifecycle: to, lifecycle_param: param, lifecycle_end: last})
  end

  # ── the push ──────────────────────────────────────────────────────────────

  @doc false
  def payload(_build, {:staged, _facts, lines, rebuilding}),
    do: %{"kind" => "staged", "lines" => lines, "rebuilding" => rebuilding == true}

  def payload(_build, {:proposal, change, confirm}),
    do: %{"kind" => "proposal", "change" => change, "confirm" => confirm}

  def payload(_build, {:clone, to}),
    do: %{
      "kind" => "clone",
      "shape" => to,
      "message" => "That's a new occasion – run it again as #{ShapeChange.shape_word(to)} and keep this one as it was."
    }

  def payload(_build, {:refused, msg}), do: %{"kind" => "refused", "message" => msg}
  def payload(_build, :same), do: %{"kind" => "same", "message" => "That's already how it is."}

  # Owner sockets only — the build channel's `{:edit_facts, …}` clause filters.
  defp broadcast(%{id: id} = build, payload) when is_integer(id) do
    Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{id}", {:edit_facts, build, payload})
  end

  defp broadcast(_build, _payload), do: :ok
end
