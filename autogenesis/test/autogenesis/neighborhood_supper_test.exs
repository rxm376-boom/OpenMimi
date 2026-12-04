defmodule Autogenesis.NeighborhoodSupperTest do
  use ExUnit.Case
  import Ecto.Query
  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint
  alias Autogenesis.{
    Accounts,
    Addresses,
    AgentAutomations,
    AgentDrafts,
    AgentEvents,
    Claims,
    InsertTemplates,
    Repo,
    Sandbox
  }

  alias Autogenesis.AgentAutomations.Reminder
  alias Autogenesis.MCP.OAuth
  alias Autogenesis.Notifications.Delivery
  alias Autogenesis.Sandbox.Store
  alias AutogenesisWeb.{BuildChannel, UserSocket}

  @scopes ~w(events:read events:write events:create events:publish events:share events:participate messages:send)
  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    old = Application.get_env(:autogenesis, :mcp_oauth_clients)

    Application.put_env(:autogenesis, :mcp_oauth_clients, %{
      "supper-agent" => %{"name" => "Supper", "redirect_uris" => ["https://example.test/oauth"]}
    })

    on_exit(fn ->
      if old,
        do: Application.put_env(:autogenesis, :mcp_oauth_clients, old),
        else: Application.delete_env(:autogenesis, :mcp_oauth_clients)
    end)

    :ok
  end

  defp actor do
    {:ok, user} = Accounts.register_user(%{email: "supper-#{Ecto.UUID.generate()}@example.test"})
    now = DateTime.utc_now(:second)

    grant =
      Repo.insert!(%OAuth.Grant{
        user_id: user.id,
        client_id: "supper-agent",
        scopes: @scopes,
        resource: OAuth.resource(),
        redirect_uri: "https://example.test/oauth",
        challenge: "fixture",
        code_expires_at: now,
        expires_at: DateTime.add(now, 3600),
        access_hash: :crypto.strong_rand_bytes(32)
      })

    {:ok, a} = OAuth.active_actor(grant.id)
    a
  end

  defp draft(tool, args, actor), do: rpc(tool, args, actor)

  defp rpc(tool, args, actor) do
    request = %{
      "jsonrpc" => "2.0",
      "id" => 1,
      "method" => "tools/call",
      "params" => %{"name" => tool, "arguments" => args}
    }

    assert {:reply, %{result: result}} = Autogenesis.MCP.Server.handle(request, actor)
    refute result.isError, inspect(result.structuredContent)
    result.structuredContent
  end

  defp edit(d, ops, key, a),
    do:
      draft(
        "edit_draft",
        %{
          "draft_id" => d["draft_id"],
          "base_revision" => d["revision"],
          "operations" => ops,
          "idempotency_key" => key
        },
        a
      )

  defp publish_args(d, key),
    do: %{"draft_id" => d["draft_id"], "base_revision" => d["revision"], "idempotency_key" => key}

  defp doc(d, a),
    do: draft("get_draft", %{"draft_id" => d["draft_id"], "view" => "document"}, a)["document"]

  defp reopen(id, key, a),
    do: draft("create_draft", %{"event_id" => id, "idempotency_key" => key}, a)

  defp join_build(build, user) do
    {:ok, _, s} =
      UserSocket
      |> socket("supper:#{user.user_id}", %{user_id: user.user_id})
      |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{
        "share_token" => build.share_token
      })

    s
  end

  defp board(doc, id, label) do
    {:ok, node, initial, extra} = InsertTemplates.materialize_fragment("signup_slots", doc)
    [key] = Map.keys(initial)
    rows = [%{"id" => id, "label" => label, "available" => true, "name" => "", "who" => ""}]

    next =
      doc
      |> put_in(["state", key], rows)
      |> Map.update!("actions", &Map.merge(&1, extra["actions"]))

    {next, node, key}
  end

  defp customize(doc) do
    {doc, main, main_key} = board(doc, "main", "Roast vegetables")
    {doc, side, side_key} = board(doc, "side", "Green salad")
    {doc, carpool, ride_key} = board(doc, "ride", "North-side carpool")

    claims =
      for {src, group} <- [{main_key, "Mains"}, {side_key, "Sides"}, {ride_key, "Rides"}],
          do: %{
            "source" => src,
            "item" => "label",
            "holder" => "name",
            "holder_key" => "who",
            "label" => group
          }

    home = doc["screens"]["home"]["children"]

    section = %{
      "type" => "Section",
      "title" => "Dishes by course",
      "nid" => "supper-dishes",
      "visible_when" => "$state.dishes_enabled",
      "children" => [
        %{"type" => "Section", "title" => "Mains", "children" => [main]},
        %{"type" => "Section", "title" => "Sides", "children" => [side]}
      ]
    }

    after_page = doc["screens"]["after"]

    reminder = %{
      "id" => "dish-check",
      "anchor_nid" => "supper-dishes",
      "action" => %{"type" => "notify", "to" => "$owner", "message" => "Check the supper dishes."},
      "schedule" => %{
        "id" => "dish-check",
        "action_id" => "dish_check",
        "every_minutes" => 60,
        "only_if" => "$state.dishes_enabled"
      }
    }

    document =
      doc
      |> put_in(["state", "dishes_enabled"], true)
      |> Map.put("claims", claims)
      |> Map.put("suggested_reminders", [reminder])
      |> put_in(["actions", "open_carpool"], %{
        "type" => "navigate",
        "screen" => "carpool",
        "open_to" => "everyone"
      })
      |> put_in(["screens", "home", "children"], [
        %{
          "type" => "Section",
          "title" => "Neighborhood supper",
          "treatment" => "accent",
          "children" => home
        },
        section,
        %{"type" => "Button", "label" => "Carpool sign-up", "action_id" => "open_carpool"}
      ])
      |> put_in(["screens", "carpool"], %{
        "type" => "Page",
        "children" => [
          %{"type" => "Section", "title" => "Carpool sign-up", "children" => [carpool]}
        ]
      })

    assert after_page == document["screens"]["after"]

    {document,
     %{main: main_key, side: side_key, ride: ride_key, book_ride: carpool["book_action"]}}
  end

  defp act(ref, a, kind, input, key, contains \\ nil) do
    listed = rpc("list_interactions", ref, a)

    choice =
      Enum.find(listed["interactions"], fn x ->
        x["kind"] == kind and (is_nil(contains) or String.contains?(x["label"], contains))
      end)

    assert choice, inspect(listed)

    rpc(
      "perform_interaction",
      Map.merge(ref, %{
        "interaction_id" => choice["interaction_id"],
        "idempotency_key" => key,
        "input" => input
      }),
      a
    )
  end

  test "Neighborhood supper survives a concurrent human redesign, a decline and the retirement of a commitment list" do
    [host, cohost, claimant, rider] = for _ <- 1..4, do: actor()
    day = Date.utc_today() |> Date.add(14) |> Date.to_iso8601()

    d =
      draft(
        "create_draft",
        %{
          "title" => "Neighborhood supper",
          "facts" => %{"date" => day},
          "idempotency_key" => "blank"
        },
        host
      )

    {document, k} = customize(doc(d, host))
    d = edit(d, [%{"op" => "replace_surface", "document" => document}], "poster", host)

    ids =
      Autogenesis.AstWalker.reduce_nodes(doc(d, host), [], fn node, acc -> [node["nid"] | acc] end)

    assert length(Enum.uniq(ids)) == length(ids)
    p = draft("publish_draft", publish_args(d, "initial"), host)
    id = p["event_id"]

    {:ok, _} =
      AgentEvents.call(
        "set_event_access",
        %{"event_id" => id, "visibility" => "link", "idempotency_key" => "open-door"},
        host
      )

    build = Sandbox.get_build!(id)
    ref = %{"event_url" => Addresses.url_for(build)}
    Sandbox.add_member(build, cohost.user_id, "invite")
    assert {:ok, _} = Sandbox.set_cohost(id, cohost.user_id, true)
    redesign = reopen(id, "open-before-guests", host)

    redesigned =
      edit(
        redesign,
        [%{"op" => "set_title", "title" => "Sunday neighborhood supper"}],
        "rename",
        host
      )

    {:ok, automation} =
      AgentAutomations.call(
        "preview_automation",
        %{"event_id" => id, "reminder_id" => "dish-check"},
        host
      )

    assert {:ok, _} =
             AgentAutomations.call(
               "activate_automation",
               %{
                 "event_id" => id,
                 "preview_token" => automation["preview_token"],
                 "idempotency_key" => "enable"
               },
               host
             )

    act(ref, claimant, "rsvp", %{"status" => "going"}, "yes")
    act(ref, claimant, "claim", %{}, "dish", "Roast vegetables")
    rider_socket = join_build(build, rider)

    assert_reply(
      push(rider_socket, "dispatch_action", %{
        "action_id" => k.book_ride,
        "payload" => %{"id" => "ride"}
      }),
      :ok,
      _,
      5000
    )

    cohost_socket = join_build(build, cohost)

    assert_reply(
      push(cohost_socket, "set_motif_display", %{"text" => "Meet at the long table"}),
      :ok,
      _,
      5000
    )

    assert_reply(push(cohost_socket, "publish_draft", %{}), :ok, _, 5000)

    assert {:error, :event_changed, _} =
             AgentDrafts.call("publish_draft", publish_args(redesigned, "stale"), host)

    rebased =
      reopen(id, "reload-cohost-edits", host)
      |> edit([%{"op" => "set_title", "title" => "Sunday neighborhood supper"}], "reapply", host)

    draft("publish_draft", publish_args(rebased, "accept-redesign"), host)
    assert Sandbox.get_build!(id).motif_display == "Meet at the long table"

    assert {:ok, %{"rows" => commitments}} =
             AgentEvents.call("get_event", Map.put(ref, "section", "commitments"), host)

    assert Enum.sort(Enum.map(commitments, & &1["item"])) == [
             "North-side carpool",
             "Roast vegetables"
           ]

    act(ref, claimant, "rsvp", %{"status" => "no"}, "decline")

    assert Enum.any?(
             Claims.items(Sandbox.get_build!(id)),
             &(&1.item == "Roast vegetables" and not &1.claimed?)
           )

    assert Enum.any?(
             Claims.items(Sandbox.get_build!(id)),
             &(&1.item == "North-side carpool" and &1.claimed?)
           )

    at = DateTime.utc_now(:second)
    {:ok, live} = Reminder.preview(Sandbox.get_build!(id), "dish-check", host)
    configured = Repo.get_by!(Reminder, build_id: id, reminder_id: "dish-check")
    assert configured.enabled and configured.digest == live.digest

    assert Autogenesis.ActionExecutor.condition_true?(
             live.schedule["only_if"],
             Store.get_raw(id, "app_state")
           )

    Reminder.sweep(at)
    assert Repo.reload!(configured).last_run_at != nil

    deliveries = fn ->
      Repo.aggregate(
        from(x in Delivery, where: x.build_id == ^id and x.message == "Check the supper dishes."),
        :count
      )
    end

    assert deliveries.() == 1

    d = reopen(id, "retire-dishes", host)
    original = doc(d, host)

    next =
      original
      |> update_in(
        ["screens", "home", "children"],
        &Enum.reject(&1, fn node -> node["title"] == "Dishes by course" end)
      )
      |> Map.put("claims", Enum.filter(original["claims"], &(&1["source"] == k.ride)))
      |> update_in(["actions"], fn actions ->
        Map.reject(actions, fn {_, a} -> a["target"] in [k.main, k.side] end)
      end)
      |> update_in(["state"], &Map.drop(&1, [k.main, k.side, "dishes_enabled"]))

    retired = edit(d, [%{"op" => "replace_surface", "document" => next}], "remove-section", host)
    report = draft("validate_draft", %{"draft_id" => retired["draft_id"]}, host)
    assert report["valid"], inspect(report)
    assert report["impacts"] != []

    draft(
      "publish_draft",
      Map.put(
        publish_args(retired, "retire"),
        "confirmed_impacts",
        Enum.map(report["impacts"], & &1["id"])
      ),
      host
    )

    assert Enum.any?(Store.get_raw(id, "app_state")[k.main], &(&1["id"] == "main"))
    refute Repo.reload!(configured).enabled
    assert {:error, _, _} = Reminder.preview(Sandbox.get_build!(id), "dish-check", host)
    Reminder.sweep(DateTime.add(at, 7200))
    assert deliveries.() == 1

    assert {:ok, %{"rows" => [%{"item" => "North-side carpool"}]}} =
             AgentEvents.call("get_event", Map.put(ref, "section", "commitments"), host)
  end
end
