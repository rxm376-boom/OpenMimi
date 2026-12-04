defmodule Autogenesis.DatePollRangeTest do
  @moduledoc """
  MULTIDAY-PLAN §5 — the group picks a WEEKEND. A DatePoll candidate may be an
  ISO interval "first/last"; it validates through the one table the prompt
  line is built from, votes like any candidate, and the host's lock-in writes
  dated + first day + last day through `Sandbox.set_lifecycle/4` – still the
  one bridge from page interaction to the lifecycle. A range longer than the
  lifecycle's own ceiling is refused everywhere.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{ComponentReference, DatePollValidator, Repo, Sandbox}
  alias AutogenesisWeb.BuildChannel
  alias AutogenesisWeb.BuildChannel.Writes

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  # ── the one table ─────────────────────────────────────────────────────────

  describe "date_poll_option/1" do
    test "a day and a range" do
      assert {:ok, {:day, ~D[2026-10-03], nil}} = ComponentReference.date_poll_option("2026-10-03")
      assert {:ok, {:range, ~D[2026-10-03], ~D[2026-10-05]}} = ComponentReference.date_poll_option("2026-10-03/2026-10-05")
    end

    test "refuses a backwards or zero-length range, one over the ceiling, and junk" do
      assert {:error, _} = ComponentReference.date_poll_option("2026-10-05/2026-10-03")
      assert {:error, _} = ComponentReference.date_poll_option("2026-10-03/2026-10-03")
      assert {:error, "An event can run at most 62 days."} = ComponentReference.date_poll_option("2026-10-01/2026-12-10")
      assert {:ok, _} = ComponentReference.date_poll_option("2026-10-01/2026-12-01")
      assert {:error, _} = ComponentReference.date_poll_option("Oct 3")
      assert {:error, _} = ComponentReference.date_poll_option("2026-10-03/2026-10-04/2026-10-05")
      assert {:error, _} = ComponentReference.date_poll_option(nil)
    end

    test "every form in the table parses to its own kind – the table and the reader cannot part" do
      for {kind, form} <- ComponentReference.date_poll_option_forms() do
        sample = form |> String.replace("YYYY-MM-DD", "2026-10-03", global: false) |> String.replace("YYYY-MM-DD", "2026-10-05")
        assert {:ok, {^kind, _, _}} = ComponentReference.date_poll_option(sample), "#{form} does not read as #{kind}"
      end
    end

    test "the prompt's component line teaches both forms" do
      block = ComponentReference.reference_block()
      [line] = block |> String.split("\n") |> Enum.filter(&String.starts_with?(String.trim_leading(&1), "DatePoll:"))

      for {_kind, form} <- ComponentReference.date_poll_option_forms(),
          do: assert(String.contains?(line, form), "the DatePoll line does not teach #{form}: #{line}")
    end
  end

  describe "DatePollValidator" do
    defp poll_ast(candidates) do
      %{
        "state" => %{"candidate_dates" => candidates, "date_votes" => []},
        "screens" => %{
          "home" => %{
            "type" => "Page",
            "children" => [%{"type" => "DatePoll", "collection" => "date_votes", "options" => "$state.candidate_dates"}]
          }
        }
      }
    end

    test "days, ranges and relative tokens pass" do
      assert :ok = DatePollValidator.validate(poll_ast(["2026-10-03", "2026-10-09/2026-10-11", "$today+7d"]))
    end

    test "a candidate in neither form, or a range the lock would refuse, is reported" do
      assert {:error, [msg]} = DatePollValidator.validate(poll_ast(["2026-10-03", "next Friday"]))
      assert msg =~ "next Friday"

      assert {:error, [msg]} = DatePollValidator.validate(poll_ast(["2026-01-01/2026-06-01"]))
      assert msg =~ "62 days"
    end
  end

  # ── the lock ──────────────────────────────────────────────────────────────

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  @page Jason.encode!(%{
          "initial_screen" => "home",
          "state" => %{"picked" => "", "date_votes" => []},
          "screens" => %{
            "home" => %{
              "type" => "Page",
              "children" => [%{"type" => "DatePoll", "collection" => "date_votes", "options" => [], "date_target" => "picked"}]
            }
          }
        })

  defp tbd_event do
    {:ok, user} = Autogenesis.Accounts.register_user(%{email: "range-#{unique()}@example.com"})
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: @page, owner_id: user.id, title: "Lake Weekend"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "tbd", nil)
    {user, Sandbox.get_build!(build.id)}
  end

  defp join_as(user, build) do
    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{})

    socket
  end

  test "lock_date_poll writes both ends in one lifecycle write" do
    {user, build} = tbd_event()
    assert {:ok, updated, "2031-10-03", "2031-10-05"} = Writes.lock_date_poll(build.id, "2031-10-03/2031-10-05", user.id)
    assert updated.lifecycle == "dated"
    assert updated.lifecycle_param == "2031-10-03"
    assert updated.lifecycle_end == "2031-10-05"
    assert Autogenesis.Occurrence.span_length(updated) == 3

    # The funnel hears the span (registered, so the row is not dropped).
    import Ecto.Query, only: [from: 2]

    props =
      Repo.all(from(f in "funnel_events", where: f.event == "date_poll_locked" and f.build_id == ^build.id, select: f.props))

    assert [%{"days" => 3, "kind" => "range"}] = props
  end

  test "a single day locks one day, and a too-long range writes nothing" do
    {user, build} = tbd_event()
    assert {:ok, updated, "2031-10-03", nil} = Writes.lock_date_poll(build.id, "2031-10-03", user.id)
    assert updated.lifecycle_end == nil

    {user2, build2} = tbd_event()
    assert {:error, "An event can run at most 62 days."} = Writes.lock_date_poll(build2.id, "2031-01-01/2031-06-01", user2.id)
    assert Sandbox.get_build!(build2.id).lifecycle == "tbd"
  end

  test "through the channel: a range votes, and the host's lock-in makes a several-day event" do
    {user, build} = tbd_event()
    socket = join_as(user, build)

    ref = push(socket, "date_poll_vote", %{"collection" => "date_votes", "date" => "2031-10-03/2031-10-05"})
    assert_reply ref, :ok, _, 3000

    ref = push(socket, "date_poll_vote", %{"collection" => "date_votes", "date" => "2031-10-01/2031-12-30"})
    assert_reply ref, :error, %{message: "An event can run at most 62 days."}, 3000

    ref = push(socket, "date_poll_lock", %{"date" => "2031-10-03/2031-10-05"})
    assert_reply ref, :ok, %{"lifecycle" => "dated", "lifecycle_param" => "2031-10-03", "last_day" => "2031-10-05"}, 3000

    locked = Sandbox.get_build!(build.id)
    assert {locked.lifecycle_param, locked.lifecycle_end} == {"2031-10-03", "2031-10-05"}

    # WALK-LOG Journey 30: a vote after the lock-in was taken – the poll
    # stayed open on a decided weekend. Taking a vote back still works.
    ref = push(socket, "date_poll_vote", %{"collection" => "date_votes", "date" => "2031-10-10/2031-10-12"})
    assert_reply ref, :error, %{code: "closed"}, 3000

    ref = push(socket, "date_poll_vote", %{"collection" => "date_votes", "date" => "2031-10-03/2031-10-05", "on" => false})
    assert_reply ref, :ok, _, 3000
  end

  # Walk, Journey 34 (Oct 3 2026): the lock-in emailed every voter and the
  # desk's Done – "everything that goes out shows here" – said "Nothing yet".
  test "the lock-in's word to the voters is on the desk's Done, as the host's send" do
    {user, build} = tbd_event()
    {:ok, friend} = Autogenesis.Accounts.register_user(%{email: "range-friend-#{unique()}@example.com"})
    :ok = Sandbox.add_member(build, friend.id, "invite")

    ref = push(join_as(friend, build), "date_poll_vote", %{"collection" => "date_votes", "date" => "2031-10-03"})
    assert_reply ref, :ok, _, 3000

    ref = push(join_as(user, build), "date_poll_lock", %{"date" => "2031-10-03"})
    assert_reply ref, :ok, %{"lifecycle" => "dated"}, 3000

    locked = Sandbox.get_build!(build.id)
    done = Autogenesis.Plan.done(locked, %{}, user.id)
    assert Enum.any?(done, &(&1["title"] == "Message to who voted" and &1["result"] == "Sent by you"))
  end
end
