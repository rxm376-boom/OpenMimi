defmodule Autogenesis.HostCheckTest do
  @moduledoc """
  THE HOST AS SENSOR — the desk row that is a question.

  Her rule: the manager must not chase a guest about something the host
  already knows. The platform can see that money is owed through a payment
  link and can never see who paid, so it asks the one person who does know,
  once, and records what they said.

  The overlap guard is the half worth testing hardest. A page carrying a
  `Settlement` node already has the `split` desk row, which reads unsettled
  transfers from that node's own sources — so the two must be incapable of
  both raising on one page, and that has to hold by construction rather than
  by somebody remembering.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{HostCheck, Watchers}

  defp facts(over \\ %{}) do
    Map.merge(
      %{title: "Bowling Night", pay_button: true, days_to_go: -1, ended: false},
      over
    )
  end

  # No id: HostCheck.answer/2 cannot read a Store row for a synthetic build,
  # which is the shape push_body/1 and prompt_block/1 hand the watchers.
  defp build(over \\ %{}), do: Map.merge(%{title: "Bowling Night"}, over)

  defp settle(f \\ facts(), b \\ build()), do: Watchers.settle(f, b, ~D[2026-09-10])

  describe "when it asks" do
    test "after an event whose page takes payment through a link" do
      assert %{family: "check", id: "check:settle"} = settle()
    end

    test "and it asks rather than proposes" do
      assert %{proposal: %{kind: :check, check: "settle", options: opts}} = settle()
      assert Enum.map(opts, & &1["value"]) == ~w(yes no never)
    end

    test "quietly — a question is not a problem" do
      # :info keeps it off the badge and out of Care.sweep/2's fresh set,
      # which is what stops a question becoming a push.
      assert %{severity: :info} = settle()
      assert Watchers.rank(:info) < 1
    end
  end

  describe "when it says nothing" do
    test "before the event is over" do
      assert settle(facts(%{days_to_go: 3})) == nil
      assert settle(facts(%{days_to_go: 0})) == nil
    end

    test "on a page that takes no payment at all" do
      assert settle(facts(%{pay_button: false})) == nil
      assert settle(facts(%{pay_button: nil})) == nil
    end

    test "when the platform is ALREADY counting the money" do
      # outcome_kind "amount" reads the page's own headline number, so asking
      # would be asking after something already on screen.
      assert settle(facts(), build(%{outcome_kind: "amount"})) == nil
    end
  end

  describe "a series that has run out counts as over" do
    test "by `ended`, not only by a negative countdown" do
      assert %{id: "check:settle"} = settle(facts(%{days_to_go: nil, ended: true}))
    end
  end

  describe "the answer decides what the row becomes" do
    test "the vocabulary is closed on both axes" do
      assert HostCheck.checks() == ~w(settle one_day)
      assert HostCheck.answers() == ~w(yes no never)
      assert HostCheck.valid?("settle")
      refute HostCheck.valid?("anything_else")
    end

    test "an unknown check or answer is refused, never stored" do
      # This row decides whether a message goes to somebody.
      assert HostCheck.record(1, "settle", "maybe") == {:error, :invalid}
      assert HostCheck.record(1, "invented", "yes") == {:error, :invalid}
      assert HostCheck.record(nil, "settle", "yes") == {:error, :invalid}
    end

    test "an unanswered check reads as nil, and a bad id does not raise" do
      assert HostCheck.answer(nil, "settle") == nil
      assert HostCheck.answer(1, "invented") == nil
    end

    test "the options are the server's, and each carries a label" do
      for o <- HostCheck.options("settle") do
        assert is_binary(o["value"]) and o["value"] != ""
        assert is_binary(o["label"]) and o["label"] != ""
      end

      assert HostCheck.options("invented") == []
    end
  end

  describe "the registry row" do
    test "the family has one, so the host can see and put down what asks them" do
      assert "check" in Autogenesis.Running.families()
    end

    test "and it is listed only where it can actually fire" do
      # The `photos` precedent in running.ex: listing a row that cannot fire
      # answers "what runs by itself on my event" with something that does not.
      pay = ~s({"screens":{"home":{"type":"Page","children":[{"type":"PayButton","link":"x"}]}}})
      both = ~s({"screens":{"home":{"type":"Page","children":[{"type":"PayButton","link":"x"},{"type":"Settlement"}]}}})
      neither = ~s({"screens":{"home":{"type":"Page","children":[{"type":"Text"}]}}})

      listed? = fn code ->
        %{id: -1, lifecycle: "dated", lifecycle_param: "2026-10-01", owner_id: -1, raw_code: code}
        |> Autogenesis.Running.list()
        |> Enum.any?(&(&1.id == "watch:check"))
      end

      assert listed?.(pay)
      # A Settlement records its transfers, so the `split` desk row covers it
      # and this must not appear beside it.
      refute listed?.(both)
      refute listed?.(neither)
      refute listed?.("bad_code")
    end
  end

  describe "house style" do
    test "no em dash and no 'phone' in what the host reads" do
      row = settle()
      text = row.title <> " " <> row.detail

      refute text =~ "—"
      refute text =~ "phone"
    end
  end
end
