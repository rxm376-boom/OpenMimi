defmodule Autogenesis.AgentEventSectionsTest do
  use ExUnit.Case
  alias Autogenesis.{Accounts, Addresses, AgentEvents, Repo, Sandbox}
  alias Autogenesis.Sandbox.Store

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    host = actor()
    guest = actor()
    other = actor()

    tree = %{
      "agenda" => %{
        "source" => "program",
        "title" => "activity",
        "at" => "starts",
        "detail" => "passcode"
      },
      "claims" => %{
        "source" => "jobs",
        "item" => "work",
        "holder" => "who",
        "holder_key" => "user"
      },
      "state" => %{"program" => [], "jobs" => []},
      "ui" => %{
        "type" => "Page",
        "children" => [
          %{"type" => "List", "items" => "$state.program"},
          %{"type" => "List", "items" => "$state.jobs"}
        ]
      }
    }

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "Volunteer dinner",
        title: "Volunteer dinner",
        raw_code: Jason.encode!(tree),
        owner_id: host.user_id
      })

    {:ok, build} = Sandbox.set_visibility(build.id, "link", host.user_id)

    Store.put_quiet(build.id, "app_state", %{
      "program" => [
        %{"activity" => "Doors open", "starts" => "2027-02-03T18:00:00", "passcode" => "rosebud"},
        %{"activity" => "Supper", "starts" => "2027-02-03T19:00:00", "passcode" => "unlisted"}
      ],
      "jobs" => [
        %{"work" => "Welcome arrivals", "who" => "Pat", "user" => to_string(guest.user_id)},
        %{"work" => "Cook the meal", "who" => "Alex", "user" => to_string(other.user_id)}
      ]
    })

    %{
      build: build,
      tree: tree,
      host: host,
      guest: guest,
      ref: %{"event_url" => Addresses.url_for(build)}
    }
  end

  defp actor do
    {:ok, u} = Accounts.register_user(%{email: "sections-#{Ecto.UUID.generate()}@example.test"})
    %{user_id: u.id, client_id: "mimi-sections", grant_id: u.id, scopes: ["events:read"]}
  end

  test "default facts stay small; paginated schedule includes clock and public title only", c do
    {:ok, info} = AgentEvents.call("get_event", c.ref, c.guest)
    refute Map.has_key?(info, "rows")
    args = Map.merge(c.ref, %{"section" => "agenda", "limit" => 1, "offset" => 0})

    assert {:ok, %{"total" => 2, "next_offset" => 1, "rows" => [first]}} =
             AgentEvents.call("get_event", args, c.guest)

    assert first["title"] == "Doors open" and first["at"] =~ "18:00:00"
    refute Jason.encode!(first) =~ "rosebud"

    assert {:ok, %{"next_offset" => nil, "rows" => [%{"title" => "Supper"}]}} =
             AgentEvents.call("get_event", %{args | "offset" => 1}, c.guest)
  end

  test "host can read who committed; a guest receives only commitments bound to their verified identity",
       c do
    args = Map.put(c.ref, "section", "commitments")
    assert {:ok, %{"rows" => [a, b]}} = AgentEvents.call("get_event", args, c.host)
    assert {a["holder"], b["holder"]} == {"Pat", "Alex"}

    assert {:ok, %{"rows" => [%{"item" => "Welcome arrivals", "mine" => true}]}} =
             AgentEvents.call("get_event", args, c.guest)

    tree = Map.put(c.tree, "scopes", %{"jobs" => %{"read_roles" => ["host"]}})
    Repo.update!(Ecto.Changeset.change(c.build, raw_code: Jason.encode!(tree)))
    assert {:ok, %{"rows" => []}} = AgentEvents.call("get_event", args, c.guest)
  end

  test "a link guest reads the declared external fork; a plan without that section returns explicit empty",
       c do
    tree =
      Map.put(c.tree, "audiences", %{"external" => %{"state" => %{}, "ui" => %{"type" => "Page"}}})

    Repo.update!(Ecto.Changeset.change(c.build, raw_code: Jason.encode!(tree)))

    assert {:ok, %{"supported" => false, "rows" => [], "total" => 0}} =
             AgentEvents.call("get_event", Map.put(c.ref, "section", "agenda"), c.guest)
  end
end
