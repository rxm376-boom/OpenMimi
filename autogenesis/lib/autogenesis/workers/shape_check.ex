defmodule Autogenesis.Workers.ShapeCheck do
  @moduledoc """
  CHECKBACK-PLAN §3 — did the page change Mimi dispatched actually arrive?

  SINCE SEP 17 2026 the dispatch is the background addition lane
  (`AdditionRunner.start/4`, `auto: true`), not the evolve described below. The
  question is unchanged — did a "manager_shape" row land — and the lane
  answers it the same way; "in flight" now also means an add planning or
  applying there. The evolve account below still describes the escalated case.

  `Care.act/4` dispatches an automatic add through the ordinary evolve pipeline
  and cannot be told the answer:

    * a give-up ends in `:evolution_failed` with the live tree untouched —
      `Builds.finalize_evolution/3` catches the "__build_failed__" sentinel, so
      a lost change never damages a page, and this module exists to notice it,
      not to protect against it;
    * it RAISES nothing, so `BuildRunner`'s three Oban attempts never engage;
    * `Builds.note_manager_add/2` — the row that means a page really changed —
      runs only on `:evolution_persisted`, so a lost change leaves no row;
    * and the client's `_onEvolutionFailed` only clears a spinner that an
      automatic add never set.

  Nobody is watching an automatic add. Without this, the host turns on "let
  Mimi shape the page", she decides to add the bring list, and nothing ever
  appears — with no row, no push and nothing in the log to explain it.

  NOT A FOURTH ENGINE (RUNNING-PLAN's standing warning). It holds no schedule
  and no rules, it is armed only by the act that needs its answer, and it asks
  one question: did a "manager_shape" row land. Nothing else may enqueue it.

  BOUNDS, because this is the only thing in the manager half that retries
  anything:

    * `@max_tries` 2 — dispatches per card, ever. Then it stops and says so.
    * `@max_checks` 6 — checks per dispatch (an hour), then it stops asking.
    * while an evolve for that build is IN FLIGHT (an open draft, or a queued
      or executing BuildRunner job) it re-arms instead of dispatching, so the
      careful backend being slow is never mistaken for a change being lost.

  `tries` counts DISPATCHES, never page changes. That distinction is what lets
  this act inside the same day the one-page-change-a-day guard closes: a
  dispatch that landed nothing changed nothing.
  """

  use Oban.Worker, queue: :default, max_attempts: 1

  import Ecto.Query
  require Logger

  alias Autogenesis.AutomationLog
  alias Autogenesis.Builds
  alias Autogenesis.PendingAdds
  alias Autogenesis.Repo
  alias Autogenesis.Sandbox
  alias Autogenesis.Shape

  @delay_seconds 600
  @max_tries 2
  @max_checks 6

  def max_tries, do: @max_tries
  def max_checks, do: @max_checks

  @doc """
  Ask again in ten minutes whether this card's page change arrived. `at` is the
  moment of the dispatch this is checking — the row has to have landed AFTER
  it, or a previous add's row would answer for this one.
  """
  def arm(build_id, card, %DateTime{} = at, tries)
      when is_integer(build_id) and is_binary(card) and is_integer(tries) do
    %{
      "build_id" => build_id,
      "card" => card,
      "at" => DateTime.to_iso8601(at),
      "tries" => tries,
      "check" => 1
    }
    |> new(schedule_in: @delay_seconds)
    |> Oban.insert()

    :ok
  rescue
    e ->
      Logger.warning("ShapeCheck.arm failed for build #{build_id}: #{inspect(e)}")
      :ok
  end

  def arm(_, _, _, _), do: :ok

  @doc """
  THE WHOLE DECISION, as a pure function — every branch of this module's
  behaviour is here and none of it needs Oban or a database to test.

  Returns `:done` (it landed, or we are finished asking), `{:rearm, check}`,
  `{:dispatch, tries}` or `:give_up`.
  """
  def decide(landed?, in_flight?, tries, check)
      when is_boolean(landed?) and is_boolean(in_flight?) and is_integer(tries) and
             is_integer(check) do
    cond do
      landed? -> :done
      in_flight? and check < @max_checks -> {:rearm, check + 1}
      # Still working after an hour. Stop asking rather than dispatching a
      # second change on top of one that may yet land — a duplicated block on
      # a live page is worse than a missing one.
      in_flight? -> :done
      tries < @max_tries -> {:dispatch, tries + 1}
      true -> :give_up
    end
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"build_id" => build_id, "card" => card, "at" => at} = args})
      when is_integer(build_id) and is_binary(card) and is_binary(at) do
    tries = normalize_int(args["tries"], 1)
    check = normalize_int(args["check"], 1)

    with {:ok, since, _} <- DateTime.from_iso8601(at),
         {:ok, build} <- fetch_build(build_id) do
      landed? = AutomationLog.any_since?(build_id, "manager_shape", since)

      case decide(landed?, in_flight?(build_id), tries, check) do
        :done -> :ok
        {:rearm, next} -> rearm(args, tries, next)
        {:dispatch, next} -> dispatch(build, card, next)
        :give_up -> give_up(build, card)
      end
    else
      _ -> :ok
    end

    :ok
  end

  def perform(_job), do: :ok

  # ── the three acts ─────────────────────────────────────────────────────────

  defp rearm(args, tries, check) do
    args
    |> Map.merge(%{"tries" => tries, "check" => check})
    |> new(schedule_in: @delay_seconds)
    |> Oban.insert()

    :ok
  rescue
    _ -> :ok
  end

  defp dispatch(build, card, tries) do
    case Shape.card(card) do
      # The lane looks the prompt up itself; this only checks there is one.
      %{prompt: prompt} when is_binary(prompt) and prompt != "" ->
        at = DateTime.utc_now() |> DateTime.truncate(:second)

        Sandbox.Store.put_quiet(build.id, "shape_day", %{
          # KEEP the original day. Rewriting it to today would spend
          # tomorrow's one page change on a retry that crossed midnight.
          "for" => stamped_day(build.id),
          "card" => card,
          "at" => DateTime.to_iso8601(at),
          "tries" => tries
        })

        # THE BACKGROUND LANE, like the first dispatch (Care.act/4, Sep 17
        # 2026). The failed record the first try left on the desk goes first,
        # so the host sees one attempt, not two.
        build.id
        |> PendingAdds.list()
        |> Enum.filter(&(&1["card"] == card and &1["status"] == "failed"))
        |> Enum.each(&PendingAdds.dismiss(build.id, &1["id"]))

        case Autogenesis.Workers.AdditionRunner.start(build, card, build.owner_id, auto: true) do
          {:ok, _} -> arm(build.id, card, at, tries)
          _ -> :ok
        end

      _ ->
        :ok
    end
  rescue
    e ->
      Logger.warning("ShapeCheck.dispatch failed for build #{build.id}: #{inspect(e)}")
      :ok
  end

  defp give_up(build, card) do
    # The SAME kind a landed change writes, with ok: false — one name for one
    # mechanic, and `ok` is the column that already means exactly this. Any
    # reader that ignored it would read a failure as a success, which is why
    # AutomationLog.any_since?/3 requires ok true.
    #
    # NO PUSH, deliberately: a change that did not happen is not news worth a
    # notification, and the desk row that proposed it is still standing —
    # Shape.watch/3 proposes the card because the page LACKS it, so a lost add
    # leaves the host exactly the tap they had before Mimi tried.
    AutomationLog.record("manager_shape", %{
      build_id: build.id,
      user_id: build.owner_id,
      ok: false,
      detail: %{
        "summary" => "Couldn't add #{card_title(card)}",
        "auto" => true,
        "card" => card,
        "undo" => nil
      }
    })

    :ok
  end

  # ── reads ──────────────────────────────────────────────────────────────────

  # An add building in the background lane counts too: planning and applying
  # are the lane's "still working".
  defp in_flight?(build_id) do
    Builds.Draft.active?(build_id) or evolve_queued?(build_id) or PendingAdds.in_flight(build_id) > 0
  rescue
    _ -> false
  end

  defp evolve_queued?(build_id) do
    encoded = Jason.encode!(%{"build_id" => build_id, "kind" => "evolve"})

    row =
      from(j in Oban.Job,
        where:
          j.worker == "Autogenesis.Workers.BuildRunner" and
            j.state in ["available", "scheduled", "executing", "retryable"] and
            fragment("? @> ?::jsonb", j.args, ^encoded),
        limit: 1,
        select: j.id
      )
      |> Repo.one()

    row != nil
  rescue
    _ -> false
  end

  defp fetch_build(build_id) do
    {:ok, Sandbox.get_build!(build_id)}
  rescue
    _ -> :error
  end

  defp stamped_day(build_id) do
    case Sandbox.Store.get_raw(build_id, "shape_day", nil) do
      %{"for" => d} when is_binary(d) -> d
      _ -> Date.to_iso8601(Date.utc_today())
    end
  end

  defp card_title(card) do
    case Shape.card(card) do
      %{title: t} when is_binary(t) -> String.downcase(t)
      _ -> "what the event needed"
    end
  end

  defp normalize_int(n, _default) when is_integer(n), do: n
  defp normalize_int(_, default), do: default
end
