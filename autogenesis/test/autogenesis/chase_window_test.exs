defmodule Autogenesis.ChaseWindowTest do
  @moduledoc """
  Mimi's automatic chase is capped at two per person in any seven days, not
  two for the life of the event, and a new round of a series starts from zero
  (owner, Sep 17 2026).
  """
  use ExUnit.Case

  alias Autogenesis.{AutoChase, Repo, Sandbox}

  @now ~U[2026-09-17 12:00:00Z]

  defp ago(days), do: @now |> DateTime.add(-round(days * 86_400), :second) |> DateTime.to_iso8601()

  describe "sends_in_window/2" do
    test "a send inside the week counts; one just past it does not" do
      row = %{"sends" => %{"1" => [ago(6.9)], "2" => [ago(7.1)]}, "at" => ago(6.9)}

      assert AutoChase.sends_in_window(row, @now) == %{"1" => [ago(6.9)]}
    end

    test "two sends five weeks out no longer block a nudge in the last week" do
      # The birthday five weeks out: both chases went in its first days.
      row = %{"sends" => %{"1" => [ago(30), ago(33)]}, "at" => ago(30)}
      assert AutoChase.sends_in_window(row, @now) == %{}

      # The same two sends this week still hold the cap.
      recent = %{"sends" => %{"1" => [ago(1), ago(3)]}, "at" => ago(1)}
      assert %{"1" => [_, _]} = AutoChase.sends_in_window(recent, @now)
    end

    test "a row from before the window reads its counts at the last send" do
      fresh = %{"counts" => %{"1" => 2, "2" => 1}, "at" => ago(2)}
      assert %{"1" => [_, _], "2" => [_]} = AutoChase.sends_in_window(fresh, @now)

      stale = %{"counts" => %{"1" => 2}, "at" => ago(8)}
      assert AutoChase.sends_in_window(stale, @now) == %{}
    end

    test "nothing stored, or junk, is nobody chased" do
      assert AutoChase.sends_in_window(nil, @now) == %{}
      assert AutoChase.sends_in_window(%{}, @now) == %{}
      assert AutoChase.sends_in_window(%{"sends" => %{"1" => ["not a time", 5]}}, @now) == %{}
      assert AutoChase.sends_in_window(%{"counts" => %{"1" => 2}}, @now) == %{}
    end
  end

  describe "a new round" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

      {:ok, owner} =
        Autogenesis.Accounts.register_user(%{
          email: "chase-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
        })

      raw =
        ~s({"initial_screen":"home","state":{"pick":""},"epochs":{"state":["pick"]},"actions":{},) <>
          ~s("screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?"}]}}})

      {:ok, build} =
        Sandbox.create_build(%{prompt: "book club", raw_code: raw, owner_id: owner.id, title: "Book club", icon: "📚"})

      {:ok, build} = Sandbox.set_lifecycle(build.id, "recurring", "weekly:thu")
      %{build: build}
    end

    test "starts the chase from zero", %{build: build} do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      stamp = DateTime.to_iso8601(now)
      Sandbox.Store.put_quiet(build.id, "auto_chase_sent", %{"sends" => %{"42" => [stamp, stamp]}, "at" => stamp})

      # The premise: before the round closes, that person is at the cap.
      before = Sandbox.Store.get_raw(build.id, "auto_chase_sent", nil)
      assert %{"42" => [_, _]} = AutoChase.sends_in_window(before, now)

      assert {:ok, _} = Autogenesis.Epochs.rollover(build.id, "internal")

      after_row = Sandbox.Store.get_raw(build.id, "auto_chase_sent", nil)
      assert AutoChase.sends_in_window(after_row, now) == %{}
    end
  end
end
