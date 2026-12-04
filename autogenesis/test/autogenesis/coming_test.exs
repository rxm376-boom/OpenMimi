defmodule Autogenesis.ComingTest do
  @moduledoc """
  UX-AUDIT-10 M2 — the guest's "what is going to reach me about this event".

  `Coming`'s own standard is that a list of things arriving with no way to stop
  any of them reads worse than not showing the list at all. A list that leaves
  arrivals OUT is the same problem one level up, and the ones it left out were
  the event's own sends – the messages a guest is least expecting, because they
  are specific to this event rather than the countdown everybody knows about.

  The mute half is the sharper edge and is NOT fixed by silencing those: a
  reminder about a meal you signed up to cook is not chatter. It is fixed by
  the list and the switch saying the true thing.
  """
  use ExUnit.Case

  alias Autogenesis.{Coming, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)

    unique = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "coming-#{unique}@example.com"})
    {:ok, owner: owner}
  end

  defp build_with(ast, owner) do
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "p",
        raw_code: Jason.encode!(ast),
        owner_id: owner.id,
        title: "Meal train",
        lifecycle: "dated",
        lifecycle_param: Date.to_iso8601(Date.add(Date.utc_today(), 4))
      })

    build
  end

  @page %{"initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => []}}, "state" => %{}}

  test "a page that can message a guest says so, and says muting will not stop it", %{owner: owner} do
    build =
      build_with(
        Map.merge(@page, %{
          "actions" => %{
            "take_a_night" => %{
              "type" => "notify",
              "to" => "$action_payload.member",
              "message" => "Tomorrow is your night to cook."
            }
          }
        }),
        owner
      )

    %{"rows" => rows} = Coming.for_viewer(build, "7")
    assert row = Enum.find(rows, &(&1["id"] == "page"))
    assert row["title"] == "The event itself"
    assert row["detail"] =~ "still reach you if you mute"
    # NOT the message itself: it is written against page bindings, so quoting
    # it here would print "you're up at this".
    refute row["detail"] =~ "$"
  end

  test "an event whose page never messages anybody gets no such row", %{owner: owner} do
    build = build_with(Map.put(@page, "actions", %{"tidy" => %{"type" => "collection_clear", "collection" => "orders"}}), owner)

    %{"rows" => rows} = Coming.for_viewer(build, "7")
    refute Enum.any?(rows, &(&1["id"] == "page"))
  end

  test "a trigger counts too – it is the kind that surprises people most", %{owner: owner} do
    build =
      build_with(
        Map.merge(@page, %{
          "triggers" => [
            %{
              "collection" => "orders",
              "field" => "status",
              "becomes" => "ready",
              "do" => [%{"type" => "notify", "to" => "$action_payload.created_by", "message" => "Your order is up!"}]
            }
          ]
        }),
        owner
      )

    assert %{"rows" => rows} = Coming.for_viewer(build, "7")
    assert Enum.any?(rows, &(&1["id"] == "page"))
  end

  test "a page that only ever messages the host is not something reaching a guest", %{owner: owner} do
    build =
      build_with(
        Map.merge(@page, %{
          "actions" => %{"ping" => %{"type" => "notify", "to" => "$owner", "message" => "Somebody ordered"}}
        }),
        owner
      )

    %{"rows" => rows} = Coming.for_viewer(build, "7")
    refute Enum.any?(rows, &(&1["id"] == "page"))
  end

  test "the list is about the EVENT, never about this reader", %{owner: owner} do
    # `Coming` reads platform facts and nothing about anybody – no brief, no
    # roster, no other person's answer. The rows are the same for every reader
    # and only `muted` is theirs.
    build =
      build_with(
        Map.merge(@page, %{
          "actions" => %{"a" => %{"type" => "notify", "to" => "$action_payload.member", "message" => "You're up."}}
        }),
        owner
      )

    assert Coming.for_viewer(build, "7")["rows"] == Coming.for_viewer(build, "tok_abc")["rows"]
  end
end
