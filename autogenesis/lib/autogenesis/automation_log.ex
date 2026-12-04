defmodule Autogenesis.AutomationLog do
  @moduledoc """
  Append-only DB log of everything the platform does autonomously, so alerts
  and automations are fully trackable without user-facing surface:

    kinds: "rule_fire"      — a notification rule's condition fired
           "rule_effect"    — an on_fire action executed (ok/failed)
           "run_now"        — a manual test-fire from the rules list
           "scheduled_run"  — a scheduled_action executed
           "reminder_fire"  — a due-trigger reminder fired
           "trigger_run"    — an in-app trigger's do-actions executed
           "broadcast"      — the owner sent a message from Notify others

  Every write is best-effort (rescued): observability must never break the
  automation it observes. Rows are pruned by DataPruner after 30 days;
  `notification_rules.last_fired_at / last_error / fire_count` carry the
  always-current health summary.
  """

  import Ecto.Query
  require Logger

  alias Autogenesis.Repo
  alias Autogenesis.AutomationLog.Event

  def record(kind, attrs \\ %{}) when is_binary(kind) do
    %Event{}
    |> Event.changeset(%{
      kind: kind,
      rule_id: attrs[:rule_id],
      build_id: attrs[:build_id],
      user_id: attrs[:user_id],
      ok: Map.get(attrs, :ok, true),
      detail: attrs[:detail] || %{}
    })
    |> Repo.insert()

    count_fire(kind, attrs)
    :ok
  rescue
    e ->
      Logger.warning("AutomationLog.record failed: #{inspect(e)}")
      :ok
  end

  # UX-AUDIT-12 M4: AUTOMATIONS SHIPPED WITH NO FUNNEL. This log is the one
  # place every automation already reports a run, so the count is taken here
  # rather than at five fire sites. Only what a HOST set up is counted: their
  # alerts (every rule is a host's), and schedules and triggers the router
  # stamped `by: host`. A page's own baked-in schedules can run every few
  # minutes and are the page, not a host's automation.
  @fire_sources %{"rule_fire" => "alert", "scheduled_run" => "schedule", "trigger_run" => "trigger"}

  defp count_fire(kind, attrs) when is_map_key(@fire_sources, kind) do
    detail = attrs[:detail] || %{}

    if kind == "rule_fire" or detail["by"] == "host" do
      if detail["skipped"] == nil do
        Autogenesis.Funnel.track("automation_fired", %{
          user_id: attrs[:user_id],
          build_id: attrs[:build_id],
          props: %{"source" => Map.fetch!(@fire_sources, kind), "ok" => Map.get(attrs, :ok, true), "acts" => detail["has_effects"] == true or kind != "rule_fire"}
        })
      end
    end

    :ok
  end

  defp count_fire(_kind, _attrs), do: :ok

  @doc """
  RUNNING-PLAN §1b: every kind, newest first — the ONE history of what has
  actually run on a build.

  `recent/3` answers "what did this ONE subsystem do", which is what the desk
  used to ask three times (manager, care, manager_shape) while calling the
  answer "What Mimi did". Nineteen kinds are recorded; sixteen were invisible
  there, including every scheduled action, every rule fire and the countdown
  itself.
  """
  def recent_any(build_id, limit \\ 20) when is_integer(build_id) do
    # Read-through an open Autogenesis.ReadScope — the desk asks for this log
    # from Care, Manager and Running with the same few limits.
    Autogenesis.ReadScope.fetch({:automation_recent_any, build_id, limit}, fn ->
      from(e in Event, where: e.build_id == ^build_id, order_by: [desc: e.id], limit: ^limit)
      |> Repo.all()
    end)
  rescue
    _ -> []
  end

  def recent_any(_, _), do: []

  @doc "The newest `kind` events for a build (CARE-PLAN §3: the desk's 'Mimi did…' lines)."
  def recent(build_id, kind, limit \\ 5) when is_integer(build_id) and is_binary(kind) do
    Autogenesis.ReadScope.fetch({:automation_recent, build_id, kind, limit}, fn ->
      from(e in Event, where: e.build_id == ^build_id and e.kind == ^kind, order_by: [desc: e.id], limit: ^limit)
      |> Repo.all()
    end)
  rescue
    _ -> []
  end

  @doc """
  CHECKBACK-PLAN §3: has a SUCCESSFUL `kind` row landed for this build since
  `since`? This is how the platform asks "did the thing I dispatched actually
  happen" without mutating an append-only log: the act writes its row when it
  lands, and this reads for it.

  `ok == true` is load-bearing. A give-up writes the same kind with ok false
  (one name for one mechanic — a page change is a page change whether it
  worked or not), so a reader that ignored the column would read every failure
  as a success.
  """
  def any_since?(build_id, kind, %DateTime{} = since)
      when is_integer(build_id) and is_binary(kind) do
    row =
      from(e in Event,
        where:
          e.build_id == ^build_id and e.kind == ^kind and e.ok == true and
            e.inserted_at >= ^since,
        limit: 1,
        select: e.id
      )
      |> Repo.one()

    case row do
      nil -> false
      _ -> true
    end
  rescue
    _ -> false
  end

  def any_since?(_, _, _), do: false

  @doc "Stamp a successful fire onto the rule (and bump its counter)."
  def mark_rule_fired(rule_id) when is_integer(rule_id) do
    now = DateTime.utc_now()

    from(r in "notification_rules", where: r.id == ^rule_id)
    |> Repo.update_all(set: [last_fired_at: now, last_error: nil], inc: [fire_count: 1])

    :ok
  rescue
    _ -> :ok
  end

  def mark_rule_fired(_), do: :ok

  @doc "Stamp the most recent effect/eval failure onto the rule."
  def mark_rule_error(rule_id, msg) when is_integer(rule_id) do
    text = msg |> to_string() |> String.slice(0, 250)

    from(r in "notification_rules", where: r.id == ^rule_id)
    |> Repo.update_all(set: [last_error: text])

    :ok
  rescue
    _ -> :ok
  end

  def mark_rule_error(_, _), do: :ok

  @doc """
  What this owner has sent from this app's "Notify others", newest first.

  Broadcasts fan out to one delivery row PER RECIPIENT, which is the wrong
  shape for "what did I send" — you'd read the same message back five times
  and still not know how many people got it. So the send itself is logged once,
  and this reads that log.

  Bounded by the same 30-day prune as the rest of the log: this is "what have I
  said lately", not an archive.
  """
  def list_broadcasts(build_id, user_id, limit \\ 20)

  def list_broadcasts(build_id, user_id, limit)
      when is_integer(build_id) and is_integer(user_id) do
    from(e in Event,
      where:
        e.kind == "broadcast" and e.build_id == ^build_id and
          e.user_id == ^user_id,
      order_by: [desc: e.id],
      limit: ^limit,
      select: %{
        "id" => e.id,
        "detail" => e.detail,
        "ok" => e.ok,
        "sent_at" => e.inserted_at
      }
    )
    |> Repo.all()
  rescue
    _ -> []
  end

  def list_broadcasts(_build_id, _user_id, _limit), do: []

  @doc """
  Every host's sends on one event, newest first, with who sent each – the
  desk's Done (`Plan.done/4`, MESSAGES-PLAN).
  """
  def list_build_broadcasts(build_id, limit \\ 30)

  def list_build_broadcasts(build_id, limit) when is_integer(build_id) do
    from(e in Event,
      where: e.kind == "broadcast" and e.build_id == ^build_id,
      order_by: [desc: e.id],
      limit: ^limit,
      select: %{
        "id" => e.id,
        "user_id" => e.user_id,
        "detail" => e.detail,
        "ok" => e.ok,
        "sent_at" => e.inserted_at
      }
    )
    |> Repo.all()
  rescue
    _ -> []
  end

  def list_build_broadcasts(_build_id, _limit), do: []

  @doc "Prune events older than `days` (called by DataPruner)."
  def prune(days \\ 30) do
    cutoff = DateTime.add(DateTime.utc_now(), -days * 86_400, :second)

    {n, _} = from(e in Event, where: e.inserted_at < ^cutoff) |> Repo.delete_all()
    n
  rescue
    _ -> 0
  end
end
