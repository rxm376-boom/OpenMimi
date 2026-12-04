defmodule Autogenesis.ShapeTest do
  @moduledoc "MANAGER-PLAN §3: add / tidy proposals and the deterministic tidy apply."
  use ExUnit.Case

  alias Autogenesis.{Repo, Sandbox, Shape}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "shape-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    ast =
      %{
        "initial_screen" => "home",
        "state" => %{"headcount" => 0},
        "actions" => %{},
        "screens" => %{
          "home" => %{
            "type" => "Page",
            "children" => [
              %{"type" => "Rsvp", "title" => "In?", "headcount_target" => "headcount"},
              %{"type" => "Map", "markers" => "$context.event.markers", "height" => 200}
            ]
          }
        }
      }
      |> Autogenesis.NodeIdentity.stamp()

    {:ok, build} =
      Sandbox.create_build(%{prompt: "monthly book club at my flat", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Book club", icon: "📚"})

    {:ok, build} = Sandbox.set_lifecycle(build.id, "recurring", "monthly:15")
    %{build: Sandbox.get_build!(build.id)}
  end

  test "a book club with no food gets tidy proposals and a next-up add", %{build: build} do
    concerns = Shape.watch(%{counts: %{going: 2}, open_questions: []}, build, Date.utc_today())
    ids = Enum.map(concerns, & &1.id)
    assert Enum.any?(ids, &String.starts_with?(&1, "shape:tidy:") and String.ends_with?(&1, ":needs"))
    assert Enum.any?(ids, &String.ends_with?(&1, ":hidden"))
    assert "shape:add:next_up" in ids
    refute "shape:add:bring_list" in ids

    needs = Enum.find(concerns, &String.ends_with?(&1.id, ":needs"))
    assert needs.proposal.kind == :tidy
    assert needs.proposal.value == false
  end

  # WALK-LOG journey 4: "Add split the cost and settle up?" – every card the
  # desk can offer to add has its own question, and it reads as one.
  test "every card the desk can offer to add asks its own question" do
    # Every card id the add rules can name: the fixed rules and the archetype
    # mapping (`card_for/1`), read off the source so a new rule is held too.
    src = Autogenesis.SourceText.read!("lib/autogenesis/shape.ex")
    fixed = Regex.scan(~r/\{[^{}\n]*?, "([a-z_]+)", "/, src) |> Enum.map(&List.last/1)
    mapped = Regex.scan(~r/defp card_for\([^)]*\), do: "([a-z_]+)"/, src) |> Enum.map(&List.last/1)
    named = Enum.uniq(fixed ++ mapped)

    assert "settle_up" in named and "bring_list" in named
    for id <- named, do: assert(Map.has_key?(Shape.offers(), id), "no question for #{id}")
    for {_id, q} <- Shape.offers(), do: assert(String.ends_with?(q, "?"))
    assert Shape.offers()["settle_up"] == "Split the cost?"
  end

  test "a potluck with a crowd asks for a bring list, not a needs tidy", %{build: build} do
    b = %{build | prompt: "friendsgiving potluck, everyone brings a dish"}
    concerns = Shape.watch(%{counts: %{going: 8}, open_questions: []}, b, Date.utc_today())
    ids = Enum.map(concerns, & &1.id)
    assert "shape:add:bring_list" in ids
    refute Enum.any?(ids, &String.ends_with?(&1, ":needs"))
  end

  test "apply_tidy changes the node, publishes, and undoes", %{build: build} do
    [needs | _] = Shape.watch(%{counts: %{going: 2}, open_questions: []}, build, Date.utc_today()) |> Enum.filter(&String.ends_with?(&1.id, ":needs"))
    t = %{"nid" => needs.proposal.nid, "prop" => "needs", "value" => false}
    assert {:ok, summary} = Shape.apply_tidy(build, t)
    assert summary =~ "Stopped asking"
    ast = Jason.decode!(Sandbox.get_build!(build.id).raw_code)
    rsvp = ast["screens"]["home"]["children"] |> Enum.find(&(&1["type"] == "Rsvp"))
    assert rsvp["needs"] == false

    assert {:ok, _} = Shape.apply_tidy(Sandbox.get_build!(build.id), Map.put(t, "was", nil), undo: true)
    ast = Jason.decode!(Sandbox.get_build!(build.id).raw_code)
    rsvp = ast["screens"]["home"]["children"] |> Enum.find(&(&1["type"] == "Rsvp"))
    refute Map.has_key?(rsvp, "needs")

    [map | _] = Shape.watch(%{counts: %{going: 2}, open_questions: []}, Sandbox.get_build!(build.id), Date.utc_today()) |> Enum.filter(&String.ends_with?(&1.id, ":hidden"))
    assert {:ok, "Hid the " <> _} = Shape.apply_tidy(Sandbox.get_build!(build.id), %{"nid" => map.proposal.nid, "prop" => "hidden", "value" => true})
    ast = Jason.decode!(Sandbox.get_build!(build.id).raw_code)
    assert (ast["screens"]["home"]["children"] |> Enum.find(&(&1["type"] == "Map")))["hidden"] == true
    assert [%{"undo" => %{"prop" => "hidden"}} | _] = Autogenesis.Manager.recent_log(build.id)
  end

  # THE SAVE RULE for a host's tap (owner, Sep 26 2026): the fix waits in the
  # draft, on top of what the draft already holds, and the live event is left
  # alone until Save.
  test "a staged tidy waits in the draft, keeps what the draft held, and logs nothing", %{build: build} do
    alias Autogenesis.Builds.Draft

    live_before = Sandbox.get_build!(build.id).raw_code

    # Something already waiting in the draft – a look the host is trying.
    Draft.start(build.id)
    tried = build.raw_code |> Jason.decode!() |> Map.put("theme", %{"vibe" => "tried-on"}) |> Jason.encode!()
    Draft.put_ast(build.id, tried, "test")

    [needs | _] = Shape.watch(%{counts: %{going: 2}, open_questions: []}, build, Date.utc_today()) |> Enum.filter(&String.ends_with?(&1.id, ":needs"))
    t = %{"nid" => needs.proposal.nid, "prop" => "needs", "value" => false}
    assert {:ok, "Stopped asking" <> _, nil} = Shape.apply_tidy(build, t, stage: true)

    assert Sandbox.get_build!(build.id).raw_code == live_before
    staged = build.id |> Draft.get() |> Draft.ast_json() |> Jason.decode!()
    assert staged["theme"] == %{"vibe" => "tried-on"}
    rsvp = staged["screens"]["home"]["children"] |> Enum.find(&(&1["type"] == "Rsvp"))
    assert rsvp["needs"] == false
    assert Autogenesis.Manager.recent_log(build.id) == []

    # Its undo is staged too, back to what it was.
    assert {:ok, _, false} = Shape.apply_tidy(build, Map.put(t, "was", nil), stage: true, undo: true)
    staged = build.id |> Draft.get() |> Draft.ast_json() |> Jason.decode!()
    refute Map.has_key?(staged["screens"]["home"]["children"] |> Enum.find(&(&1["type"] == "Rsvp")), "needs")
    assert Sandbox.get_build!(build.id).raw_code == live_before
  end

  # Make it yours asks WHERE before it offers to hide the map.
  test "the map tidy names the fact it stands in for", %{build: build} do
    [map] = Shape.watch(%{counts: %{going: 2}, open_questions: []}, build, Date.utc_today()) |> Enum.filter(&String.ends_with?(&1.id, ":hidden"))
    assert map.proposal.asks == "address"

    [needs | _] = Shape.watch(%{counts: %{going: 2}, open_questions: []}, build, Date.utc_today()) |> Enum.filter(&String.ends_with?(&1.id, ":needs"))
    refute Map.has_key?(needs.proposal, :asks)
  end

  # Walk, Oct 9 2026: the host had just picked Online and the Design fixes
  # told them to add an address.
  test "an online event's map tidy hides it and never asks for an address", %{build: build} do
    {:ok, _} = Sandbox.set_event_details(build.id, %{"channel" => "virtual"})

    [map] =
      Shape.watch(%{counts: %{going: 2}, open_questions: []}, Sandbox.get_build!(build.id), Date.utc_today())
      |> Enum.filter(&String.ends_with?(&1.id, ":hidden"))

    refute Map.has_key?(map.proposal, :asks)
    assert map.detail =~ "online"
  end
end
