defmodule AutogenesisWeb.AssistantChangeMarkerTest do
  @moduledoc """
  TIME-SHAPE-PLAN §1 — THE RESPONSE MATCHES THE DOOR. Ask Mimi proposes a
  change to the event's facts as ONE [[change:]] marker, and the channel
  checks it against the build before a card is shown: a change the server
  would write becomes a card with FactChange's confirm words, a different
  occasion becomes "Run it again", and a refusal is never a card.
  """
  use ExUnit.Case

  alias Autogenesis.{Repo, Sandbox}
  alias AutogenesisWeb.BuildChannel.Editing

  @host_kinds ~w(change blast remind details when chat close_rsvp)

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "askchange-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    raw =
      ~s({"initial_screen":"home","state":{"headcount":0},"actions":{},) <>
        ~s("screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?","headcount_target":"headcount","needs":false}]}}})

    {:ok, build} =
      Sandbox.create_build(%{prompt: "dinner", raw_code: raw, owner_id: owner.id, title: "Dinner", icon: "🍝"})

    %{build: build, today: Date.utc_today()}
  end

  defp dated(build, days) do
    day = Date.utc_today() |> Date.add(days) |> Date.to_iso8601()
    {:ok, b} = Sandbox.set_lifecycle(build.id, "dated", day)
    b
  end

  defp iso(today, days), do: today |> Date.add(days) |> Date.to_iso8601()

  defp extract(text, build, today, owner? \\ true, allowed \\ @host_kinds),
    do: Editing.extract_assistant_actions(text, allowed, %{build: build, owner?: owner?, today: today})

  test "a change the server would write becomes one card with the confirm words", %{build: build, today: today} do
    b = dated(build, 4)
    day = iso(today, 10)

    {clean, actions} = extract("Moving it and capping it.\n[[change: date=#{day}; capacity=20]]", b, today)

    assert clean == "Moving it and capping it."
    assert [%{"kind" => "change", "change" => change, "confirm" => confirm}] = actions
    assert change == %{"date" => day, "capacity" => 20}
    assert %{"title" => _, "ok" => _, "lines" => lines} = confirm
    assert Enum.map(lines, & &1["key"]) == ["date", "capacity"]
    refute inspect(confirm) =~ "—"
  end

  test "a different occasion comes back as Run it again, not a change", %{build: build, today: today} do
    b = dated(build, -2)

    {_clean, actions} = extract("That's a new one.\n[[change: shape=tbd]]", b, today)

    assert [%{"kind" => "again", "shape" => "tbd", "confirm" => %{"ok" => "Run it again"} = confirm}] = actions
    refute inspect(confirm) =~ "—"
  end

  test "a refused change is never a card; the refusal is said instead", %{build: build, today: today} do
    b = dated(build, -3)

    {clean, actions} = extract("Sure.\n[[change: date=#{iso(today, 5)}]]", b, today)

    assert actions == []
    assert clean =~ "Sure."
    assert clean =~ "already happened"
    refute clean =~ "[["
  end

  test "nothing that already holds is offered", %{build: build, today: today} do
    b = dated(build, 6)

    {clean, actions} = extract("[[change: date=#{b.lifecycle_param}]]", b, today)
    assert actions == []
    assert clean =~ "already how it is"
  end

  test "who can get in and what kind of event are the owner's alone", %{build: build, today: today} do
    b = dated(build, 5)

    {_, actions} = extract("[[change: visibility=public; capacity=12]]", b, today, false)
    assert [%{"kind" => "change", "change" => %{"capacity" => 12} = change}] = actions
    refute Map.has_key?(change, "visibility")

    # Only owner keys: nothing to offer a co-host, and no refusal either.
    assert {"Okay.", []} = extract("Okay.\n[[change: shape=ongoing]]", b, today, false)
  end

  test "only a host gets fact cards", %{build: build, today: today} do
    b = dated(build, 5)
    assert {"Hi.", []} = extract("Hi.\n[[change: capacity=12]]", b, today, true, [])
    # And no build to check against means no card.
    assert {"Hi.", []} = Editing.extract_assistant_actions("Hi.\n[[change: capacity=12]]", @host_kinds, nil)
  end

  test "the untaught when/details markers land on the same card", %{build: build, today: today} do
    b = dated(build, 5)
    day = iso(today, 12)

    {_, [when_action]} = extract("[[when: #{day}]]", b, today)
    assert %{"kind" => "change", "change" => %{"date" => ^day}} = when_action

    {_, actions} = extract("[[details: place=Rosa's; rsvp_deadline=#{iso(today, 3)}]]", b, today)
    assert [%{"kind" => "change", "change" => %{"place" => "Rosa's"}}, %{"kind" => "details", "fields" => fields}] = actions
    assert Map.keys(fields) == ["rsvp_deadline"]
  end

  test "the fact sheet gives the model today and the raw values", %{build: build, today: today} do
    b = dated(build, 5)
    sheet = Autogenesis.RuntimeLLM.fact_sheet(b, today, true)

    assert sheet =~ "Today: #{Date.to_iso8601(today)}"
    assert sheet =~ b.lifecycle_param
    assert sheet =~ "Who can get in"
    assert sheet =~ "monthly:"
    refute Autogenesis.RuntimeLLM.fact_sheet(b, today, false) =~ "Who can get in"
    refute sheet =~ "—"
  end
end
