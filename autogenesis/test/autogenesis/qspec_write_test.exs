defmodule Autogenesis.QspecWriteTest do
  @moduledoc """
  THE REMEMBERED QUERY IS WRITTEN WHEN IT CHANGES, NOT EVERY TIME IT RUNS (Sep 2026).

  A `collection_query` stores its own spec as `qspec:<name>` so a later
  mutation can replay it (`apply_auto_refresh`). The usual caller is a page's
  `on_mount` load — so every open of a page by anybody upserted the identical
  spec and broadcast it to every viewer's channel, where nothing handles that
  message. Seen in a dev log: opening a memory wrote `qspec:guestbook`.

  Pinned: the same spec twice is one write; a changed spec is written; and the
  replay that is the whole reason for the row still works off it.
  """
  use ExUnit.Case

  alias Autogenesis.{ActionExecutor, Repo, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email:
          "qspec-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "guestbook",
        raw_code:
          Jason.encode!(%{
            "initial_screen" => "home",
            "screens" => %{"home" => %{"type" => "Page", "children" => []}}
          }),
        owner_id: owner.id,
        title: "Guestbook"
      })

    ctx = %{"caller_id" => owner.id, "build_id" => build.id, "is_owner" => true}
    {:ok, build: build, ctx: ctx}
  end

  defp query(limit) do
    %{
      "type" => "collection_query",
      "collection" => "guestbook",
      "target" => "guestbook",
      "order_by" => "created_at",
      "order" => "desc",
      "limit" => limit
    }
  end

  # How many times this process wrote `qspec:guestbook` while `fun` ran.
  defp qspec_writes(fun) do
    me = self()
    ref = make_ref()
    id = "qspec-#{inspect(ref)}"

    :telemetry.attach(
      id,
      [:autogenesis, :repo, :query],
      fn _, _, meta, _ ->
        if self() == me and meta[:source] == "build_stores" and
             String.starts_with?(meta[:query] || "", "INSERT") and
             "qspec:guestbook" in (meta[:params] || []) do
          send(me, ref)
        end
      end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(id)
    end

    count(ref, 0)
  end

  defp count(ref, n) do
    receive do
      ^ref -> count(ref, n + 1)
    after
      0 -> n
    end
  end

  test "the same query run on every open is written once", %{build: build, ctx: ctx} do
    writes =
      qspec_writes(fn ->
        for _ <- 1..3, do: ActionExecutor.execute(query(50), %{}, ctx)
      end)

    assert writes == 1

    assert %{"type" => "collection_query", "limit" => 50} =
             Sandbox.Store.get_raw(build.id, "qspec:guestbook", nil)
  end

  test "a changed query is written", %{build: build, ctx: ctx} do
    ActionExecutor.execute(query(50), %{}, ctx)

    assert qspec_writes(fn -> ActionExecutor.execute(query(10), %{}, ctx) end) == 1
    assert %{"limit" => 10} = Sandbox.Store.get_raw(build.id, "qspec:guestbook", nil)
  end

  test "a later insert still replays the remembered query (the reason the row exists)", %{
    ctx: ctx
  } do
    # limit 1, newest first: after two inserts the replay must show only the
    # second — which a raw mirror of the collection would not.
    ActionExecutor.execute(query(1), %{}, ctx)

    insert = fn text, at ->
      %{
        "type" => "collection_insert",
        "collection" => "guestbook",
        "value_source" => %{"text" => text, "created_at" => at}
      }
    end

    {state, _} = ActionExecutor.execute(insert.("first", "2026-09-01T10:00:00Z"), %{}, ctx)
    {state, _} = ActionExecutor.execute(insert.("second", "2026-09-02T10:00:00Z"), state, ctx)

    assert length(Autogenesis.Collections.list(ctx["build_id"], "guestbook")) == 2
    assert [%{"text" => "second"}] = state["guestbook"]
  end

  test "independent named views refresh on mount, writes and retry; retired views and other surfaces stay isolated",
       %{ctx: ctx} do
    specs =
      for {key, status} <- [{"outstanding", "due"}, {"confirmed", "paid"}], into: %{} do
        {key,
         %{
           "collection" => "dues",
           "where" => [%{"field" => "status", "op" => "eq", "value" => status}]
         }}
      end

    ast = Autogenesis.AstMacros.expand(%{"collection_views" => specs})
    assert Enum.sort(ast["on_mount"]) == ["load_confirmed", "load_outstanding"]
    assert ast["state"] == %{"outstanding" => [], "confirmed" => []}
    refute Map.has_key?(ast, "screens")
    assert Autogenesis.AstMacros.expand(ast) == ast
    assert :ok = Autogenesis.CollectionViews.validate(ast)

    ctx = Map.put(ctx, "ast", ast)

    mount = fn env ->
      Enum.reduce(ast["on_mount"], ast["state"], fn id, state ->
        {next, []} = ActionExecutor.execute(ast["actions"][id], state, env)
        next
      end)
    end

    save = %{
      "type" => "collection_upsert",
      "collection" => "dues",
      "match_key" => "label",
      "match_value" => "Shoe hire",
      "value_source" => %{"label" => "Shoe hire", "status" => "due"}
    }

    state = mount.(ctx)
    {state, []} = ActionExecutor.execute(save, state, ctx)
    assert [%{"status" => "due"}] = state["outstanding"]
    assert [] == state["confirmed"]
    paid = put_in(save, ["value_source", "status"], "paid")
    {state, []} = ActionExecutor.execute(paid, state, ctx)
    {state, []} = ActionExecutor.execute(paid, state, ctx)
    assert state["outstanding"] == []
    assert [%{"status" => "paid"}] = state["confirmed"]
    external = Map.put(ctx, "surface", "external")
    {external_state, []} = ActionExecutor.execute(save, %{}, external)
    assert [%{"status" => "due"}] = external_state["outstanding"]
    assert external_state["confirmed"] == []
    assert [%{"status" => "due"}] = mount.(external)["outstanding"]

    retired = put_in(ctx, ["ast", "actions"], Map.take(ast["actions"], ["load_outstanding"]))
    {fresh, []} = ActionExecutor.execute(save, Map.delete(state, "confirmed"), retired)
    refute Map.has_key?(fresh, "confirmed")
    assert [%{"status" => "due"}] = fresh["outstanding"]
  end

  test "joined views refresh on writes to the embedded collection", %{ctx: ctx} do
    query = %{
      "type" => "collection_query",
      "collection" => "teams",
      "target" => "scoreboard",
      "joins" => [
        %{"type" => "has_many", "collection" => "pins", "foreign_key" => "team", "as" => "rolls"}
      ]
    }

    ctx = Map.put(ctx, "ast", %{"actions" => %{"load_scoreboard" => query}})

    insert = fn coll, record ->
      %{"type" => "collection_insert", "collection" => coll, "value_source" => record}
    end

    {s, _} = ActionExecutor.execute(query, %{}, ctx)
    {s, _} = ActionExecutor.execute(insert.("teams", %{"id" => "blue"}), s, ctx)
    assert [%{"rolls" => []}] = s["scoreboard"]
    {s, _} = ActionExecutor.execute(insert.("pins", %{"team" => "blue", "pins" => 8}), s, ctx)
    assert [%{"rolls" => [%{"pins" => 8}]}] = s["scoreboard"]
  end

  test "named views inherit source, filter, relation and role gates", %{build: build} do
    alias Autogenesis.StateProjection

    views = %{
      "host_dues" => %{"collection" => "dues"},
      "approved" => %{
        "collection" => "guests",
        "where" => [%{"field" => "rating", "op" => "eq", "value" => 10}]
      }
    }

    tree =
      Autogenesis.AstMacros.expand(%{
        "collection_views" => views,
        "scopes" => %{
          "dues" => %{"read_roles" => ["host"]},
          "guests" => %{"hide_fields" => %{"rating" => %{"read_roles" => ["host"]}}}
        },
        "derived_keys" => %{
          "total" => %{"from" => "array_count", "source" => "host_dues"},
          "first_seat" => %{"from" => "array_first", "source" => "occupants"}
        },
        "actions" => %{
          "load" => %{
            "type" => "collection_query",
            "collection" => "seats",
            "target" => "occupants",
            "joins" => [%{"collection" => "dues", "as" => "payment", "local_key" => "guest_id"}]
          }
        }
      })

    scopes =
      AutogenesisWeb.BuildChannel.Writes.scopes_for(%{build | raw_code: Jason.encode!(tree)})

    state = %{
      "host_dues" => [%{"amount" => 20}],
      "total" => 1,
      "approved" => [%{"rating" => 10}],
      "first_seat" => %{"seat" => "A", "payment" => %{"amount" => 20}},
      "occupants" => [%{"seat" => "A", "payment" => %{"amount" => 20}}]
    }

    guest = %{owner?: false, roles: ["guest"], caller_id: "guest"}

    assert StateProjection.project(state, scopes, guest) == %{
             "occupants" => [%{"seat" => "A"}],
             "first_seat" => %{"seat" => "A"}
           }

    assert StateProjection.project(state, scopes, %{guest | owner?: true}) == state
    refute StateProjection.can_read_key?(scopes, "host_dues", guest)
  end

  test "a relation uses the related row's own default privacy rule and contact filters are restricted" do
    alias Autogenesis.{CollectionViews, StateProjection}

    query = %{
      "type" => "collection_query",
      "target" => "seat_map",
      "collection" => "seats",
      "joins" => [%{"collection" => "people", "local_key" => "person_id", "as" => "person"}]
    }

    by_email = %{
      "type" => "collection_query",
      "collection" => "people",
      "target" => "by_email",
      "order_by" => "email"
    }

    scopes = CollectionViews.protect(%{}, %{"actions" => %{"map" => query, "sorted" => by_email}})
    guest = %{owner?: false, caller_id: "guest", roles: ["guest"]}
    theirs = %{"id" => "a", "created_by" => "other", "email" => "fixture@example.invalid"}
    mine = %{"id" => "b", "created_by" => "guest", "email" => "mine@example.invalid"}

    seats = [
      %{"created_by" => "guest", "person" => theirs},
      %{"created_by" => "other", "person" => mine}
    ]

    state = %{"seat_map" => seats, "by_email" => [mine, theirs]}
    projected = StateProjection.project(state, scopes, guest)
    assert [first, second] = projected["seat_map"]
    refute Map.has_key?(first["person"], "email")
    assert second["person"]["email"] == mine["email"]
    refute Map.has_key?(projected, "by_email")
    assert StateProjection.project(state, scopes, %{guest | owner?: true}) == state
  end

  test "a named photo view respects approval and preserves the contributor's own pending photo" do
    alias Autogenesis.{CollectionViews, StateProjection}

    doc =
      Autogenesis.AstMacros.expand(%{
        "collection_views" => %{"wall" => %{"collection" => "photos"}}
      })

    scopes =
      CollectionViews.protect(
        %{
          "photos" => %{
            "row_scope" => "approved",
            "approved" => ["shared"],
            "rejected" => ["removed"],
            "author_field" => "created_by"
          }
        },
        doc
      )

    photos = [
      %{"id" => "shared", "created_by" => "a"},
      %{"id" => "waiting", "created_by" => "b"},
      %{"id" => "own", "created_by" => "c"},
      %{"id" => "removed", "created_by" => "c"}
    ]

    guest = %{owner?: false, roles: ["guest"], caller_id: "c"}
    visible = StateProjection.project(%{"photos" => photos, "wall" => photos}, scopes, guest)
    assert visible["photos"] == visible["wall"]
    assert Enum.map(visible["wall"], & &1["id"]) == ["shared", "own"]
  end

  test "invalid shorthand reports its name and leaves authored values intact" do
    doc = %{
      "actions" => %{"load_dues" => %{"type" => "navigate", "screen" => "other"}},
      "collection_views" => %{"dues" => %{"collection" => "rows"}}
    }

    result = Autogenesis.AstMacros.expand(doc)
    assert result == doc
    assert {:error, [message]} = Autogenesis.CollectionViews.validate(result)
    assert message =~ "dues"
  end
end
