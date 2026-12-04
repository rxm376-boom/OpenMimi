defmodule Autogenesis.AgentEventSettingsTest do
  use ExUnit.Case

  alias Autogenesis.{
    Accounts,
    AgentEventSettings,
    Brand,
    Epochs,
    HostOffers,
    Repo,
    Rsvps,
    Sandbox
  }

  alias Autogenesis.MCP.{OAuth, Server}

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})

    user = fn ->
      elem(Accounts.register_user(%{email: "#{Ecto.UUID.generate()}@example.org"}), 1)
    end

    [host, cohost, outsider] = for _ <- 1..3, do: user.()

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "Book Club",
        title: "Book Club",
        owner_id: host.id,
        raw_code:
          ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})
      })

    {:ok, _} =
      Sandbox.set_lifecycle(
        build.id,
        "dated",
        Date.utc_today() |> Date.add(7) |> Date.to_iso8601()
      )

    :ok = Sandbox.add_member(build, cohost.id, "invite")
    {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, true)

    actor = fn u ->
      %{user_id: u.id, grant_id: System.unique_integer([:positive]), scopes: OAuth.scopes()}
    end

    %{event_id: build.id, host: actor.(host), cohost: actor.(cohost), outsider: actor.(outsider)}
  end

  defp call(id, actor, name, args),
    do: AgentEventSettings.call(name, Map.put(args, "event_id", id), actor)

  defp read(id, actor, view), do: call(id, actor, "get_event_settings", %{"view" => view})

  defp preview(id, actor, change),
    do: call(id, actor, "preview_event_setting", %{"change" => change})

  defp save(id, actor, token, key),
    do: call(id, actor, "apply_event_setting", %{"preview" => token, "idempotency_key" => key})

  defp perform(id, actor, change, key) do
    with {:ok, %{"preview" => token}} <- preview(id, actor, change),
         do: save(id, actor, token, key)
  end

  test "published details and private settings have distinct grants, a current host and an exact preview",
       c do
    id = c.event_id
    detail = %{"op" => "details", "fields" => %{"capacity" => 15}}
    write = %{c.host | scopes: ["events:write"]}

    assert {:error, "insufficient_scope", %{"message" => "events:publish"}} =
             preview(id, write, detail)

    assert {:error, "insufficient_scope", %{"message" => "events:share"}} =
             preview(id, write, %{detail | "fields" => %{"share_with" => "everyone"}})

    assert {:error, "forbidden", _} = preview(id, c.outsider, detail)

    assert {:error, "invalid_arguments", _} =
             preview(id, c.host, %{detail | "fields" => %{"owner_id" => c.outsider.user_id}})

    assert {:error, "invalid_arguments", _} =
             preview(id, c.host, %{detail | "fields" => %{"photo_approval" => true}})

    assert {:ok, %{"preview" => token}} = preview(id, c.cohost, detail)
    assert {:error, "invalid_preview", _} = save(id, c.host, token, "different-account")
    {:ok, _} = Sandbox.set_event_details(id, %{"capacity" => 9})
    assert {:error, "stale_preview", _} = save(id, c.cohost, token, "stale")
    assert {:ok, %{"preview" => current}} = preview(id, c.cohost, detail)
    assert {:ok, result} = save(id, c.cohost, current, "capacity")
    assert {:ok, ^result} = save(id, c.cohost, current, "capacity")

    assert {:ok, %{"details" => %{"capacity" => 15, "check_in" => true}}} =
             read(id, c.host, "settings")
  end

  test "owner handoff uses the real two-account offer and cannot be accepted by another grant",
       c do
    id = c.event_id
    scope = "events:ownership"
    poor = %{c.host | scopes: c.host.scopes -- [scope]}
    assert {:error, "insufficient_scope", _} = read(id, poor, "ownership")
    assert {:ok, %{"candidates" => [%{"user_id" => recipient}]}} = read(id, c.host, "ownership")
    assert recipient == c.cohost.user_id
    offer = %{"op" => "offer_ownership", "cohost_id" => recipient, "previous_owner" => "cohost"}
    assert {:error, "insufficient_scope", _} = preview(id, poor, offer)
    assert {:error, "forbidden", _} = preview(id, c.cohost, offer)

    assert {:error, "not_cohost", _} =
             preview(id, c.host, %{offer | "cohost_id" => c.outsider.user_id})

    assert {:ok, _} = perform(id, c.host, offer, "offer")
    assert Sandbox.get_build!(id).owner_id == c.host.user_id
    assert {:ok, %{"host_offer" => %{"for_you" => true}}} = read(id, c.cohost, "ownership")
    answer = %{"op" => "answer_ownership", "accept" => true}
    assert {:error, "gone", _} = preview(id, c.host, answer)
    assert {:ok, %{"preview" => token}} = preview(id, c.cohost, answer)
    assert {:error, "invalid_preview", _} = save(id, c.host, token, "forge")
    assert {:ok, %{"accepted" => true} = result} = save(id, c.cohost, token, "accept")
    assert {:ok, ^result} = save(id, c.cohost, token, "accept")
    assert Sandbox.get_build!(id).owner_id == recipient
    assert Sandbox.cohost?(id, c.host.user_id)
    assert HostOffers.pending(Sandbox.get_build!(id)) == nil
    assert {:error, "forbidden", _} = preview(id, c.host, offer)
  end

  test "withdrawal and decline leave ownership with the original host", c do
    id = c.event_id

    offer = %{
      "op" => "offer_ownership",
      "cohost_id" => c.cohost.user_id,
      "previous_owner" => "leave"
    }

    assert {:ok, _} = perform(id, c.host, offer, "offer")

    assert {:ok, %{"preview" => token}} =
             preview(id, c.cohost, %{"op" => "answer_ownership", "accept" => true})

    assert {:ok, _} = perform(id, c.host, %{"op" => "withdraw_ownership"}, "withdraw")
    assert {:error, "gone", _} = save(id, c.cohost, token, "too-late")
    assert {:ok, _} = perform(id, c.host, offer, "offer-again")

    assert {:ok, %{"accepted" => false}} =
             perform(id, c.cohost, %{"op" => "answer_ownership", "accept" => false}, "decline")

    assert Sandbox.get_build!(id).owner_id == c.host.user_id
  end

  test "series conversion keeps the old day as round one and readback strips member credentials",
       c do
    id = c.event_id
    old = Date.utc_today() |> Date.add(-4) |> Date.to_iso8601()
    {:ok, _} = Sandbox.set_lifecycle(id, "dated", old)
    person = "guest:" <> Ecto.UUID.generate()
    {:ok, _} = Rsvps.set(id, person, %{"status" => "going"})
    assert {:ok, %{"cadences" => [%{"cadence" => rhythm} | _]}} = read(id, c.host, "series")
    change = %{"op" => "change_shape", "shape" => %{"to" => "recurring", "cadence" => rhythm}}
    assert {:error, "forbidden", _} = preview(id, c.cohost, change)

    assert {:ok, %{"preview" => token, "current" => %{"confirm" => %{"body" => _}}}} =
             preview(id, c.host, change)

    assert {:ok, %{"round_closed" => ^old} = result} = save(id, c.host, token, "series")
    assert {:ok, ^result} = save(id, c.host, token, "series")
    assert Sandbox.get_build!(id).lifecycle == "recurring"
    assert Epochs.total(id) == 1
    assert {:ok, %{"rounds" => [%{"date" => ^old}]} = series} = read(id, c.cohost, "series")
    refute Jason.encode!(series) =~ person

    assert {:ok, _} =
             perform(
               id,
               c.cohost,
               %{"op" => "schedule", "fields" => %{"cadence" => "monthly:any"}},
               "schedule"
             )

    assert Sandbox.get_build!(id).lifecycle_param == "monthly:any"
  end

  test "brand and custom address use owner-only native writers; the brand scope is account-wide",
       c do
    id = c.event_id
    brand = %{"op" => "brand", "colors" => ["#336699"]}

    assert {:error, "insufficient_scope", _} =
             preview(id, %{c.host | scopes: c.host.scopes -- ["profile:brand"]}, brand)

    assert {:error, "forbidden", _} = preview(id, c.cohost, brand)

    assert {:error, "invalid_logo", _} =
             preview(id, c.host, Map.put(brand, "logo", "https://example.org/photo.png"))

    assert {:ok, _} = perform(id, c.host, brand, "colors")
    assert Brand.get(Accounts.get_user(c.host.user_id))["colors"] == ["#336699"]

    assert {:ok, %{"brand" => %{"colors" => ["#336699"], "new_events" => false}}} =
             perform(id, c.host, %{"op" => "brand", "new_events" => false}, "future")

    assert {:ok, %{"brand" => cleared}} =
             perform(id, c.host, %{"op" => "brand", "colors" => nil}, "clear")

    refute Map.has_key?(cleared, "colors")
    slug = %{"op" => "slug", "slug" => "book-club-#{id}"}
    assert {:error, "forbidden", _} = preview(id, c.cohost, slug)
    assert {:ok, %{"slug" => address}} = perform(id, c.host, slug, "slug")
    assert Sandbox.get_build!(id).slug == address
    assert {:ok, _} = perform(id, c.host, %{slug | "slug" => ""}, "remove")
    assert Sandbox.get_build!(id).slug == nil
  end

  test "native cancellation sends, care and copying are separately scoped; catalog dispatches the read",
       c do
    id = c.event_id
    poor = %{c.host | scopes: ["events:read", "events:write"]}

    for op <- [
          %{"op" => "cancel_event"},
          %{"op" => "restore_event"},
          %{"op" => "care", "coverage" => true}
        ] do
      assert {:error, "insufficient_scope", %{"message" => "messages:send"}} =
               preview(id, poor, op)
    end

    copy = %{"op" => "copy_event", "people" => "none"}
    assert {:error, "insufficient_scope", _} = preview(id, poor, copy)

    assert {:error, "insufficient_scope", %{"message" => "messages:send"}} =
             preview(id, %{c.host | scopes: c.host.scopes -- ["messages:send"]}, %{
               copy
               | "people" => "yes"
             })

    # Native copies invite existing co-hosts even with no guests selected.
    assert {:error, "insufficient_scope", %{"message" => "messages:send"}} =
             preview(id, %{c.host | scopes: c.host.scopes -- ["messages:send"]}, copy)

    assert {:error, "insufficient_scope", %{"message" => "events:hosts"}} =
             preview(id, %{c.host | scopes: c.host.scopes -- ["events:hosts"]}, copy)

    assert {:ok, %{"preview" => token}} = preview(id, c.host, copy)
    assert {:ok, %{"new_event_id" => new_id} = created} = save(id, c.host, token, "copy")
    assert {:ok, ^created} = save(id, c.host, token, "copy")
    assert new_id != id
    assert Sandbox.get_build!(new_id).owner_id == c.host.user_id

    assert {:reply, %{result: %{structuredContent: %{"schedule" => _}, isError: false}}} =
             Server.handle(
               %{
                 "jsonrpc" => "2.0",
                 "id" => 1,
                 "method" => "tools/call",
                 "params" => %{
                   "name" => "get_event_settings",
                   "arguments" => %{"event_id" => id, "view" => "settings"}
                 }
               },
               c.host
             )
  end

  test "live host settings use the native care, RSVP, cancellation and restoration handlers", c do
    id = c.event_id
    assert {:ok, _} = perform(id, c.host, %{"op" => "care", "weather" => true}, "weather")
    assert Autogenesis.Care.settings_for(Sandbox.get_build!(id))["weather"]
    assert {:ok, _} = perform(id, c.cohost, %{"op" => "rsvp_open", "open" => false}, "closed")
    assert Sandbox.get_build!(id).rsvp_closed
    assert {:ok, _} = perform(id, c.host, %{"op" => "rsvp_open", "open" => true}, "open")
    refute Sandbox.get_build!(id).rsvp_closed

    assert {:ok, _} =
             perform(id, c.cohost, %{"op" => "cancel_event", "reason" => "Storm"}, "storm")

    assert Sandbox.get_build!(id).cancelled_at
    assert eventually(fn -> Autogenesis.Announce.cancel_told(id) == true end)
    assert {:ok, _} = perform(id, c.host, %{"op" => "restore_event"}, "restore")
    refute Sandbox.get_build!(id).cancelled_at

    assert eventually(fn ->
             Enum.any?(
               Autogenesis.AutomationLog.recent(id, "announce"),
               &(&1.detail["kind"] == "restore")
             )
           end)
  end

  test "calling off one round leaves the event running and shows the native audience notice", c do
    id = c.event_id
    {:ok, _} = Sandbox.set_lifecycle(id, "recurring", "daily")
    day = Date.utc_today() |> Date.add(2) |> Date.to_iso8601()
    op = %{"op" => "call_off_round", "date" => day, "note" => "Library closed"}

    assert {:ok, %{"current" => %{"text" => text, "day" => ^day}, "preview" => token}} =
             preview(id, c.cohost, op)

    assert is_binary(text)
    assert {:ok, _} = save(id, c.cohost, token, "closed")
    build = Sandbox.get_build!(id)
    assert Autogenesis.Occurrence.off?(build, Date.from_iso8601!(day))
    refute build.cancelled_at
  end

  test "hosts can put the place decision to the group and take it back through the native page sync",
       c do
    assert {:ok, _} =
             perform(
               c.event_id,
               c.cohost,
               %{"op" => "group_picks", "place" => true},
               "ask-guests"
             )

    assert Sandbox.get_build!(c.event_id).place_vote

    assert {:ok, _} =
             perform(
               c.event_id,
               c.cohost,
               %{"op" => "group_picks", "place" => false},
               "host-decides"
             )

    refute Sandbox.get_build!(c.event_id).place_vote
  end

  defp eventually(check, attempts \\ 150)
  defp eventually(check, 0), do: check.()

  defp eventually(check, n) do
    if check.() do
      true
    else
      Process.sleep(25)
      eventually(check, n - 1)
    end
  end
end
