defmodule Autogenesis.Walks3740DbTest do
  @moduledoc """
  WALK-LOG Journeys 37–40 (Oct 6 2026) – the halves that need an event in
  the database: the waitlist that is an answer and goes first, and the plan
  of an event that had no date when it was made.
  """
  use ExUnit.Case

  alias Autogenesis.{Accounts, Agenda, Collections, Repo, Rsvps, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp owner do
    {:ok, u} = Accounts.register_user(%{email: "host-#{unique()}@example.com"})
    u
  end

  @rsvp_page ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[{"type":"Rsvp"}]}},"state":{},"actions":{}})

  defp event(owner, raw, attrs \\ %{}) do
    {:ok, b} = Sandbox.create_build(Map.merge(%{prompt: "Race", raw_code: raw, owner_id: owner.id, title: "The 5K"}, attrs))
    b
  end

  defp wait!(build, key) do
    Collections.insert(build.id, Rsvps.platform_waitlist(), %{"id" => "w-#{unique()}", "customer_token" => key})
  end

  describe "the waitlist (Journey 38)" do
    test "somebody waiting has answered – the chase and the rail leave them alone" do
      b = event(owner(), @rsvp_page)
      wait!(b, "kim-token")

      assert "kim-token" in Rsvps.responded_keys(b.id)
      assert Rsvps.counts_for_builds([b.id])[b.id].responded == 1
    end

    test "the line goes first: a newcomer is behind everyone in it, the first in line is behind nobody" do
      b = event(owner(), @rsvp_page)
      ast = Jason.decode!(@rsvp_page)
      wait!(b, "kim-token")
      wait!(b, "lee-token")

      assert Rsvps.waiting_ahead(b.id, ast, "ben-token") == 2
      assert Rsvps.waiting_ahead(b.id, ast, "kim-token") == 0
      assert Rsvps.waiting_ahead(b.id, ast, "lee-token") == 1
    end
  end

  describe "the plan of an event made with no date (Journey 39)" do
    @jobs_page Jason.encode!(%{
                 "initial_screen" => "home",
                 "agenda" => %{"source" => "jobs", "at" => "due", "title" => "title"},
                 "state" => %{
                   "jobs" => [
                     %{"id" => "j1", "title" => "Book the back room", "due" => "2026-09-18T18:00:00"},
                     %{"id" => "j2", "title" => "Buy the present", "due" => "2026-10-20T18:00:00"}
                   ]
                 },
                 "screens" => %{"home" => %{"type" => "Page", "children" => []}}
               })

    test "moves from the day it was made, not from its first job" do
      # The time shape is written only through `lifecycle_changeset`; the
      # struct stands in for the event before and after its date was set.
      b = %{event(owner(), @jobs_page) | lifecycle: "dated", inserted_at: ~N[2026-10-06 09:00:00], lifecycle_param: nil}
      after_build = %{b | lifecycle_param: "2026-10-22"}

      plan = Agenda.plan_shift(b, after_build)
      assert plan["from"] == "2026-10-06"
      assert plan["days"] == 16
    end
  end
end
