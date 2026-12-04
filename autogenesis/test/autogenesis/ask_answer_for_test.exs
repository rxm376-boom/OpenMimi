defmodule Autogenesis.AskAnswerForTest do
  @moduledoc """
  A HOST ANSWERS AN ASK FOR A GUEST.

  The server was already willing — `Rsvps.set/4` takes an `answers` map — and
  there was no way to reach it: the host's ask list worked out who still owed
  by matching the NAMES in the payload against the RSVP lists, so it carried no
  member key, and matching a name back to the roster is the inference the
  platform refuses everywhere else. Two guests called Sam were one person.

  It also settles a contradiction the doctrine carried: "a fact about ONE GUEST
  the organizer needs before the day IS an ask" and "a paid flag is the OWNER's
  to flip" both described "has this guest paid" and named opposite owners. They
  can both be true once an ask has two possible authors.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Asks

  @questions [
    %{"key" => "deposit", "label" => "Deposit paid", "kind" => "yes_no"},
    %{"key" => "size", "label" => "Shirt size", "kind" => "choice", "options" => ~w(S M L)},
    %{"key" => "guests", "label" => "How many", "kind" => "number"}
  ]

  defp row(key, answers), do: %{member_key: key, answers: answers}

  @names %{"a" => "Ana", "b" => "Bo", "c" => "Cass"}

  # LITERALS, not `row(...)`: a module attribute is evaluated at compile time,
  # before any function in the module exists. `priv/dev/arity_check.exs` checks
  # for this now — it is the third shape (after row/6 and Kernel.node/1) that
  # parses perfectly and fails to compile.
  @rows [
    %{member_key: "a", answers: %{"deposit" => true, "size" => "M"}},
    %{member_key: "b", answers: %{"size" => "L"}},
    # Cass is coming and has said nothing at all.
    %{member_key: "c", answers: %{}}
  ]

  describe "the host's list" do
    test "carries EVERYONE coming, not only the people who answered" do
      keys = Asks.people(@rows, @questions, @names) |> Enum.map(& &1["key"])
      assert Enum.sort(keys) == ["a", "b", "c"]
    end

    test "carries the member key, which is what makes a row actionable" do
      cass = Enum.find(Asks.people(@rows, @questions, @names), &(&1["name"] == "Cass"))

      assert cass["key"] == "c"
      assert cass["answers"] == %{}
    end

    test "a person who owes ONE question still shows the others" do
      bo = Enum.find(Asks.people(@rows, @questions, @names), &(&1["key"] == "b"))

      assert bo["answers"]["size"] == "L"
      refute Map.has_key?(bo["answers"], "deposit")
    end

    test "answers are host-facing STRINGS and raw carries what they render" do
      ana = Enum.find(Asks.people(@rows, @questions, @names), &(&1["key"] == "a"))

      # The list prints "Yes"; an editor has to pre-select `true`.
      assert ana["answers"]["deposit"] == "Yes"
      assert ana["raw"]["deposit"] == true
    end

    test "raw omits an unanswered question rather than carrying nil" do
      cass = Enum.find(Asks.people(@rows, @questions, @names), &(&1["key"] == "c"))
      assert cass["raw"] == %{}
    end

    test "a hidden question is in neither half" do
      questions = @questions ++ [%{"key" => "old", "label" => "Retired", "kind" => "text", "hidden" => true}]
      rows = [row("a", %{"deposit" => true, "old" => "kept"})]

      ana = hd(Asks.people(rows, questions, @names))

      refute Map.has_key?(ana["answers"], "old")
      refute Map.has_key?(ana["raw"], "old")
    end

    test "a name it does not know still gets a row, so nobody is invisible" do
      assert [%{"key" => "zz", "name" => "Guest"}] =
               Asks.people([row("zz", %{})], @questions, @names)
               |> Enum.map(&Map.take(&1, ["key", "name"]))
    end
  end

  # The client half. `rsvp_answer_for` is a reserved channel event, so the same
  # rule as every other reserved intent applies: a name with no handler is a
  # dead tap, and a handler nothing names is unreachable.
  @intents Path.expand("../../../autogenesis_frontend/lib/ui/platform_intents.dart", __DIR__)
  @service Path.expand(
             "../../../autogenesis_frontend/lib/services/build_channel_service.dart",
             __DIR__
           )

  if File.exists?(@intents) and File.exists?(@service) do
    @intents_src Autogenesis.SourceText.read!(@intents)
    @service_src Autogenesis.SourceText.read!(@service)

    test "the client names, routes and pushes the host's answer" do
      assert @intents_src =~ "'__rsvp_answer_for__',",
             "the intent is not in kPlatformIntents, so the guest screen drops it"

      assert @intents_src =~ ~r/case\s+'__rsvp_answer_for__'\s*:/,
             "the intent is named and has no case — the same dead tap"

      assert @service_src =~ "rsvpAnswerFor",
             "nothing pushes it to the channel"

      assert @service_src =~ "'rsvp_answer_for'",
             "the channel event name the server handles is not sent"
    end

    test "it does NOT go through rsvp_set_for, which would read a status" do
      # write_rsvp reads params["status"]; reusing it to save an answer would
      # clear the RSVP it was asked to leave alone. Same reason `rsvp_answer`
      # exists beside `rsvp_set` for the guest's own case.
      [block] = Regex.run(~r/Future<String\?> rsvpAnswerFor.*?\n\n/s, @service_src)
      refute block =~ "status"
    end
  end
end
