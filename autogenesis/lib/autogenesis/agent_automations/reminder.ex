defmodule Autogenesis.AgentAutomations.Reminder do
  @moduledoc "A host-approved, in-app reminder from the published page, run under the approving host’s event authority."
  use Ecto.Schema
  import Ecto.Query
  alias Autogenesis.{ActionExecutor, AgentEvents, EventBans, Repo, Sandbox}
  alias Autogenesis.ActionExecutor.Values
  alias Autogenesis.Workers.ScheduleRunner

  schema "agent_reminders" do
    field(:build_id, :integer)
    field(:grant_id, :integer)
    field(:approved_by_id, :integer)
    field(:reminder_id, :string)
    field(:digest, :string)
    field(:enabled, :boolean, default: true)
    field(:last_run_at, :utc_datetime)
  end

  # No executable AST from the caller. Suggestions may only use a real
  # published cadence, condition, one member binding, and in-app text.
  def preview(build, id, actor) do
    with {:ok, spec} <- published_spec(build, id) do
      if spec.action["to"] != "$owner" and "messages:send" not in actor.scopes,
        do: AgentEvents.error("insufficient_scope", "messages:send"),
        else: {:ok, spec}
    end
  end

  defp published_spec(build, id) do
    with {:ok, ast} <- Jason.decode(build.raw_code || "") do
      specification(ast, id)
    else
      _ -> unavailable()
    end
  end

  defp specification(ast, id) when is_map(ast) and is_binary(id) and byte_size(id) in 1..100 do
    with suggestions when is_list(suggestions) <- ast["suggested_reminders"],
         [%{"id" => ^id, "schedule" => sched, "action" => action} = suggestion] <-
           Enum.filter(suggestions, &match?(%{"id" => ^id}, &1)),
         true <- reachable?(ast, suggestion),
         %{"id" => ^id, "only_if" => condition} <- sched,
         %{"type" => "notify", "to" => to, "message" => words} <- action,
         true <- valid_schedule?(sched),
         true <- is_binary(condition) and byte_size(condition) in 1..300,
         true <- Enum.sort(Map.keys(action)) == ~w(message to type),
         true <- is_binary(words) and byte_size(words) in 1..1000,
         true <-
           to == "$owner" or
             (is_binary(to) and Regex.match?(~r/^\$state\.[a-zA-Z0-9_]+\.member_id$/, to)) do
      digest =
        :crypto.hash(
          :sha256,
          :erlang.term_to_binary(identity(suggestion, sched, action, ast), [:deterministic])
        )
        |> Base.encode16()

      {:ok, %{id: id, schedule: sched, action: action, digest: digest, ast: ast}}
    else
      _ -> unavailable()
    end
  end

  defp specification(_, _), do: unavailable()

  defp unavailable do
    AgentEvents.error(
      "reminder_unavailable",
      "Choose a supported reminder on the published event."
    )
  end

  @doc "An anchored reminder is available only while its stable block exists on the published page."
  def reachable?(ast, %{"anchor_nid" => id}) when is_binary(id) and id != "",
    do:
      Autogenesis.AstWalker.reduce_nodes(Autogenesis.Audiences.base(ast), false, fn node, found ->
        found or node["nid"] == id
      end)

  def reachable?(_, %{"anchor_nid" => _}), do: false
  def reachable?(_, _), do: true

  defp identity(%{"anchor_nid" => id}, sched, action, ast),
    do: {sched, action, ast["derived_keys"], id}

  defp identity(_, sched, action, ast), do: {sched, action, ast["derived_keys"]}

  @doc "Withdraw approvals whose suggestion or owning block disappeared in this committed revision."
  def reconcile(build_id, ast) do
    active =
      for %{"id" => id} = item <- ast["suggested_reminders"] || [], reachable?(ast, item), do: id

    from(r in __MODULE__,
      where: r.build_id == ^build_id and r.enabled and r.reminder_id not in ^active
    )
    |> Repo.update_all(set: [enabled: false])
  end

  defp valid_schedule?(s) do
    Enum.all?(Map.keys(s), &(&1 in ~w(id action_id at_minute every_minutes only_if))) and
      case {s["at_minute"], s["every_minutes"]} do
        {m, nil} when is_integer(m) and m in 0..1439 -> true
        {nil, m} when is_integer(m) and m in 15..10_080 -> true
        _ -> false
      end
  end

  def persist(build, actor, spec) do
    data = %{
      build_id: build.id,
      reminder_id: spec.id,
      approved_by_id: actor.user_id,
      grant_id: Map.get(actor, :grant_id),
      digest: spec.digest,
      enabled: true
    }

    # A new signed preview lets a host replace a stale authorization. Preserve
    # the cadence stamp so replacing it cannot send the same reminder twice.
    Repo.insert_all(__MODULE__, [data],
      conflict_target: [:build_id, :reminder_id],
      on_conflict: {:replace, [:approved_by_id, :grant_id, :digest, :enabled]}
    )

    {:ok, %{"event_id" => build.id, "job_id" => "agent-reminder:" <> spec.id, "enabled" => true}}
  end

  def running_rows(build, user) do
    with true <- Sandbox.host?(build, user),
         {:ok, ast} when is_map(ast) <- Jason.decode(build.raw_code || ""),
         items when is_list(items) <- ast["suggested_reminders"] do
      approved =
        from(r in __MODULE__, where: r.build_id == ^build.id)
        |> Repo.all()
        |> Map.new(&{&1.reminder_id, &1})

      for %{"id" => id} <- items, {:ok, spec} <- [specification(ast, id)] do
        row = approved[id]
        current? = row && row.digest == spec.digest && Sandbox.host?(build, row.approved_by_id)
        # A tap enabling new or changed words must name what the host actually saw.
        job_id =
          if current?, do: "agent-reminder:" <> id, else: "proposed-reminder:#{spec.digest}:#{id}"

        owner? = spec.action["to"] == "$owner"

        recipient =
          if owner?, do: "the host", else: human_binding(spec.action["to"])

        condition = human_binding(spec.schedule["only_if"])

        cadence =
          case spec.schedule do
            %{"at_minute" => minute} ->
              time = Time.new!(div(minute, 60), rem(minute, 60), 0)
              "Daily at " <> Calendar.strftime(time, "%H:%M") <> " (event time)"

            %{"every_minutes" => minutes} ->
              "Every #{minutes} minutes"
          end

        %{
          id: job_id,
          kind: :automation,
          author: :you,
          title: String.replace(id, "_", " "),
          detail: "Send to #{recipient} when #{condition}. Message: #{spec.action["message"]}",
          cadence: cadence,
          audience: if(owner?, do: :you, else: :guests),
          acts?: true,
          enabled: !!(current? && row.enabled),
          pausable: true,
          last_run: nil
        }
      end
    else
      _ -> []
    end
  end

  defp human_binding(expression) do
    expression
    |> String.replace("$state.", "")
    |> String.replace_suffix(".member_id", " member")
    |> String.replace("_row", "")
    |> String.replace("_", " ")
  end

  def activate_proposal(build, ref, user) do
    with true <- Sandbox.host?(build, user),
         [digest, id] <- String.split(ref, ":", parts: 2),
         {:ok, %{digest: ^digest} = spec} <- published_spec(build, id) do
      persist(build, %{user_id: user}, spec)
    else
      _ -> {:error, :reminder_unavailable}
    end
  end

  def set_enabled(build, id, enabled, user) do
    with true <- Sandbox.host?(build, user),
         %{} = row <- Repo.get_by(__MODULE__, build_id: build.id, reminder_id: id),
         true <- not enabled or match?({:ok, _}, authorized_spec(build, row)) do
      row |> Ecto.Changeset.change(enabled: enabled) |> Repo.update!()
      :ok
    else
      _ -> {:error, :reminder_unavailable}
    end
  end

  def sweep(now) do
    from(r in __MODULE__,
      join: b in Sandbox.Build,
      on: b.id == r.build_id,
      where: r.enabled and is_nil(b.cancelled_at),
      select: r.id
    )
    |> Repo.all()
    |> Enum.each(&fire(&1, now))
  end

  defp fire(id, now) do
    # One firing per cadence across overlapping sweeps. In-app delivery and
    # the clock stamp use the same repo transaction.
    Repo.transaction(fn ->
      with %{} = row <-
             Repo.one(
               from(r in __MODULE__,
                 where: r.id == ^id and r.enabled,
                 lock: "FOR UPDATE SKIP LOCKED"
               )
             ),
           %{cancelled_at: nil} = build <- Sandbox.get_build(row.build_id),
           {:ok, spec} <- authorized_spec(build, row),
           {true, offset} <-
             ScheduleRunner.reminder_clock(
               spec.schedule,
               row.last_run_at,
               build,
               now
             ) do
        row
        |> Ecto.Changeset.change(last_run_at: DateTime.truncate(now, :second))
        |> Repo.update!()

        deliver(build, spec, offset)
      end
    end)
  end

  defp authorized_spec(build, row) do
    with true <- Sandbox.host?(build, row.approved_by_id),
         {:ok, spec} <- published_spec(build, row.reminder_id),
         true <- row.digest == spec.digest do
      {:ok, spec}
    else
      _ -> :error
    end
  end

  defp deliver(build, spec, offset) do
    context = %{
      "build_id" => build.id,
      "caller_id" => build.owner_id,
      "caller_tz_offset" => offset,
      "ast" => spec.ast,
      "surface" => "internal",
      "suppress_triggers" => true
    }

    state = Sandbox.Store.get_raw(build.id, "app_state", %{})
    state = if state == %{}, do: spec.ast["state"] || %{}, else: state

    if ActionExecutor.condition_true?(spec.schedule["only_if"], state, context) do
      state = state |> Map.put("$context", context) |> Values.recompute_derived_keys(spec.ast)
      to = recipient(spec.action["to"], state, build.owner_id)

      if is_integer(to) and (to == build.owner_id or Sandbox.admitted_member?(build, to)) and
           not EventBans.banned?(build.id, to) do
        # Execute only this validated notify. No page triggers, writes,
        # arbitrary action IDs, or caller-selected channels can run here.
        ActionExecutor.execute(Map.put(spec.action, "to", to), state, Map.delete(context, "ast"))
      end
    end
  end

  defp recipient("$owner", _, owner), do: owner

  defp recipient(binding, state, _) do
    case Values.resolve_action_value(binding, state, nil) do
      n when is_integer(n) ->
        n

      s when is_binary(s) ->
        case Integer.parse(s) do
          {n, ""} -> n
          _ -> nil
        end

      _ ->
        nil
    end
  end
end
