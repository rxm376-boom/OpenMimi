defmodule Autogenesis.AgentEvents do
  @moduledoc "Delegated event reads, live participation and host operations for the MCP transport."
  alias Autogenesis.{
    Addresses,
    AgentEvents.Host,
    AgentEvents.Interactions,
    AgentEvents.Privacy,
    AgentEvents.Receipt,
    Audiences,
    EventContext,
    Rsvps,
    Sandbox,
    Visibility
  }

  alias AutogenesisWeb.BuildChannel.{Access, Support}

  @read %{"type" => "integer", "minimum" => 1, "description" => "An event this account can open."}
  @str %{"type" => "string"}
  @key Map.merge(@str, %{"minLength" => 1, "maxLength" => 128})
  @ref %{
    "event_id" => @read,
    "event_url" =>
      Map.put(
        @str,
        "description",
        "Mimi event address, including a link shared with this account."
      )
  }
  @write Map.put(@ref, "idempotency_key", @key)
  @specs [
    {"list_events", "events:read", "List this account's accessible events.",
     %{"cursor" => @read, "limit" => %{"type" => "integer", "minimum" => 1, "maximum" => 50}},
     []},
    {"get_event", "events:read",
     "Read event facts, or a page of the agenda or commitments. Guests see their own commitments.",
     Map.merge(@ref, %{
       "section" => %{"enum" => ~w(agenda commitments)},
       "offset" => %{"type" => "integer", "minimum" => 0},
       "limit" => %{"type" => "integer", "minimum" => 1, "maximum" => 40}
     }), []},
    {"list_interactions", "events:read",
     "Discover this guest's current actions, inputs and device handoffs.",
     Map.merge(@ref, %{
       "cursor" => @read,
       "limit" => %{"type" => "integer", "minimum" => 1, "maximum" => 50}
     }), []},
    {"perform_interaction", "events:participate",
     "Perform one discovered interaction as this account.",
     Map.merge(@write, %{"interaction_id" => @str, "input" => %{"type" => "object"}}),
     ~w(interaction_id idempotency_key)},
    {"prepare_event_upload", "events:participate",
     "Prepare a photo, PDF or video for this event’s shared drop. Upload the bytes, then call submit_event_upload.",
     Map.merge(@ref, %{
       "filename" => %{"type" => "string", "minLength" => 1, "maxLength" => 255},
       "content_type" => %{"type" => "string", "minLength" => 1, "maxLength" => 128},
       "size" => %{"type" => "integer", "minimum" => 1}
     }), ~w(filename content_type size)},
    {"submit_event_upload", "events:participate",
     "Submit your completed upload to the shared drop under the host’s moderation policy.",
     Map.merge(@write, %{
       "url" => %{"type" => "string", "minLength" => 1, "maxLength" => 2048},
       "kind" => %{"enum" => ~w(image file video)},
       "caption" => %{"type" => "string", "maxLength" => 500}
     }), ~w(url kind idempotency_key)},
    {"get_share_link", "events:read",
     "Read the host's canonical event address and effective access.", @ref, []},
    {"get_host_plan", "events:read",
     "Read the host's job settings, upcoming sends and event phases.", @ref, []},
    {"set_event_access", "events:share",
     "As owner, choose the effective admission rule for this event.",
     Map.merge(@write, %{
       "visibility" => %{"enum" => ~w(private link domain)},
       "domain" => @str
     }), ~w(idempotency_key visibility)},
    {"share_event", "messages:send",
     "Invite one address using Mimi's consent and delivery rules.",
     Map.put(@write, "email", @str), ~w(idempotency_key email)},
    {"set_host_job", "events:write", "Change a job returned by get_host_plan.",
     Map.merge(@write, %{"job_id" => @str, "position" => %{"enum" => ~w(off ask on handle)}}),
     ~w(idempotency_key job_id position)},
    {"hold_message", "messages:send",
     "Hold up to 500 characters. Mimi returns the exact words, audience and local-hours-adjusted time. The host can stop or edit the message.",
     Map.merge(@write, %{
       "message" => %{"type" => "string", "maxLength" => 500},
       "audience" => @str,
       "send_at" => @str
     }), ~w(idempotency_key message audience)},
    {"withdraw_message", "messages:send", "Withdraw an agent message still held on this event.",
     Map.put(@write, "message_id", @read), ~w(idempotency_key message_id)}
  ]
  @host ~w(get_share_link get_host_plan set_event_access share_event set_host_job hold_message withdraw_message)

  def tools do
    Enum.map(@specs, fn {name, _, description, props, req} ->
      schema = %{
        "type" => "object",
        "properties" => props,
        "required" => req,
        "additionalProperties" => false
      }

      schema =
        if name == "list_events",
          do: schema,
          else:
            Map.put(schema, "oneOf", [
              %{"required" => ["event_id"]},
              %{"required" => ["event_url"]}
            ])

      %{"name" => name, "description" => description, "inputSchema" => schema}
    end)
  end

  def call(tool, args, %{user_id: user, scopes: scopes, grant_id: grant} = actor)
      when is_map(args) and (is_integer(user) or is_nil(user)) and is_list(scopes) and
             not is_nil(grant) do
    case Enum.find(@specs, &(elem(&1, 0) == tool)) do
      {^tool, scope, _, props, required} ->
        cond do
          not bound_actor?(actor) ->
            error("unauthorized", "A verified account or event guest is required.")

          scope not in scopes ->
            error("insufficient_scope", scope)

          not valid_args?(args, props, required) ->
            error(
              "invalid_arguments",
              "Check the tool's required fields, types and allowed values."
            )

          tool == "list_events" ->
            list(args, actor)

          true ->
            event_call(tool, args, actor)
        end

      nil ->
        error("unknown_tool", "Unknown event tool.")
    end
  end

  def call(_, _, _), do: error("unauthorized", "A verified Mimi account is required.")

  defp bound_actor?(%{user_id: n}) when is_integer(n), do: true

  defp bound_actor?(%{user_id: nil, guest_id: g, event_id: id, participant_id: p})
       when is_binary(g) and is_integer(id) and is_integer(p), do: true

  defp bound_actor?(_), do: false

  defp valid_args?(args, props, required) do
    Enum.all?(required, &Map.has_key?(args, &1)) and
      Enum.all?(args, fn {key, value} ->
        case props[key] do
          %{"enum" => values} ->
            value in values

          %{"type" => "integer"} = prop ->
            is_integer(value) and value >= Map.get(prop, "minimum", 1) and
              value <= Map.get(prop, "maximum", 9_223_372_036_854_775_807)

          %{"type" => "string"} = prop ->
            is_binary(value) and byte_size(value) in 1..8192 and
              String.length(value) <= Map.get(prop, "maxLength", 4096)

          %{"type" => "object"} ->
            is_map(value) and map_size(value) <= 64

          _ ->
            false
        end
      end)
  end

  defp event_call(tool, args, actor) do
    with {:ok, ctx} <- authorize(args, actor),
         :ok <- host_access(tool, ctx) do
      cond do
        tool == "get_event" ->
          if args["section"],
            do:
              {:ok,
               Autogenesis.AgentEvents.Sections.read(ctx, args)
               |> Map.put("event_id", ctx.build.id)},
            else: {:ok, get(ctx)}

        tool == "list_interactions" ->
          {:ok, Interactions.list(ctx, args)}

        tool == "prepare_event_upload" ->
          Autogenesis.AgentEvents.Media.prepare(ctx, args)

        tool == "get_share_link" ->
          {:ok, Host.address(ctx.build)}

        tool == "get_host_plan" ->
          {:ok, Privacy.redact(Host.plan(ctx.build, actor.user_id, actor.scopes))}

        true ->
          request = {tool, Map.delete(args, "idempotency_key")}

          write = fn ->
            with {:ok, fresh} <- authorize(args, actor), :ok <- host_access(tool, fresh) do
              if tool == "perform_interaction" do
                context =
                  Map.merge(fresh, %{
                    record_request: {actor.grant_id, args["idempotency_key"]},
                    reauthorize: fn -> authorize(args, actor) end
                  })

                Interactions.perform(context, args["interaction_id"], args["input"] || %{})
              else
                if tool == "submit_event_upload",
                  do: Autogenesis.AgentEvents.Media.submit(fresh, args),
                  else: Host.write(tool, args, fresh, actor)
              end
            end
          end

          if tool in ["set_event_access", "withdraw_message", "set_host_job"] do
            Receipt.atomic(actor, args["idempotency_key"], request, write)
          else
            Receipt.run(actor, args["idempotency_key"], request, write, fn ->
              if tool == "perform_interaction",
                do: Interactions.recover(ctx, args, actor),
                else: Host.recover(tool, args, ctx, actor)
            end)
          end
      end
    end
  end

  defp host_access(tool, %{role: role}) when tool in @host and role not in ["owner", "cohost"],
    do: error("forbidden", "A host must perform this action.")

  defp host_access("set_event_access", %{role: role}) when role != "owner",
    do: error("forbidden", "Only the owner can change event access.")

  defp host_access(_, _), do: :ok

  @doc false
  def authorize(args, actor) do
    with {:ok, id, token} <- ref(args),
         true <- is_integer(actor.user_id) or actor.event_id == id,
         {:ok, build, rel} <- admission(id, token, actor),
         tier when is_binary(tier) <- Visibility.viewer_tier(build.visibility, rel) do
      {:ok,
       %{
         build: build,
         user: actor.user_id,
         identity: actor.user_id || actor.guest_id,
         scopes: actor.scopes,
         tier: tier,
         role: role(build.id, rel, actor)
       }}
    else
      {:error, "invalid_arguments", _} = e -> e
      _ -> error("event_unavailable", "This account cannot open that event at this address.")
    end
  end

  defp role(id, relationship, actor) do
    cond do
      relationship == :owner -> "owner"
      Sandbox.cohost?(id, actor.user_id) -> "cohost"
      relationship == :member -> "member"
      is_binary(Map.get(actor, :guest_id)) -> "guest"
      true -> "visitor"
    end
  end

  defp admission(id, token, %{user_id: user}) when is_integer(user),
    do: Access.authorize_join(id, user, nil, nil, token)

  defp admission(id, token, %{guest_id: guest, participant_id: participant}) do
    # The event-bound grant proves the door this named participant already
    # passed. Recheck that the same participant still holds it before each call.
    with %{id: ^participant} <- Autogenesis.Participants.get(id, guest),
         %{} = build <- Sandbox.get_build(id),
         {:ok, b, _} <- Access.authorize_join(id, nil, guest, nil, token || build.share_token) do
      rel = if Autogenesis.Participants.full?(id, guest), do: :member, else: :guest
      {:ok, b, rel}
    end
  end

  defp ref(%{"event_id" => _, "event_url" => _}),
    do: error("invalid_arguments", "Supply one event_id or event_url.")

  defp ref(%{"event_id" => id}), do: {:ok, id, nil}

  defp ref(%{"event_url" => url}) do
    base =
      URI.parse(Application.get_env(:autogenesis, :public_web_base_url, "http://localhost:3000"))

    uri = URI.parse(url)
    segments = String.split(uri.path || "", "/", trim: true)

    build =
      case {uri.host, segments} do
        {host, ["e", token]} when host == base.host ->
          Sandbox.get_build_by_token(token)

        {host, [handle, path]} when host == base.host ->
          Addresses.resolve(handle, path)

        {host, []} when is_binary(host) ->
          suffix = "." <> base.host

          if String.ends_with?(host, suffix),
            do: Sandbox.get_build_by_slug(String.trim_trailing(host, suffix))

        _ ->
          nil
      end

    if build && uri.scheme == base.scheme && uri.port == base.port && is_nil(uri.userinfo),
      do: {:ok, build.id, build.share_token},
      else: {:error, :denied}
  end

  defp ref(_), do: error("invalid_arguments", "Supply an event_id or event_url.")

  defp list(args, %{user_id: nil, event_id: id} = actor) do
    with {:ok, c} <- authorize(%{"event_id" => id}, actor) do
      {:ok,
       %{
         "events" =>
           if(id > (args["cursor"] || 0),
             do: [
               %{"event_id" => id, "title" => Privacy.safe_text(c.build.title), "role" => c.role}
             ],
             else: []
           ),
         "next_cursor" => nil
       }}
    end
  end

  defp list(args, %{user_id: user} = actor) do
    limit = args["limit"] || 20
    cursor = args["cursor"] || 0

    page_size = limit + 1

    found =
      Stream.resource(
        fn -> cursor end,
        fn
          :done ->
            {:halt, :done}

          after_id ->
            rows = Sandbox.page_build_refs(user, after_id, page_size)
            next = if length(rows) == page_size, do: List.last(rows).id, else: :done
            {rows, next}
        end,
        fn _ -> :ok end
      )
      |> Stream.flat_map(fn b ->
        case Access.listed_relationship(b, user) do
          {:ok, relationship} ->
            [
              %{
                "event_id" => b.id,
                "title" => Privacy.safe_text(b.title),
                "role" => role(b.id, relationship, actor)
              }
            ]

          :denied ->
            []
        end
      end)
      |> Enum.take(page_size)

    events = Enum.take(found, limit)

    {:ok,
     %{
       "events" => events,
       "next_cursor" => if(length(found) > limit, do: List.last(events)["event_id"])
     }}
  end

  defp get(c) do
    facts = EventContext.for_build(c.build, c.identity)

    %{
      "event_id" => c.build.id,
      "role" => c.role,
      "visibility" => c.build.visibility,
      "revision" => revision(c),
      "facts" =>
        facts
        |> Map.take(
          ~w(title lifecycle date end_date when starts_at phase venue address arrival_note locked_line channel join_url join_locked capacity rsvp_deadline cost_per_person currency)
        )
        |> Privacy.redact(),
      "my_rsvp" => personal_rsvp(c)
    }
  end

  def personal_rsvp(c) do
    case Rsvps.get(c.build.id, c.identity) do
      nil ->
        nil

      r ->
        %{
          "status" => r.status,
          "approval" => r.approval,
          "plus_ones" => r.plus_ones,
          "awaiting_payment" => Autogenesis.Payment.waiting_on_it?(c.build, r)
        }
    end
  end

  def check_dispatch_revision(%{assigns: %{agent_revision: expected, viewer_tier: tier}}, build) do
    if revision(%{tier: tier, build: build}) == expected,
      do: :ok,
      else: {:error, :stale_agent_interaction}
  end

  def check_dispatch_revision(_, _), do: :ok

  def revision(c),
    do:
      :crypto.hash(:sha256, [c.tier, ":", c.build.raw_code || ""])
      |> Base.url_encode64(padding: false)

  def surface(c) do
    full = Support.decode_ast(c.build)
    {Audiences.resolve(full, c.tier), Audiences.state_namespace(full, c.tier)}
  end

  def error(code, message), do: {:error, code, %{"message" => message}}
end
