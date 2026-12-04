defmodule Autogenesis.Intents do
  @moduledoc """
  ASSISTANT-BLUEPRINT §4.2 — the one queue every send Mimi makes by herself
  passes through (Sep 21 2026).

  ## Two kinds of row, one table

    * **held** – a watcher's act on a job the host handed over ("Handle it").
      `Care` decides, writes the row with the exact words and a `due_at` from
      `Autogenesis.Pacing`, and `Workers.IntentRunner` runs it then – after
      checking it is still needed. Until then the host sees it in Coming up
      and can Stop, Edit or Send now.
    * **scheduled** – a clock-driven send that already has its own sender:
      the countdown, a chase moment, the change notice. Nothing runs these
      from here. The sender asks `gate/2` at its moment ("stopped? new
      words?") and reports back with `record_sent/3`. A host who stops or
      rewrites one BEFORE its moment writes the row early; the sender finds it.

  So Coming up is: held rows, plus scheduled sends projected by
  `Autogenesis.Plan` and overlaid with whatever the host already said about
  them here. Done is the sent rows.

  ## What this is not

  Not a fifth engine (RUNNING-PLAN): nothing here decides whether anything
  should happen. The watchers, the countdown and the chase keep deciding on
  their own terms; this is the gate on ACTING, and the record of what was.

  ## The key

  An act's stable identity on its event: `"concern:<id>"` for a watcher's act
  (the concern id is already the dedup key everywhere else), `"arc:d1:<date>"`
  for a countdown line, `"chase:<moment>:<date>"` for a chase moment. A key
  holds ONE row for the life of the event, which is what makes a re-fired
  watcher a no-op and a stop permanent.
  """

  import Ecto.Query
  require Logger

  alias Autogenesis.Repo
  alias Autogenesis.Intents.Intent

  @doc "The row for `key` on this event, or nil."
  def get(build_id, key) when is_integer(build_id) and is_binary(key),
    do: Repo.get_by(Intent, build_id: build_id, key: key)

  def get(_, _), do: nil

  @doc "One row by id, scoped to its event (the channel hands ids back)."
  def fetch(build_id, id) when is_integer(build_id) do
    case to_int(id) do
      n when is_integer(n) -> Repo.get_by(Intent, build_id: build_id, id: n)
      _ -> nil
    end
  end

  # ── held acts ──────────────────────────────────────────────────────────────

  @doc """
  Queue a watcher's act. `attrs` (atom keys): `:key`, `:job`, `:title`,
  `:words`, `:editable`, `:audience`, `:recipients`, `:verb`, `:args`,
  `:concern_id`, `:due_at`, `:measure`.

  Returns `{:new, row}` when this act was not known before (the caller then
  tells the host it is coming), or `{:known, row}` – whatever state it is in.
  A known row that is still held takes the fresher words, count and title
  unless the host edited it; a stopped, sent or skipped one is never revived,
  which is what makes "Stop" mean stop.
  """
  def hold(%{id: build_id}, %{key: key} = attrs) when is_integer(build_id) and is_binary(key) do
    case get(build_id, key) do
      nil ->
        params =
          attrs
          |> Map.take(~w(key job title words editable audience recipients verb args concern_id due_at measure)a)
          |> Map.merge(%{build_id: build_id, kind: "held", state: "held"})

        case %Intent{} |> Intent.changeset(params) |> Repo.insert() do
          {:ok, row} ->
            Autogenesis.Workers.IntentRunner.schedule(row)
            {:new, row}

          # Two lanes racing on the same act: the unique index answers.
          {:error, _} ->
            case get(build_id, key) do
              %Intent{} = row -> {:known, row}
              nil -> {:error, :not_saved}
            end
        end

      %Intent{state: "held", kind: "held", edited: false} = row ->
        fresh = Map.take(attrs, ~w(title words recipients audience args measure)a)
        {:ok, row} = row |> Intent.changeset(fresh) |> Repo.update()
        {:known, row}

      %Intent{} = row ->
        {:known, row}
    end
  rescue
    e ->
      Logger.warning("Intents.hold failed: #{Exception.message(e)}")
      {:error, :failed}
  end

  @doc "Held rows waiting to run, soonest first."
  def held(build_id) when is_integer(build_id) do
    from(i in Intent,
      where: i.build_id == ^build_id and i.state == "held" and i.kind == "held",
      order_by: [asc: i.due_at]
    )
    |> Repo.all()
  rescue
    _ -> []
  end

  def held(_), do: []

  @doc "Every row a host has said something about that is still ahead (for the plan's overlay)."
  def overlay(build_id) when is_integer(build_id) do
    from(i in Intent, where: i.build_id == ^build_id and i.state in ["held", "stopped"])
    |> Repo.all()
    |> Map.new(&{&1.key, &1})
  rescue
    _ -> %{}
  end

  def overlay(_), do: %{}

  @doc "What went, newest first."
  def sent(build_id, limit \\ 20) when is_integer(build_id) do
    from(i in Intent,
      where: i.build_id == ^build_id and i.state == "sent",
      order_by: [desc: i.sent_at],
      limit: ^limit
    )
    |> Repo.all()
  rescue
    _ -> []
  end

  @doc "Held rows past due across every event – the runner's backstop."
  def overdue(now \\ DateTime.utc_now(), limit \\ 200) do
    from(i in Intent,
      where: i.state == "held" and i.kind == "held" and i.due_at <= ^now,
      order_by: [asc: i.due_at],
      limit: ^limit
    )
    |> Repo.all()
  rescue
    _ -> []
  end

  @doc "Move a row on. `fields` may carry sent_at, result, broadcast_id, words, recipients."
  def mark(%Intent{} = row, state, fields \\ %{}) do
    changeset = Intent.changeset(row, Map.put(fields, :state, state))
    if row.verb == "agent_message" do
      # A desk edit, stop and the delivery worker may all have read the same held row.
      # Include the observed state in the WHERE clause even for a same-state edit.
      changeset = %{changeset | filters: Map.put(changeset.filters, :state, row.state)}
      Repo.update(changeset, stale_error_field: :state, force: true)
    else
      Repo.update(changeset)
    end
  end

  # ── scheduled sends: the gate ──────────────────────────────────────────────

  @doc """
  Asked by a scheduled sender at its moment. `:stop` when a host stopped
  this one, `{:go, words}` when they rewrote it, `:go` otherwise.
  """
  def gate(%{id: build_id}, key) when is_integer(build_id) and is_binary(key) do
    case get(build_id, key) do
      %Intent{state: "stopped"} -> :stop
      %Intent{state: "held", edited: true, words: w} when is_binary(w) and w != "" -> {:go, w}
      _ -> :go
    end
  rescue
    _ -> :go
  end

  def gate(_, _), do: :go

  @doc """
  A scheduled sender reports what it sent. Creates the row if the host had
  said nothing about it, so Done lists every send the same way.
  """
  def record_sent(%{id: build_id}, key, attrs) when is_integer(build_id) and is_binary(key) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    fields =
      attrs
      |> Map.take(~w(job title words audience recipients broadcast_id result measure verb)a)
      |> Map.merge(%{state: "sent", sent_at: now})

    case get(build_id, key) do
      nil ->
        %Intent{}
        |> Intent.changeset(Map.merge(fields, %{build_id: build_id, key: key, kind: "scheduled", due_at: now}))
        |> Repo.insert()

      row ->
        # A host's rewrite is what went, so it is what Done shows.
        row |> Intent.changeset(if(row.edited, do: Map.delete(fields, :words), else: fields)) |> Repo.update()
    end
  rescue
    e ->
      Logger.warning("Intents.record_sent failed: #{Exception.message(e)}")
      {:error, :failed}
  end

  # ── the host's controls ────────────────────────────────────────────────────

  @doc """
  Stop one, this once. `attrs` describes it when there is no row yet (a
  countdown line the host stops days ahead). Stopping a held act also stamps
  its concern as told, so the digest does not bring it straight back.
  """
  def stop(%{id: build_id} = build, key, attrs, user_id) when is_integer(build_id) and is_binary(key) do
    result =
      case get(build_id, key) do
        nil ->
          %Intent{}
          |> Intent.changeset(
            attrs
            |> Map.take(~w(job title words audience recipients due_at)a)
            |> Map.merge(%{build_id: build_id, key: key, kind: "scheduled", state: "stopped", by_user_id: user_id})
          )
          |> Repo.insert()

        %Intent{state: s} = row when s in ["held", "stopped"] ->
          mark(row, "stopped", %{by_user_id: user_id})

        _ ->
          {:error, :gone}
      end

    with {:ok, %Intent{concern_id: cid}} when is_binary(cid) <- result do
      Autogenesis.Care.mark_told(build, cid)
    end

    result
  end

  @doc "Undo a stop. A held act goes back in the queue at its time (or now, if that has passed)."
  def resume(%{id: build_id}, key) when is_integer(build_id) and is_binary(key) do
    case get(build_id, key) do
      %Intent{state: "stopped", kind: "held", verb: "agent_message"} = row ->
        Autogenesis.AgentEvents.Host.resume(build_id, row)

      %Intent{state: "stopped", kind: "held"} = row ->
        now = DateTime.utc_now() |> DateTime.truncate(:second)
        due = if row.due_at && DateTime.compare(row.due_at, now) == :gt, do: row.due_at, else: DateTime.add(now, 60, :second)
        {:ok, row} = row |> Intent.changeset(%{state: "held", due_at: due}) |> Repo.update()
        Autogenesis.Workers.IntentRunner.schedule(row)
        {:ok, row}

      %Intent{state: "stopped", kind: "scheduled", edited: true} = row ->
        row |> Intent.changeset(%{state: "held"}) |> Repo.update()

      %Intent{state: "stopped", kind: "scheduled"} = row ->
        Repo.delete(row)

      _ ->
        {:error, :gone}
    end
  end

  @doc """
  Change the words of one, this once. `attrs` describes it when there is no
  row yet. Refused on a row whose words are not one message (a private line
  per person).
  """
  def edit(%{id: build_id}, key, words, attrs, user_id) when is_integer(build_id) and is_binary(key) and is_binary(words) do
    words = words |> String.trim() |> String.slice(0, 1000)

    cond do
      words == "" ->
        {:error, :empty}

      true ->
        case get(build_id, key) do
          nil ->
            %Intent{}
            |> Intent.changeset(
              attrs
              |> Map.take(~w(job title audience recipients due_at)a)
              |> Map.merge(%{build_id: build_id, key: key, kind: "scheduled", state: "held", words: words, edited: true, by_user_id: user_id})
            )
            |> Repo.insert()

          %Intent{editable: false} ->
            {:error, :not_editable}

          %Intent{state: s} = row when s in ["held", "stopped"] ->
            case row.verb do
              "agent_message" ->
                case Autogenesis.AgentEvents.Host.canonical_words(words) do
                  {:ok, text} -> mark(row, row.state, %{words: text, edited: true, by_user_id: user_id})
                  _ -> {:error, :invalid_words}
                end
              _ -> mark(row, row.state, %{words: words, edited: true, by_user_id: user_id})
            end

          _ ->
            {:error, :gone}
        end
    end
  end

  @doc "Record the broadcast id a send minted, so Done can offer Fix."
  def put_broadcast(%Intent{} = row, bid) when is_binary(bid),
    do: row |> Intent.changeset(%{broadcast_id: bid}) |> Repo.update()

  @doc "The JSON a desk reads for one row."
  def json(%Intent{} = i) do
    %{
      "id" => i.id,
      "key" => i.key,
      "job" => i.job,
      "kind" => i.kind,
      "state" => i.state,
      "title" => i.title,
      "words" => i.words,
      "edited" => i.edited,
      "editable" => i.editable,
      "audience" => i.audience,
      "recipients" => i.recipients,
      "at" => iso(i.due_at),
      "sent_at" => iso(i.sent_at),
      "result" => i.result,
      # Fixable where `BuildChannel.Mimi.fix/4` can reach what went: the
      # in-app copies of a send (its broadcast id) or a chat post (its
      # message id). The chat answer was fixable and never said so.
      "fixable" => is_binary(i.broadcast_id) or is_integer((i.args || %{})["message_id"]),
      "measure" => i.measure || %{}
    }
  end

  defp iso(%DateTime{} = d), do: DateTime.to_iso8601(d)
  defp iso(_), do: nil

  defp to_int(n) when is_integer(n), do: n

  defp to_int(s) when is_binary(s) do
    case Integer.parse(s) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp to_int(_), do: nil
end
