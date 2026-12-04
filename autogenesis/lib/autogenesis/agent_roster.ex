defmodule Autogenesis.AgentRoster do
  @moduledoc """
  Host attendance and admissions through the native event channel.
  The roster grant exposes display names and operational status. Participant
  login tokens and door codes never leave the server in these responses.
  The separate export grant releases the host's normal guest-list CSV, which
  includes contacts and the guest answers used for running the event.
  """
  alias Autogenesis.{AgentEvents, Notifications}
  alias Autogenesis.AgentEvents.Receipt
  import Autogenesis.AgentEvents.HostChannel, only: [channel: 3, host: 2, scope: 2]
  alias Autogenesis.MCP.Input

  @event %{"type" => "integer", "minimum" => 1}
  @key %{"type" => "string", "minLength" => 1, "maxLength" => 128}
  @person %{"type" => "string", "minLength" => 1, "maxLength" => 2048}
  @bool %{"type" => "boolean"}
  @party %{"type" => "integer", "minimum" => 1, "maximum" => 100}
  @day %{"type" => "integer", "minimum" => 0}
  @salt "mimi-host-roster-person-v1"
  @access ~w(answer_join_request approve_rsvp remove_member unban_member)
  @member_ops ~w(check_in_member set_rsvp approve_rsvp remove_member answer_rsvp_questions set_cohost)

  def tools do
    changes = [
      op("check_in_member", %{"person" => @person, "party" => @party, "day" => @day}, ["person"]),
      op(
        "scan_check_in",
        %{"code" => %{"type" => "string", "minLength" => 1, "maxLength" => 500}, "day" => @day},
        ["code"]
      ),
      op("check_in_walk_in", %{"name" => @key, "party" => @party, "day" => @day}, ["name"]),
      op(
        "set_check_in_party",
        %{"check_in_id" => @event, "party" => @party},
        ~w(check_in_id party)
      ),
      op("undo_check_in", %{"check_in_id" => @event}, ["check_in_id"]),
      op(
        "set_rsvp",
        %{
          "person" => @person,
          "status" => %{"enum" => ~w(going maybe no)},
          "plus_ones" => %{"type" => "integer", "minimum" => 0, "maximum" => 99},
          "item" => @key
        },
        ~w(person status)
      ),
      op(
        "answer_rsvp_questions",
        %{
          "person" => @person,
          "answers" => %{
            "type" => "object",
            "additionalProperties" => %{
              "anyOf" => [
                %{"type" => ["string", "boolean", "number"], "maxLength" => 600},
                %{
                  "type" => "array",
                  "maxItems" => 32,
                  "items" => %{"type" => "string", "maxLength" => 120}
                }
              ]
            }
          }
        },
        ~w(person answers)
      ),
      op(
        "approve_rsvp",
        %{"person" => @person, "decision" => %{"enum" => ~w(approve decline)}, "tell" => @bool},
        ~w(person decision)
      ),
      op("answer_join_request", %{"request" => @person, "approve" => @bool}, ~w(request approve)),
      op("remove_member", %{"person" => @person, "ban" => @bool, "tell" => @bool}, ["person"]),
      op("set_cohost", %{"person" => @person, "on" => @bool}, ~w(person on)),
      op("unban_member", %{"ban_id" => @event}, ["ban_id"])
    ]

    [
      tool(
        "list_event_people",
        "Read a host roster, check-in door, bans, or pending admissions. Names have event-bound handles. Contact and sensitive RSVP data require export_event_guest_list.",
        %{"view" => %{"enum" => ~w(roster check_in admissions bans)}, "day" => @day},
        ["view"]
      ),
      tool(
        "manage_event_people",
        "Apply an attendance or membership decision using a handle from list_event_people. Check-ins and RSVP edits require events:write. Access decisions require events:share. Only an owner with events:hosts can appoint co-hosts.",
        %{"change" => %{"oneOf" => changes}, "idempotency_key" => @key},
        ~w(change idempotency_key)
      ),
      tool(
        "export_event_guest_list",
        "Export the host CSV, including guest contacts, RSVP answers, and access or dietary needs. Requires the dedicated roster export grant.",
        %{},
        []
      )
    ]
  end

  defp object(props, required),
    do: %{
      "type" => "object",
      "properties" => props,
      "required" => required,
      "additionalProperties" => false
    }

  defp op(op, props, required),
    do: object(Map.put(props, "op", %{"const" => op}), ["op" | required])

  defp tool(name, description, props, required),
    do: %{
      "name" => name,
      "description" => description,
      "inputSchema" => object(Map.put(props, "event_id", @event), ["event_id" | required])
    }

  def call(name, args, %{scopes: scopes, user_id: user, grant_id: grant} = actor)
      when is_list(scopes) and is_integer(user) and is_integer(grant) and is_map(args) do
    with %{} = t <- Enum.find(tools(), &(&1["name"] == name)),
         :ok <- Input.validate(args, t["inputSchema"]),
         :ok <-
           scope(
             actor,
             if(name == "export_event_guest_list",
               do: "events:roster:export",
               else: "events:roster"
             )
           ),
         {:ok, c} <- host(args["event_id"], actor) do
      case name do
        "list_event_people" ->
          list(args, c, actor)

        "export_event_guest_list" ->
          with {:ok, file} <- channel(c, "export_guest_list", %{"door" => "agent"}),
               do: {:ok, Map.take(file, ~w(filename content mime))}

        "manage_event_people" ->
          change = args["change"]

          with :ok <-
                 scope(
                   actor,
                   operation_scope(change["op"])
                 ),
               :ok <- scope_for_message(change, actor),
               {:ok, normalized} <- resolve(change, c, actor) do
            # Resolve short-lived handles before hashing so a freshly listed
            # handle for the same person replays the same semantic command.
            Receipt.run(actor, args["idempotency_key"], {name, c.build.id, normalized}, fn ->
              with {:ok, fresh} <- host(c.build.id, actor), do: run(normalized, fresh)
            end)
          end
      end
    else
      nil -> error("unknown_tool", "Unknown event people tool.")
      {:error, msg} -> error("invalid_arguments", msg)
      other -> other
    end
  end

  def call(_, _, _), do: error("forbidden", "A host account is required.")

  defp operation_scope("set_cohost"), do: "events:hosts"
  defp operation_scope(op) when op in @access, do: "events:share"
  defp operation_scope(_), do: "events:write"

  defp scope_for_message(%{"tell" => true}, actor), do: scope(actor, "messages:send")

  defp scope_for_message(%{"op" => "answer_rsvp_questions"}, actor),
    do: scope(actor, "messages:send")

  defp scope_for_message(_, _), do: :ok

  defp list(%{"view" => "check_in"} = args, c, actor) do
    with {:ok, door} <- channel(c, "check_in_list", Map.take(args, ["day"])) do
      rows = fn list ->
        Enum.map(list, fn p ->
          Map.take(p, ~w(name status plus_ones party check_in_id checked_in_at))
          |> Map.put("person", handle(actor, c, :member, p["key"]))
        end)
      end

      {:ok,
       door
       |> Map.take(~w(on summary day days))
       |> Map.put("guests", rows.(door["guests"]))
       |> Map.put("walk_ins", rows.(door["walk_ins"]))}
    end
  end

  defp list(%{"view" => "admissions"}, c, actor) do
    joins =
      for j <- Notifications.pending_join_requests(c.build.id),
          do: %{
            "name" => j.name,
            "requested_at" => j.at,
            "request" => handle(actor, c, :join, j.requester_id)
          }

    # This is the native host queue, which also includes already-approved
    # guests asking for extra seats. Only their operational fields leave it.
    queue = AutogenesisWeb.BuildChannel.Components.rsvp_payload(c.build, c.user)["pending"] || []

    waiting =
      for row <- queue,
          do:
            row
            |> Map.take(~w(name status plus_ones more))
            |> Map.put("person", handle(actor, c, :member, row["key"]))

    {:ok, %{"join_requests" => joins, "pending_rsvps" => waiting}}
  end

  defp list(%{"view" => view}, c, actor) do
    with {:ok, result} <- channel(c, "list_members", %{}) do
      if view == "bans" do
        {:ok, %{"bans" => Enum.map(result["banned"], &Map.take(&1, ~w(id name kind)))}}
      else
        {:ok, %{"members" => Enum.map(result["members"], &member(&1, c, actor))}}
      end
    end
  end

  defp member(m, c, actor) do
    m
    |> Map.take(~w(signature_name role is_owner is_cohost rsvp plus_ones))
    |> Map.put("person", handle(actor, c, :member, to_string(m["user_id"])))
  end

  defp handle(_, _, _, nil), do: nil

  defp handle(actor, c, kind, id),
    do:
      Phoenix.Token.encrypt(
        AutogenesisWeb.Endpoint,
        @salt,
        {actor.grant_id, c.build.id, kind, id}
      )

  defp resolve(%{"op" => op, "person" => token} = change, c, actor) when op in @member_ops,
    do: unwrap(Map.delete(change, "person"), token, "member_key", :member, c, actor)

  defp resolve(%{"op" => "answer_join_request", "request" => token} = change, c, actor),
    do: unwrap(Map.delete(change, "request"), token, "requester_id", :join, c, actor)

  defp resolve(change, _, _), do: {:ok, change}

  defp unwrap(params, token, field, kind, c, actor) do
    case Phoenix.Token.decrypt(AutogenesisWeb.Endpoint, @salt, token, max_age: 3600) do
      {:ok, {grant, event, ^kind, id}} when grant == actor.grant_id and event == c.build.id ->
        {:ok, Map.put(params, field, id)}

      _ ->
        error("invalid_handle", "Read the event's people again for a current handle.")
    end
  end

  defp run(%{"op" => operation} = change, c) do
    params = Map.delete(change, "op")

    {event, payload} =
      case operation do
        "set_rsvp" ->
          {"rsvp_set_for", params}

        "answer_rsvp_questions" ->
          {"rsvp_answer_for", params}

        "approve_rsvp" ->
          {"rsvp_approve", params}

        "answer_join_request" ->
          {"join_request_answer", params}

        "remove_member" ->
          {"remove_member",
           params |> Map.put("user_id", params["member_key"]) |> Map.delete("member_key")}

        "set_cohost" ->
          {"set_cohost",
           %{"user_id" => params["member_key"], "on" => params["on"], "door" => "agent"}}

        "unban_member" ->
          {"unban_member", params}

        "check_in_member" ->
          {"check_in_member", params}

        "scan_check_in" ->
          {"check_in_scan", Map.put(params, "method", "code")}

        "check_in_walk_in" ->
          {"check_in_walk_in", params}

        "set_check_in_party" ->
          {"check_in_party", %{"id" => params["check_in_id"], "party" => params["party"]}}

        "undo_check_in" ->
          {"check_in_undo", %{"id" => params["check_in_id"]}}
      end

    with {:ok, result} <- channel(c, event, payload) do
      fields = Map.take(result, ~w(result handled))
      row = get_in(result, ["person", "check_in_id"])
      {:ok, fields |> Map.put("applied", true) |> Map.put("check_in_id", row)}
    end
  end

  defp error(code, message), do: AgentEvents.error(code, message)
end
