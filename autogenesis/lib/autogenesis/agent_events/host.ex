defmodule Autogenesis.AgentEvents.Host do
  @moduledoc false
  import Ecto.Query

  alias Autogenesis.{
    Addresses,
    AgentEvents,
    AgentEvents.MessageQuota,
    EmailConsent,
    EventBrief,
    Pacing,
    Intents,
    Invites,
    Jobs,
    Plan,
    Repo,
    Rsvps,
    Sandbox
  }

  alias Autogenesis.Intents.Intent

  def address(build) do
    host = Autogenesis.Teams.host_id(build)
    handle = Addresses.handle_for(host)

    listing =
      case is_binary(handle) && Autogenesis.PublicPage.host(handle) do
        {:ok, user, true} ->
          upcoming = Enum.any?(Sandbox.list_public_events(host), &(&1.id == build.id))

          past =
            !upcoming &&
              get_in(Autogenesis.PublicPages.get(host), ["layout", "memories"]) != false &&
              Enum.any?(Autogenesis.PublicPage.memories(user), &(&1["id"] == build.id))

          %{
            "public_host_page_url" => Addresses.page_url(handle),
            "listed_as_upcoming" => upcoming,
            "listed_as_memory" => past
          }

        _ ->
          %{
            "public_host_page_url" => nil,
            "listed_as_upcoming" => false,
            "listed_as_memory" => false
          }
      end

    %{
      "event_id" => build.id,
      "discoverability" => Map.put(listing, "share_with", build.share_with || "none"),
      "link_admits_new_visitors" => Autogenesis.Visibility.token_admits?(build.visibility),
      "visibility" => build.visibility,
      "domain" => if(build.visibility == "domain", do: build.door_domain),
      "url" =>
        case Addresses.url_for(build) do
          "" -> nil
          url -> url
        end
    }
  end

  def plan(build, user, scopes \\ ~w(events:write messages:send)) do
    running = Autogenesis.Running.list_json(build, user)
    jobs = Jobs.list(build, user, running)

    alerts =
      for %{"kind" => "alert"} = row <- running do
        %{
          "id" => row["id"],
          "title" => row["title"],
          "position" => if(row["enabled"], do: "on", else: "off"),
          "positions" => Enum.filter(~w(off on), &permitted_position?(row, &1, scopes))
        }
      end

    jobs = if alerts == [], do: jobs, else: jobs ++ [Jobs.alert_control(build, user)]
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)

    suggested =
      Enum.filter(
        ast["suggested_reminders"] || [],
        &Autogenesis.AgentAutomations.Reminder.reachable?(ast, &1)
      )

    run = Plan.run(build, EventBrief.build(build.id), jobs)

    %{
      "jobs" =>
        Enum.map(jobs, fn job ->
          job
          |> Map.take(~w(id title position positions))
          |> Map.update!(
            "positions",
            &Enum.filter(&1, fn pos -> permitted_position?(job, pos, scopes) end)
          )
        end) ++ alerts,
      "suggested_reminder_ids" =>
        for(%{"id" => id} when is_binary(id) <- List.wrap(suggested), do: id),
      "timeline" =>
        Enum.map(Enum.take(run["items"] || [], 30), &Map.take(&1, ~w(label at words lane state))),
      "phases" => run["phases"] || [],
      "recent_message_deliveries" =>
        Repo.all(
          from i in Intent,
            where: i.build_id == ^build.id and i.verb == "agent_message" and i.state != "held",
            order_by: [desc: i.id],
            limit: 30
        )
        |> Enum.map(&held/1),
      "held_messages" =>
        Intents.held(build.id) |> Enum.filter(&(&1.verb == "agent_message")) |> Enum.map(&held/1)
    }
  end

  def write("set_event_access", args, c, _) do
    with {:reply, {:ok, result}, _} <-
           AutogenesisWeb.UserChannel.Helpers.do_set_visibility(
             c.build.id,
             args["visibility"],
             %Phoenix.Socket{assigns: %{user_id: c.user}},
             args["domain"]
           ) do
      {:ok,
       Sandbox.get_build!(c.build.id)
       |> address()
       |> Map.put("link_participants_to_review", result["link_participants"])}
    else
      {:reply, {:error, _}, _} ->
        AgentEvents.error(
          "access_refused",
          "Mimi refused that access setting. A domain door requires a verified eligible domain."
        )
    end
  end

  def write("share_event", args, c, _) do
    case Invites.send_many(c.build, c.user, [%{email: args["email"]}]) do
      {:ok, counts} ->
        {:ok, Map.take(counts, [:sent, :already, :not_ours, :skipped, :invalid, :daily_limit])}

      {:error, reason} ->
        AgentEvents.error("invitation_refused", reason)
    end
  end

  def write("set_host_job", %{"job_id" => id, "position" => position}, c, actor) do
    row =
      if id == "watch:alerts",
        do: Jobs.alert_control(c.build, c.user),
        else: Enum.find(Autogenesis.Running.list_json(c.build, c.user), &(&1["id"] == id))

    cond do
      is_nil(row) ->
        AgentEvents.error("job_refused", "This job is unavailable.")

      not permitted_position?(row, position, actor.scopes) ->
        scope =
          if id == "watch:screen" and "events:moderate" not in actor.scopes,
            do: "events:moderate",
            else: "messages:send"

        AgentEvents.error("insufficient_scope", scope)

      row["kind"] == "alert" and position in ["on", "off"] ->
        case Autogenesis.Running.set_enabled(c.build, id, position == "on", c.user) do
          {:ok, _} -> {:ok, %{"job_id" => id, "position" => position}}
          _ -> AgentEvents.error("job_refused", "This alert is unavailable.")
        end

      true ->
        case Jobs.set(c.build, id, position, c.user) do
          {:ok, before} -> {:ok, %{"job_id" => id, "previous" => before, "position" => position}}
          {:error, reason} -> AgentEvents.error("job_refused", reason)
        end
    end
  end

  def write("hold_message", args, c, actor) do
    with {:ok, audience} <- Rsvps.blast_audience(args["audience"]),
         true <- is_binary(args["audience"]) and args["audience"] != "",
         {:ok, requested} <- requested_at(args["send_at"]),
         false <- Autogenesis.Announce.cancelled?(c.build),
         {status, row} when status in [:new, :known] <-
           hold(c.build, %{
             key: hold_key(actor, args["idempotency_key"]),
             job: "agent_message",
             title: "Message from your agent",
             words: args["message"],
             editable: true,
             audience: audience,
             verb: "agent_message",
             due_at: requested,
             args: %{"grant_id" => actor.grant_id, "user_id" => c.user}
           }) do
      reach = EmailConsent.reach(c.build, audience, c.user)
      {:ok, held(row) |> Map.put("audience_count", reach["people"])}
    else
      {:error, :weekly_cap} ->
        AgentEvents.error(
          "weekly_cap",
          "This hold would exceed the event's two messages per recipient in seven days."
        )

      _ ->
        AgentEvents.error(
          "invalid_message",
          "Supply an active event, a named audience, 1–500 characters, and an optional future ISO 8601 send time. Mimi applies the event's hold and local delivery hours."
        )
    end
  end

  def write("withdraw_message", args, c, _) do
    id = args["message_id"]

    result =
      Repo.transaction(fn ->
        case Repo.one(
               from i in Intent,
                 where: i.id == ^id and i.build_id == ^c.build.id and i.verb == "agent_message",
                 lock: "FOR UPDATE"
             ) do
          %Intent{state: "held"} = row ->
            {:ok, stopped} = Intents.stop(c.build, row.key, %{}, c.user)
            {:ok, held(stopped)}

          %Intent{state: "stopped"} = row ->
            {:ok, held(row)}

          _ ->
            AgentEvents.error("not_held", "This message cannot be withdrawn.")
        end
      end)

    elem(result, 1)
  end

  def recover("hold_message", args, c, actor) do
    case Intents.get(c.build.id, hold_key(actor, args["idempotency_key"])) do
      %Intent{verb: "agent_message"} = row ->
        reach = EmailConsent.reach(c.build, row.audience, c.user)
        {:ok, held(row) |> Map.put("audience_count", reach["people"])}

      _ ->
        :unknown
    end
  end

  def recover(_, _, _, _), do: :unknown

  # Existing rules and schedules may include audience effects. Check the client
  # scope at activation, while the native job still checks the actor's host role.
  defp permitted_position?(%{"id" => "watch:screen"}, _, scopes),
    do: "events:write" in scopes and "events:moderate" in scopes

  defp permitted_position?(row, position, scopes) do
    "events:write" in scopes and
      (position in ["off", "ask"] or "messages:send" in scopes or
         (row["kind"] == "alert" and row["has_alert_effects"] == false) or
         (row["kind"] == "watch" and row["audience"] == "you") or
         (String.starts_with?(row["id"], ["news:", "agent-reminder:", "proposed-reminder:"]) and row["audience"] == "you"))
  end

  defp hold_key(actor, key) do
    hash = :crypto.hash(:sha256, key) |> Base.url_encode64(padding: false)
    "agent:#{actor.grant_id}:#{hash}"
  end

  def canonical_words(words) when is_binary(words) do
    words = String.trim(words)

    if String.length(words) in 1..500 do
      case Autogenesis.ActionExecutor.sanitize_notify_message(words) |> String.trim() do
        "" -> :invalid
        text -> {:ok, text}
      end
    else
      :invalid
    end
  end

  def canonical_words(_), do: :invalid

  def hold(build, attrs) do
    due = paced_at(build, attrs[:due_at])

    with {:ok, words} <- canonical_words(attrs.words) do
      {:ok, result} =
        Repo.transaction(fn ->
          MessageQuota.lock(build.id)

          case Intents.get(build.id, attrs.key) do
            nil ->
              with {:ok, reservation, _} <-
                     MessageQuota.reserve(build, attrs.audience, attrs.args["user_id"], due) do
                Intents.hold(build, %{
                  attrs
                  | words: words,
                    due_at: due,
                    args: Map.merge(attrs.args, reservation)
                })
              end

            row ->
              {:known, row}
          end
        end)

      case result do
        {:new, row} ->
          Autogenesis.Care.heads_up(build, row)
          {:new, row}

        other ->
          other
      end
    end
  end

  def resume(build_id, row) do
    {:ok, result} =
      Repo.transaction(fn ->
        MessageQuota.lock(build_id)
        build = Sandbox.get_build!(build_id)
        due = paced_at(build, row.due_at)

        with {:ok, reservation, _} <-
               MessageQuota.reserve(build, row.audience, row.args["user_id"], due, row.id),
             {:ok, updated} <-
               Intents.mark(row, "held", %{due_at: due, args: Map.merge(row.args, reservation)}) do
          Autogenesis.Workers.IntentRunner.schedule(updated)
          {:ok, updated}
        end
      end)

    result
  end

  defp paced_at(build, requested) do
    earliest = Pacing.due_at(build, "agent_message")
    if is_struct(requested, DateTime) and DateTime.compare(requested, earliest) == :gt do
      Pacing.next_open(build, "agent_message", requested)
    else
      earliest
    end
  end

  defp requested_at(nil), do: {:ok, nil}

  defp requested_at(value) when is_binary(value) do
    with {:ok, time, _} <- DateTime.from_iso8601(value),
         true <- DateTime.compare(time, DateTime.utc_now()) == :gt,
         do: {:ok, time}
  end

  defdelegate deliver(build, row), to: Autogenesis.AgentEvents.Delivery

  defp held(row),
    do: %{
      "message_id" => row.id,
      "message" => row.words,
      "audience" => row.audience,
      "status" => row.state,
      "delivery_id" => row.broadcast_id,
      "result" => row.result,
      "send_at" => row.due_at
    }
end
