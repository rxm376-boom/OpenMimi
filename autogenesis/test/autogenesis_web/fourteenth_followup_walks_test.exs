defmodule AutogenesisWeb.FourteenthFollowupWalksTest do
  @moduledoc """
  The fourteenth follow-up walks (Oct 21 2026, Journeys 68–69 – River Care
  Weekend and Sunday Table Club; MANUAL-LIFECYCLE-AUDIT-2026-10-09's
  fourteenth section): the server's half.

    * F90 – the desk dropped a join request on an event nobody had answered.
    * F91 – a volunteer signed up for a role on a Sunday the host had called
      off, and was thanked.
    * F92 – a past week kept who signed up, not for what; once the host
      reposted next week's roles the names pointed at nothing.
  """
  use ExUnit.Case

  alias Autogenesis.{ActionExecutor, Collections, Epochs, EventBrief, Repo, Sandbox}
  alias Autogenesis.ActionExecutor.Values
  alias Autogenesis.Builds.StateServer

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user(prefix) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "#{prefix}-#{unique()}@example.com"})
    u
  end

  defp template(slug), do: "priv/templates/#{slug}.json" |> File.read!() |> Jason.decode!() |> Map.fetch!("ast")

  defp sunday(n), do: Date.add(next_sunday(), 7 * n)

  defp next_sunday do
    today = Date.utc_today()
    Date.add(today, rem(7 - Date.day_of_week(today), 7) + 7)
  end

  # The kitchen: two Sundays of roles, one Sunday called off.
  defp kitchen(attrs \\ %{}) do
    owner = user("sunday-table")
    ast = template("shift-board")

    shifts = [
      %{"id" => "lead-1", "station" => "Allergen lead", "date" => Date.to_iso8601(sunday(0)), "time" => "09:00", "hours" => 3, "needed" => 1},
      %{"id" => "lead-2", "station" => "Allergen lead", "date" => Date.to_iso8601(sunday(1)), "time" => "09:00", "hours" => 3, "needed" => 1}
    ]

    state = Map.put(ast["state"], "shifts", shifts)
    {:ok, b} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Sunday Table Club"})
    StateServer.update(b.id, fn _ -> {state, state} end)

    b =
      b
      |> Ecto.Changeset.change(Map.merge(%{lifecycle: "recurring", lifecycle_param: "weekly:sun", skipped_dates: [Date.to_iso8601(sunday(0))]}, attrs))
      |> Repo.update!()

    {b, ast, state}
  end

  defp sign_up(b, ast, state, id, who \\ "ellis") do
    ctx = %{"build_id" => b.id, "caller_id" => who, "caller_name" => String.capitalize(who), "ast" => ast}
    ActionExecutor.execute(Map.put(ast["actions"]["sign_up"], "payload", %{"id" => id, "station" => "Allergen lead"}), Values.recompute_derived_keys(state, ast), ctx)
  end

  defp toasts(effects), do: for({:toast, msg, _} <- effects, do: msg)
  defp fills(b), do: b.id |> Collections.list("signups") |> Enum.map(& &1["shift_id"])

  # ── F90 ────────────────────────────────────────────────────────────────

  describe "F90 – a join request shows on a desk nobody has answered" do
    test "the just-made and always-on desks keep it" do
      rows = [%{family: "join", id: "join:7"}, %{family: "weather", id: "weather"}]

      for phase <- ["just_created", "always_on"] do
        assert Enum.map(EventBrief.visible_for_phase(rows, phase), & &1.id) == ["join:7"]
      end
    end
  end

  # ── F91 ────────────────────────────────────────────────────────────────

  describe "F91 – a called-off Sunday takes no new names" do
    test "the shift board says when its roles are" do
      assert template("shift-board")["claims"]["at"] == "date"
    end

    test "a role on the called-off Sunday is refused, with why; next Sunday's is taken" do
      {b, ast, state} = kitchen()

      {_s, effects} = sign_up(b, ast, state, "lead-1")
      assert fills(b) == []
      [msg] = toasts(effects)
      assert msg =~ "Allergen lead is on #{Autogenesis.Announce.long_date(Date.to_iso8601(sunday(0)))}, and that day is called off"
      refute "You're on it – thank you!" in toasts(effects)

      {_s, effects} = sign_up(b, ast, state, "lead-2")
      assert fills(b) == ["lead-2"]
      assert "You're on it – thank you!" in toasts(effects)
    end

    test "a full role still says it is full, in the page's words" do
      {b, ast, state} = kitchen()
      sign_up(b, ast, state, "lead-2", "morgan")
      {_s, effects} = sign_up(b, ast, state, "lead-2", "ellis")
      assert toasts(effects) == ["Allergen lead is fully covered – pick another."]
    end

    test "an event called off altogether takes none" do
      {b, ast, state} = kitchen(%{cancelled_at: DateTime.utc_now() |> DateTime.truncate(:second)})
      {_s, effects} = sign_up(b, ast, state, "lead-2")
      assert fills(b) == []
      assert toasts(effects) == ["Allergen lead isn't taking sign-ups – the event is called off."]
    end

    test "the page is told which days are off" do
      {b, _ast, _state} = kitchen()
      detail = AutogenesisWeb.ChannelSerializers.build_detail(Sandbox.get_build!(b.id))
      assert detail["skipped_dates"] == [Date.to_iso8601(sunday(0))]
    end
  end

  # ── F92 ────────────────────────────────────────────────────────────────

  describe "F92 – a past week keeps what each sign-up was for" do
    test "the archived fill names its role and day, and keeps the role whole" do
      {b, ast, state} = kitchen(%{skipped_dates: []})
      sign_up(b, ast, state, "lead-1", "ellis")

      assert {:ok, _} = Epochs.rollover(b.id, "internal", undeclared: :platform)

      # The host reposts next week's plan: the archive must not lean on it.
      StateServer.update(b.id, fn st -> ns = Map.put(st, "shifts", []); {ns, ns} end)

      [week] = Epochs.history(b.id)
      [fill] = week["records"]["signups"]
      assert fill["station"] == "Allergen lead · #{Autogenesis.Announce.long_date(Date.to_iso8601(sunday(0)))}"
      assert fill["name"] == "Ellis"
      assert %{"station" => "Allergen lead", "time" => "09:00", "hours" => 3} = fill["_item"]
    end
  end
end
