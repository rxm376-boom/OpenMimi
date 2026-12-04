defmodule Autogenesis.AgentModeration do
  @moduledoc "Host-delegated access to Mimi's event moderation desk and manual photo approvals."

  import Ecto.Query

  alias Autogenesis.{
    AgentEvents,
    Memories,
    MemoryApprovals,
    Repo,
    ReviewQueue,
    Running,
    Sandbox,
    Screening
  }

  alias Autogenesis.AgentEvents.Receipt
  alias Autogenesis.MCP.Input
  alias Autogenesis.Screening.Check
  alias AutogenesisWeb.BuildChannel

  @event %{"type" => "integer", "minimum" => 1, "maximum" => 9_223_372_036_854_775_807}
  @key %{"type" => "string", "minLength" => 1, "maxLength" => 128}

  def tools do
    settings = %{
      "position" => %{"enum" => ~w(off ask handle)},
      "rules" => %{"type" => "string", "maxLength" => Screening.rules_max()},
      "blur" => %{"type" => "boolean"},
      "photo_approval" => %{"type" => "boolean"}
    }

    [
      tool(
        "list_moderation",
        "Get the moderation policy and pending submissions. Select recent to undo Mimi's decisions, or album to change previous photo approvals. Use each submission's offered decisions.",
        %{
          "view" => %{"enum" => ~w(waiting recent album)},
          "offset" => %{"type" => "integer", "minimum" => 0},
          "limit" => %{"type" => "integer", "minimum" => 1, "maximum" => 50}
        },
        []
      ),
      tool(
        "review_submission",
        "Apply one offered host decision to a current submission. The submitting account cannot review its own contribution using this tool.",
        %{
          "submission_id" => @key,
          "decision" => %{"enum" => Screening.decisions()},
          "idempotency_key" => @key
        },
        ~w(submission_id decision idempotency_key)
      ),
      tool(
        "set_moderation_policy",
        "Change one host moderation setting. Position off disables screening, ask lets Mimi flag issues, and handle lets Mimi act. Photo approval controls manual album review.",
        Map.put(settings, "idempotency_key", @key),
        ["idempotency_key"]
      )
      |> put_in(["inputSchema", "oneOf"], Enum.map(Map.keys(settings), &%{"required" => [&1]}))
    ]
  end

  defp tool(name, description, fields, required) do
    %{
      "name" => name,
      "description" => description,
      "inputSchema" => %{
        "type" => "object",
        "properties" => Map.put(fields, "event_id", @event),
        "additionalProperties" => false,
        "required" => ["event_id" | required]
      }
    }
  end

  def call(name, args, %{user_id: user, scopes: scopes, grant_id: grant} = actor)
      when is_integer(user) and is_integer(grant) and is_list(scopes) and is_map(args) do
    with true <-
           "events:moderate" in scopes ||
             AgentEvents.error("insufficient_scope", "events:moderate"),
         %{} = spec <- Enum.find(tools(), &(&1["name"] == name)),
         :ok <- Input.validate(args, spec["inputSchema"]),
         {:ok, build} <- host(args["event_id"], user) do
      if name == "list_moderation" do
        rows = queue(build, args["view"] || "waiting")
        page = Enum.slice(rows, args["offset"] || 0, args["limit"] || 25)

        {:ok,
         %{
           "policy" => policy(build),
           "count" => length(rows),
           "submissions" => Enum.map(page, &elem(&1, 0))
         }}
      else
        Receipt.run(actor, args["idempotency_key"], {name, args}, fn ->
          with {:ok, fresh} <- host(build.id, user), do: change(name, args, fresh, user)
        end)
      end
    else
      nil -> AgentEvents.error("unknown_tool", "Unknown moderation tool.")
      {:error, why} -> AgentEvents.error("invalid_arguments", why)
      reject -> reject
    end
  end

  def call(_, _, _), do: AgentEvents.error("forbidden", "A host's Mimi account is required.")

  defp host(id, user) do
    with %{} = build <- Sandbox.get_build(id), true <- Sandbox.host?(build, user) do
      {:ok, build}
    else
      _ -> AgentEvents.error("forbidden", "A current event host is required.")
    end
  end

  defp policy(build) do
    position =
      case Screening.mode(build) do
        :tell -> "ask"
        mode -> to_string(mode)
      end

    %{
      "position" => position,
      "rules" => Screening.rules(build),
      "blur" => Screening.blur_on?(build),
      "photo_approval" => build.photo_approval == true
    }
  end

  defp queue(build, view) do
    rules = Screening.rules(build)

    rows =
      case view do
        "recent" -> recent_decisions(build)
        "album" -> decided_photos(build)
        "waiting" -> ReviewQueue.rows(build) ++ manual_photos(build)
      end

    for %{"action" => action} = row <- rows do
      by = action["member_key"]
      # A native desk row may contain a guest's private membership token. Only
      # the presented evidence and decisions cross the agent boundary. Bind the
      # handle to what the host saw, including current house rules.
      id = view <> "." <> submission_id(build.id, row, action, by, rules)

      public =
        row
        |> Map.take(~w(title detail evidence))
        |> Map.merge(Map.take(action, ~w(image blurred_image options)))
        |> Map.put("submission_id", id)

      {public, action}
    end
  end

  defp submission_id(event, row, action, by, rules) do
    # A held file has a freshly signed preview URL on each read. Its immutable
    # screening id binds that media; text evidence is included in full.
    evidence = if action["subject"] == "upload", do: nil, else: row["evidence"]
    binding = {event, row["id"], row["detail"], evidence, by, action["options"], rules}
    :crypto.hash(:sha256, :erlang.term_to_binary(binding)) |> Base.url_encode64(padding: false)
  end

  # Reuse the current undo offered on the host's activity log. Old activity
  # entries whose decision a host already overrode are no longer actionable.
  defp recent_decisions(build) do
    entries =
      for %{"undo" => %{"screening" => id, "decision" => d}} = e <- Running.log(build.id, 100),
          is_integer(id) and d in Screening.decisions(),
          do: {id, d, e["summary"]}

    ids = Enum.map(entries, &elem(&1, 0))

    checks =
      Repo.all(
        from c in Check,
          where: c.build_id == ^build.id and c.id in ^ids and c.decided_by == "mimi"
      )
      |> Map.new(&{&1.id, &1})

    for {id, decision, summary} <- entries, c = checks[id] do
      media = %{subject: c.subject, kind: (c.payload || %{})["kind"], excerpt: c.excerpt}

      %{
        "id" => "screen:" <> to_string(id),
        "title" => summary,
        "detail" => c.description,
        "evidence" => Screening.review_evidence(media),
        "action" => %{
          "kind" => "screen",
          "subject" => c.subject,
          "member_key" => c.author_key,
          "screening_id" => id,
          "options" => [%{"value" => decision, "label" => "Undo"}]
        }
      }
    end
  end

  defp manual_photos(%{photo_approval: true} = build) do
    # Flagged and failed checks already have their own desk actions (including
    # blur). A screening request still in flight finishes before manual review.
    clean =
      if build.screening do
        Repo.all(
          from c in Check,
            where: c.build_id == ^build.id and c.subject == "photo" and c.verdict == "ok",
            select: c.ref
        )
        |> MapSet.new()
      end

    for item <- Memories.pending(build),
        is_nil(clean) or MapSet.member?(clean, item["id"]),
        do: album_row(item, "Photo awaiting approval", ["show", "hide"])
  end

  defp manual_photos(_), do: []

  defp decided_photos(build) do
    if MemoryApprovals.gated?(build) do
      {shown, _, hidden} = Memories.decided(build)

      Enum.map(shown, &album_row(&1, "Approved photo", ["hide"])) ++
        Enum.map(hidden, &album_row(&1, "Hidden photo", ["show"]))
    else
      []
    end
  end

  defp album_row(item, title, options) do
    labels = %{"show" => "Show everyone", "hide" => "Keep hidden"}

    %{
      "id" => "album:" <> item["id"],
      "title" => title,
      "detail" => item["caption"],
      "evidence" => item["url"],
      "action" => %{
        "kind" => "album",
        "ref" => item["id"],
        "member_key" => item["by"],
        "image" => item["url"],
        "options" => Enum.map(options, &%{"value" => &1, "label" => labels[&1]})
      }
    }
  end

  defp change("review_submission", args, build, user) do
    id = args["submission_id"]
    decision = args["decision"]

    with [view, _] when view in ~w(waiting recent album) <- String.split(id, ".", parts: 2),
         {_, row} <-
           Enum.find(queue(build, view), fn {item, _} -> item["submission_id"] == id end),
         true <- Enum.any?(row["options"], &(&1["value"] == decision)),
         :ok <- decide(row, decision, view, build, user) do
      {:ok, %{"submission_id" => id, "decision" => decision}}
    else
      {:error, _, _} = error ->
        error

      _ ->
        AgentEvents.error(
          "submission_changed",
          "Read the moderation queue again for current decisions."
        )
    end
  end

  defp change("set_moderation_policy", args, build, user) do
    {event, params} =
      case args do
        %{"position" => p} ->
          {"mimi_job_set", %{"id" => "watch:screen", "to" => p}}

        %{"rules" => rules} ->
          {"set_screen_rules", %{"text" => rules}}

        %{"blur" => on} ->
          {"set_screen_blur", %{"on" => on}}

        %{"photo_approval" => on} ->
          {"set_event_details", %{"details" => %{"photo_approval" => on}}}
      end

    with :ok <- dispatch(event, params, build, user),
         do: {:ok, %{"policy" => policy(Sandbox.get_build!(build.id))}}
  end

  defp decide(%{"kind" => "screen", "screening_id" => id}, decision, view, build, user) do
    expected = if view == "recent", do: :mimi, else: :waiting

    case Screening.decide(build, id, decision, user, expected) do
      {:ok, _} ->
        :ok

      {:error, _} ->
        AgentEvents.error(
          "submission_changed",
          "Read the moderation queue again for current decisions."
        )
    end
  end

  defp decide(row, decision, _view, build, user) do
    {event, params} = decision_action(row, decision)
    dispatch(event, params, build, user)
  end

  defp decision_action(%{"kind" => "album", "ref" => ref}, decision),
    do: {if(decision == "show", do: "approve_memory", else: "hide_memory"), %{"media_ref" => ref}}

  defp decision_action(%{"kind" => "report", "message_id" => id}, decision),
    do: {"resolve_report", %{"id" => id, "decision" => decision}}

  defp decision_action(%{"kind" => "item_report", "target" => target}, decision),
    do: {"resolve_item_report", %{"target" => target, "decision" => decision}}

  defp dispatch(event, params, build, user) do
    socket = %Phoenix.Socket{assigns: %{build_id: build.id, user_id: user, draft_session: false}}

    case BuildChannel.handle_in(event, params, socket) do
      {:reply, {:ok, _}, _} ->
        :ok

      {:reply, {:error, response}, _} ->
        AgentEvents.error(
          "review_refused",
          response[:message] || response["message"] || "The host action was refused."
        )
    end
  end
end
