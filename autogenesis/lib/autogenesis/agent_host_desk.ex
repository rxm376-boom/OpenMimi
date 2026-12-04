defmodule Autogenesis.AgentHostDesk do
  @moduledoc "The host's saved answers, page automations and personal event alerts over MCP."

  import Ecto.Query

  alias Autogenesis.{
    AgentAutomations,
    AgentEvents,
    Answers,
    Automations,
    Notifications,
    Repo,
    Sandbox,
    Watch
  }

  alias Autogenesis.AgentEvents.Receipt
  alias Autogenesis.MCP.Input
  alias Autogenesis.Notifications.Rule

  @event %{"type" => "integer", "minimum" => 1}
  @id %{"type" => "string", "minLength" => 1, "maxLength" => 128}
  @text %{"type" => "string", "minLength" => 1, "maxLength" => 600}
  @question %{"type" => "string", "minLength" => 1, "maxLength" => 200}
  @positive %{"type" => "integer", "minimum" => 1}
  @index %{"type" => "integer", "minimum" => 0}
  @token %{"type" => "string", "minLength" => 1, "maxLength" => 8192}
  @channel_list %{
    "type" => "array",
    "items" => %{"enum" => ~w(in_app email push)},
    "maxItems" => 3
  }
  @receipt %{"idempotency_key" => @id}
  @salt "mimi-host-alert-change-v1"
  @reads ~w(list_saved_answers list_event_automations)

  def tools do
    answer = %{
      "oneOf" => [
        operation(
          "save",
          %{"id" => @id, "question" => @question, "answer" => @text},
          ~w(question answer)
        ),
        operation("approve", %{"id" => @id}, ["id"]),
        operation("delete", %{"id" => @id}, ["id"]),
        operation("approve_all", %{}, [])
      ]
    }

    # Page automation ids are strings (including zero-based condition ids).
    # An alert is owned by one account and has a numeric rule id.
    target = %{
      "oneOf" => [
        object(%{"kind" => %{"const" => "alert"}, "id" => @positive}, ~w(kind id)),
        object(
          %{"kind" => %{"enum" => ~w(scheduled reminder condition once)}, "id" => @id},
          ~w(kind id)
        )
      ]
    }

    change = %{
      "oneOf" => [
        operation("apply_preview", %{"preview_token" => @token}, ["preview_token"]),
        operation("channels", %{"channels" => @channel_list}, ["channels"]),
        operation(
          "cadence",
          %{"minutes" => %{"type" => "integer", "minimum" => 1, "maximum" => 10080}},
          ["minutes"]
        ),
        operation(
          "daily",
          %{
            "minute" => integer(0, 1439),
            "utc_offset_minutes" => integer(-840, 840),
            "weekdays" => %{"type" => "array", "items" => integer(1, 7), "maxItems" => 7}
          },
          ~w(minute utc_offset_minutes)
        ),
        operation("message", %{"text" => @text, "index" => @index}, ["text"]),
        operation("label", %{"text" => @text}, ["text"]),
        operation(
          "threshold",
          %{"index" => @index, "value" => %{"type" => ["number", "string"], "maxLength" => 180}},
          ~w(index value)
        )
      ]
    }

    [
      tool(
        "list_saved_answers",
        "Read suggested and approved answers from the event's host desk.",
        %{},
        []
      ),
      tool(
        "manage_saved_answer",
        "Save, approve or remove answers Mimi can use when guests ask. Approving words requires messages:send.",
        Map.put(@receipt, "change", answer),
        ~w(change idempotency_key)
      ),
      tool(
        "list_event_automations",
        "Inspect the event's page automations and your own alerts, including editable notification text.",
        %{},
        []
      ),
      tool(
        "preview_event_alert_change",
        "Review a replacement event condition and its effects for one of your existing alerts. Apply through update_event_automation.",
        %{"rule_id" => @positive, "rule" => AgentAutomations.rule_schema()},
        ~w(rule_id rule)
      ),
      tool(
        "update_event_automation",
        "Edit an existing rule's cadence, delivery channels, threshold or wording, or apply a reviewed event alert. Page message indexes start at zero.",
        Map.merge(@receipt, %{"target" => target, "change" => change}),
        ~w(target change idempotency_key)
      ),
      tool(
        "delete_event_automation",
        "Remove a page automation or one of your event alerts using its kind and id.",
        Map.put(@receipt, "target", target),
        ~w(target idempotency_key)
      )
    ]
  end

  defp integer(min, max), do: %{"type" => "integer", "minimum" => min, "maximum" => max}

  defp object(props, required),
    do: %{
      "type" => "object",
      "properties" => props,
      "required" => required,
      "additionalProperties" => false
    }

  defp operation(op, props, required),
    do: object(Map.put(props, "op", %{"const" => op}), ["op" | required])

  defp tool(name, description, props, required) do
    %{
      "name" => name,
      "description" => description,
      "inputSchema" => object(Map.put(props, "event_id", @event), ["event_id" | required])
    }
  end

  def call(name, args, %{user_id: user, scopes: scopes, grant_id: grant} = actor)
      when is_integer(user) and is_integer(grant) and is_map(args) and is_list(scopes) do
    with %{} = tool <- Enum.find(tools(), &(&1["name"] == name)),
         :ok <- Input.validate(args, tool["inputSchema"]),
         :ok <- scope(actor, if(name in @reads, do: "events:read", else: "events:write")),
         {:ok, build} <- host(args["event_id"], user) do
      if Map.has_key?(args, "idempotency_key") do
        Receipt.atomic(
          actor,
          args["idempotency_key"],
          {name, Map.delete(args, "idempotency_key")},
          fn ->
            with {:ok, current} <- host(build.id, user), do: perform(name, args, current, actor)
          end
        )
      else
        perform(name, args, build, actor)
      end
    else
      nil -> error("unknown_tool", "Unknown host desk tool.")
      {:error, path} -> error("invalid_arguments", path)
      other -> other
    end
  end

  def call(_, _, _), do: error("forbidden", "A current event host is required.")

  defp host(id, user) do
    build = Sandbox.get_build(id)

    if Sandbox.host?(build, user),
      do: {:ok, build},
      else: error("forbidden", "A current event host is required.")
  end

  defp scope(actor, needed) do
    if needed in actor.scopes, do: :ok, else: error("insufficient_scope", needed)
  end

  defp perform("list_saved_answers", _, build, _), do: {:ok, %{"answers" => Answers.seed(build)}}

  defp perform("manage_saved_answer", %{"change" => change}, build, actor) do
    with :ok <- if(change["op"] == "delete", do: :ok, else: scope(actor, "messages:send")) do
      manage_answer(build, change)
    end
  end

  defp perform("list_event_automations", _, build, actor) do
    rows = Automations.list(build.id) |> Map.values() |> List.flatten()

    automations =
      Enum.map(rows, fn row ->
        messages =
          Automations.messages(build.id, row["kind"], row["id"])
          |> Enum.map(&Map.take(&1, [:n, :text, :preview, :editable, :reason]))

        Map.put(row, "messages", messages)
      end)

    alerts =
      Repo.all(
        from(r in Rule,
          where: r.build_id == ^build.id and r.user_id == ^actor.user_id,
          order_by: r.id
        )
      )

    {:ok, %{"automations" => automations, "alerts" => Enum.map(alerts, &alert_view/1)}}
  end

  defp perform("preview_event_alert_change", args, build, actor) do
    with {:ok, rule} <- alert(build, actor, args["rule_id"]),
         :ok <- outgoing_scope(actor, args["rule"]["tell_everyone"] || guest_alert?(rule)),
         {:ok, preview} <-
           native(Watch.preview(build, actor.user_id, args["rule"], rule_id: rule.id)) do
      {native_token, preview} = Map.pop!(preview, "token")

      binding =
        {build.id, actor.user_id, actor.grant_id, rule.id, alert_version(rule), native_token,
         is_binary(preview["words"]) or guest_alert?(rule)}

      token = Phoenix.Token.sign(AutogenesisWeb.Endpoint, @salt, binding)
      {:ok, Map.merge(preview, %{"rule_id" => rule.id, "preview_token" => token})}
    end
  end

  defp perform(name, %{"target" => %{"kind" => "alert", "id" => id}} = args, build, actor) do
    with {:ok, rule} <- alert(build, actor, id, true) do
      case name do
        "delete_event_automation" ->
          with :ok <- native(Notifications.delete_rule(id, actor.user_id)),
               do: {:ok, %{"deleted" => true}}

        "update_event_automation" ->
          with :ok <- outgoing_scope(actor, guest_alert?(rule)),
               do: update_alert(build, actor, rule, args["change"])
      end
    end
  end

  defp perform(name, %{"target" => %{"kind" => kind, "id" => id}} = args, build, actor) do
    rows = Automations.list(build.id) |> Map.values() |> List.flatten()

    case Enum.find(rows, &(&1["kind"] == kind and to_string(&1["id"]) == id)) do
      nil ->
        error("not_found", "That automation is no longer on this event.")

      row ->
        result =
          case name do
            "delete_event_automation" ->
              Automations.delete(build.id, kind, id)

            "update_event_automation" ->
              with :ok <- outgoing_scope(actor, row["audience"] == "guests"),
                   do: update_page(build.id, kind, id, args["change"])
          end

        case native(result) do
          :ok -> {:ok, %{"target" => args["target"]}}
          {:ok, _} -> {:ok, %{"target" => args["target"]}}
          other -> other
        end
    end
  end

  defp manage_answer(build, %{"op" => "approve_all"}),
    do: {:ok, %{"answers" => Answers.approve_all(build)}}

  defp manage_answer(build, %{"op" => "save"} = change) do
    with :ok <- known_answer(build, change["id"]),
         {:ok, answer} <-
           native(
             Answers.save(
               build,
               %{"id" => change["id"], "q" => change["question"], "a" => change["answer"]},
               "agent"
             )
           ) do
      {:ok, %{"answer" => answer}}
    end
  end

  defp manage_answer(build, %{"op" => op, "id" => id}) do
    with :ok <- known_answer(build, id) do
      if op == "delete" do
        {:ok, %{"answers" => Answers.delete(build, id)}}
      else
        with {:ok, answer} <- native(Answers.approve(build, id)),
             do: {:ok, %{"answer" => answer}}
      end
    end
  end

  defp known_answer(_, nil), do: :ok

  defp known_answer(build, id) do
    if Enum.any?(Answers.list(build), &(&1["id"] == id)),
      do: :ok,
      else: error("not_found", "This answer is no longer on the event.")
  end

  defp alert(build, actor, id, lock \\ false) do
    q =
      from(r in Rule,
        where: r.id == ^id and r.build_id == ^build.id and r.user_id == ^actor.user_id
      )

    case Repo.one(if(lock, do: from(r in q, lock: "FOR UPDATE"), else: q)) do
      nil -> error("not_found", "That alert is unavailable.")
      rule -> {:ok, rule}
    end
  end

  defp alert_view(rule) do
    rule
    |> Map.take(
      ~w(id topic shape enabled display_text message_template trigger_clauses poll_interval_minutes channels)a
    )
    |> Map.put(:editable, Notifications.editability(rule, true))
  end

  defp alert_version(rule) do
    rule
    |> Map.from_struct()
    |> Map.take(
      ~w(shape trigger_clauses trigger_combinator poll_interval_minutes display_text message_template channels enabled on_fire_actions)a
    )
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha256, &1))
  end

  defp guest_alert?(rule) do
    is_binary((rule.shape || %{})["tell_everyone"]) or
      Automations.audience_of(rule.on_fire_actions, :you) == :guests
  end

  defp outgoing_scope(_, v) when v in [false, nil], do: :ok
  defp outgoing_scope(actor, _), do: scope(actor, "messages:send")

  defp update_alert(build, actor, rule, %{"op" => "apply_preview", "preview_token" => token}) do
    expected = {build.id, actor.user_id, actor.grant_id, rule.id, alert_version(rule)}

    with {:ok, {b, u, g, r, signature, held, sends}} <-
           Phoenix.Token.verify(AutogenesisWeb.Endpoint, @salt, token, max_age: 900),
         true <- {b, u, g, r, signature} == expected,
         :ok <- outgoing_scope(actor, sends) do
      native(Watch.commit(build, actor.user_id, held, nil))
    else
      {:error, code, detail} -> {:error, code, detail}
      _ -> error("preview_expired", "Preview the change again against the current alert.")
    end
  end

  defp update_alert(_, actor, rule, change) do
    attrs =
      case change do
        %{"op" => "cadence", "minutes" => m} ->
          %{"poll_interval_minutes" => m}

        %{"op" => "channels", "channels" => ch} ->
          %{"channels" => Enum.uniq(["in_app" | ch])}

        %{"op" => "message", "text" => text} ->
          %{"message_template" => text}

        %{"op" => "label", "text" => text} ->
          %{"display_text" => text}

        %{"op" => "threshold", "index" => idx, "value" => value} ->
          indexes = Notifications.editability(rule, true)["threshold_clauses"]

          if idx in indexes and is_nil(rule.shape),
            do: %{
              "trigger_clauses" =>
                List.update_at(rule.trigger_clauses, idx, &Map.put(&1, "right", value))
            }

        _ ->
          nil
      end

    if attrs do
      with {:ok, saved} <- native(Notifications.update_rule(rule.id, actor.user_id, attrs)),
           do: {:ok, %{"alert" => alert_view(saved)}}
    else
      error(
        "invalid_change",
        "Use preview_event_alert_change for a shaped alert or choose an editable field from list_event_automations."
      )
    end
  end

  defp update_page(b, kind, id, %{"op" => "cadence", "minutes" => m})
       when kind in ~w(scheduled reminder) and m >= 15,
       do: Automations.set_cadence(b, kind, id, m)

  defp update_page(
         b,
         "scheduled",
         id,
         %{"op" => "daily", "minute" => minute, "utc_offset_minutes" => offset} = change
       ),
       do: Automations.set_time_of_day(b, id, minute, offset, change["weekdays"])

  defp update_page(b, kind, id, %{"op" => "channels", "channels" => ch})
       when kind in ~w(scheduled reminder condition),
       do: Automations.set_channels(b, kind, id, ch)

  defp update_page(b, kind, id, %{"op" => "message", "index" => n, "text" => text}),
    do: Automations.set_message(b, kind, id, n, text)

  defp update_page(_, _, _, _),
    do: error("invalid_change", "Choose a supported field for this automation.")

  defp native({:error, msg}) when is_binary(msg), do: error("refused", msg)
  defp native({:error, _}), do: error("refused", "The event could not apply that change.")
  defp native(:none), do: error("refused", "Choose a supported event fact or time condition.")
  defp native(result), do: result
  defp error(code, message), do: AgentEvents.error(code, message)
end
