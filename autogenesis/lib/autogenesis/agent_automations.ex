defmodule Autogenesis.AgentAutomations do
  @moduledoc "Compile and review delegated event alerts using the event's own facts and notification engine."

  alias Autogenesis.{
    AgentEvents,
    AgentEvents.Receipt,
    EventAlert,
    EventFacts,
    Pacing,
    Notifications,
    Repo,
    Sandbox,
    Watch
  }

  alias Autogenesis.MCP.{Input, OAuth}
  alias Autogenesis.AgentAutomations.Reminder

  @event %{"type" => "integer", "minimum" => 1}
  @key %{"type" => "string", "minLength" => 1, "maxLength" => 128}
  @salt "mimi-agent-automation-v1"
  @ttl 900

  def tools do
    [
      %{
        "name" => "preview_automation",
        "description" =>
          "Preview a typed event alert or a published page reminder by reminder_id. Review its condition, timing, recipients and words.",
        "inputSchema" =>
          object(%{"event_id" => @event, "rule" => rule_schema(), "reminder_id" => @key}, [
            "event_id"
          ])
          |> Map.put("oneOf", [%{"required" => ["rule"]}, %{"required" => ["reminder_id"]}])
      },
      %{
        "name" => "activate_automation",
        "description" =>
          "Activate the reviewed alert or reminder. Broadcasts are held for host review and respect the event’s quiet hours. Individually addressed reminders run at the approved time.",
        "inputSchema" =>
          object(
            %{
              "event_id" => @event,
              "preview_token" => %{"type" => "string", "maxLength" => 8192},
              "idempotency_key" => @key
            },
            ~w(event_id preview_token idempotency_key)
          )
      }
    ]
  end

  # The server's EventAlert table decides whether the event actually supports
  # each fact, name, list and time. Untrusted inputs cannot include executor
  # actions, actor IDs, message destinations or a page-edit plan.
  @doc false
  def rule_schema do
    properties = EventAlert.tool().input_schema.properties |> Jason.encode!() |> Jason.decode!()

    properties =
      properties
      |> Map.take(
        ~w(kind fact op value on anchor offset_hours offset_days at by condition list note then tell_everyone)
      )
      |> Map.put("kind", %{"enum" => ~w(count named time still)})
      |> Map.put("value", %{"type" => ["number", "boolean", "string"], "maxLength" => 180})
      |> Map.put("tell_everyone", %{"type" => "string", "minLength" => 1, "maxLength" => 400})
      |> Map.put("note", %{"type" => "string", "maxLength" => 120})
      |> Map.update!("condition", fn c ->
        c
        |> Map.put("additionalProperties", false)
        |> put_in(["properties", "value"], %{
          "type" => ["number", "boolean", "string"],
          "maxLength" => 180
        })
      end)
      |> Map.update!("by", &Map.put(&1, "additionalProperties", false))

    object(properties, ["kind"])
  end

  defp object(properties, required),
    do: %{
      "type" => "object",
      "additionalProperties" => false,
      "properties" => properties,
      "required" => required
    }

  def call(name, args, %{user_id: user, scopes: scopes, grant_id: grant} = actor)
      when is_map(args) and is_integer(user) and is_list(scopes) and is_integer(grant) do
    with %{} = tool <- Enum.find(tools(), &(&1["name"] == name)),
         :ok <- Input.validate(args, tool["inputSchema"]),
         :ok <- scope(actor, "events:write"),
         {:ok, build} <- host(args["event_id"], user) do
      case name do
        "preview_automation" ->
          if args["reminder_id"],
            do: preview_reminder(build, actor, args["reminder_id"]),
            else: preview(build, actor, args["rule"])

        "activate_automation" ->
          Receipt.atomic(
            actor,
            args["idempotency_key"],
            {name, build.id, args["preview_token"]},
            fn ->
              activate(build.id, actor, args["preview_token"])
            end
          )
      end
    else
      nil -> error("unknown_tool", "Unknown automation tool.")
      {:error, reason} -> error("invalid_arguments", reason)
      other -> other
    end
  end

  def call(_, _, _), do: error("forbidden", "An event host must connect their Mimi account.")

  defp host(id, user) do
    case Sandbox.get_build(id) do
      %{} = build ->
        if Sandbox.host?(build, user),
          do: {:ok, build},
          else: error("forbidden", "A current event host is required.")

      _ ->
        error("forbidden", "A current event host is required.")
    end
  end

  defp scope(actor, name) do
    if name in actor.scopes, do: :ok, else: error("insufficient_scope", name)
  end

  defp compile(build, actor, shape) do
    with :ok <- if(shape["tell_everyone"], do: scope(actor, "messages:send"), else: :ok),
         {:ok, ctx} <- EventFacts.preview_context(build.id, actor.user_id),
         {:ok, compiled} <- EventAlert.preview(shape, ctx) do
      {:ok, compiled}
    else
      {:error, reason} -> error("invalid_rule", reason)
      :none -> error("invalid_rule", "Choose an event fact or time condition.")
      other -> other
    end
  end

  defp preview(build, actor, shape) do
    with {:ok, p} <- compile(build, actor, shape) do
      binding = {build.id, actor.grant_id, actor.user_id, shape, signature(p)}

      {:ok,
       %{
         "event_id" => build.id,
         "summary" => p.sentence,
         "detail" => p.detail,
         "already_matches" => p.matched_now,
         "guest_words" => p.words,
         "guest_audience" => if(p.words, do: "everyone"),
         "guest_minimum_hold_minutes" => if(p.words, do: Pacing.of("agent_message").hold),
         "guest_release_if_triggered_now" =>
           if(p.words, do: Pacing.due_at(build, "agent_message") |> DateTime.to_iso8601()),
         "warning" => Watch.acts_warning(build, p.rsvp_act),
         "preview_token" => Phoenix.Token.sign(AutogenesisWeb.Endpoint, @salt, binding),
         "expires_in" => @ttl
       }}
    end
  end

  defp signature(p) do
    :crypto.hash(
      :sha256,
      :erlang.term_to_binary({p.attrs, p.last_matched, p.sentence}, [:deterministic])
    )
  end

  defp preview_reminder(build, actor, id) do
    with {:ok, p} <- Reminder.preview(build, id, actor) do
      binding = {build.id, actor.grant_id, actor.user_id, {:reminder, id}, p.digest}

      {:ok,
       %{
         "event_id" => build.id,
         "reminder_id" => id,
         "schedule" => p.schedule,
         "audience" => p.action["to"],
         "words" => p.action["message"],
         "time_zone" => build.time_zone || "host device offset (UTC if unknown)",
         "channel" => "in_app",
         "preview_token" => Phoenix.Token.sign(AutogenesisWeb.Endpoint, @salt, binding),
         "expires_in" => @ttl
       }}
    end
  end

  defp activate(id, actor, token) do
    with {:ok, {^id, grant, user, shape, digest}}
         when grant == actor.grant_id and user == actor.user_id <-
           Phoenix.Token.verify(AutogenesisWeb.Endpoint, @salt, token, max_age: @ttl),
         {:ok, fresh_actor} <- OAuth.active_actor(grant),
         :ok <- scope(fresh_actor, "events:write"),
         {:ok, build} <- host(id, user) do
      save(build, fresh_actor, shape, digest)
    else
      {:error, code, detail} -> {:error, code, detail}
      _ -> error("preview_expired", "Preview again against the current event.")
    end
  end

  defp save(build, actor, {:reminder, id}, digest) do
    with {:ok, spec} <- Reminder.preview(build, id, actor),
         true <- spec.digest == digest do
      Reminder.persist(build, actor, spec)
    else
      {:error, code, detail} -> {:error, code, detail}
      _ -> error("preview_expired", "The reminder has changed. Preview it again.")
    end
  end

  defp save(build, %{grant_id: grant, user_id: user} = actor, shape, digest) do
    id = build.id

    with {:ok, p} <- compile(build, actor, shape),
         true <- signature(p) == digest do
      attrs =
        p.attrs
        |> Map.merge(%{
          "user_id" => user,
          "build_id" => id,
          "agent_grant_id" => grant,
          "params" => %{"build_id" => id, "viewer_id" => user},
          "channels" => ["in_app"],
          "source_prompt" => p.sentence,
          "last_matched" => p.last_matched
        })
        |> Map.update!("on_fire_actions", &approved_actions(&1, p.shape))

      case Notifications.find_or_create_rule(attrs) do
        {:ok, %{agent_grant_id: origin, user_id: ^user, shape: same} = row, status}
        when is_integer(origin) and same == p.shape ->
          {:ok,
           %{
             "event_id" => id,
             "rule_id" => row.id,
             "job_id" => "alert:#{row.id}",
             "status" => to_string(status),
             "enabled" => row.enabled,
             "summary" => p.sentence
           }}

        {:ok, _, _} ->
          error(
            "rule_conflict",
            "This event already has an alert for that condition. Review it in the host plan."
          )

        {:error, _} ->
          error("rule_refused", "Mimi could not save this alert.")
      end
    else
      {:error, code, detail} -> {:error, code, detail}
      _ -> error("preview_expired", "Preview this rule again against the current event.")
    end
  end

  # Scopes were checked against the exact shape when the host activated it.
  # The event now owns the rule. Worker and test-fire still enforce current
  # event authority and cancellation, including after the client disconnects.
  def for_fire(%{agent_grant_id: origin} = rule, test?) when is_integer(origin) do
    with %Notifications.Rule{} = saved <- Repo.get(Notifications.Rule, rule.id),
         true <-
           (saved.enabled or test?) and saved.user_id == rule.user_id and
             saved.build_id == rule.build_id and saved.shape == rule.shape,
         {:ok, %{cancelled_at: nil} = build} <- host(rule.build_id, rule.user_id),
         :ok <- guest_hold(rule, build, test?) do
      {:ok, Map.update!(rule, :on_fire_actions, &approved_actions(&1, rule.shape))}
    else
      _ -> :skip
    end
  end

  def for_fire(rule, _test?), do: {:ok, rule}

  defp approved_actions(actions, %{"then" => verb}) when verb in ~w(rsvp_open rsvp_close) do
    Enum.filter(List.wrap(actions), &(&1 == %{"type" => "event_action", "verb" => verb}))
  end

  defp approved_actions(_, _), do: []

  defp guest_hold(%{shape: %{"tell_everyone" => words}} = rule, build, false)
       when is_binary(words) do
    attrs = %{
      key: "agent-alert:#{rule.id}:#{rule.fire_count || 0}",
      job: "agent_message",
      title: "Message from your event alert",
      words: words,
      editable: true,
      audience: "everyone",
      verb: "agent_message",
      due_at: Pacing.due_at(build, "agent_message"),
      args: %{"grant_id" => rule.agent_grant_id, "user_id" => rule.user_id}
    }

    case AgentEvents.Host.hold(build, attrs) do
      {state, _} when state in [:known, :new] -> :ok
      _ -> :error
    end
  end

  defp guest_hold(_, _, _), do: :ok

  defp error(code, reason), do: AgentEvents.error(code, reason)
end
