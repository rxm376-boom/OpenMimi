defmodule Autogenesis.EpochValidatorTest do
  @moduledoc "ROUNDS-PLAN §2: the on_rollover hook is checked like the keys it rides with."
  use ExUnit.Case, async: true

  alias Autogenesis.{EpochValidator, Epochs}

  @base %{
    "state" => %{"meeting" => %{"prompt" => ""}, "current_book" => %{"title" => "A"}, "shelf" => [], "suggestions" => []},
    "schemas" => %{"progress" => %{"fields" => %{"percent" => "number"}}, "shelf" => %{"fields" => %{"title" => "text"}}},
    "actions" => %{
      "advance_book" => %{
        "type" => "sequence",
        "steps" => [
          %{"type" => "collection_insert", "collection" => "shelf", "value_source" => %{"title" => "$state.current_book.title"}},
          %{"type" => "array_first", "source" => "suggestions", "target" => "current_book"}
        ]
      },
      "just_a_toast" => %{"type" => "show_toast", "message" => "hi"},
      "resets_meeting" => %{"type" => "update_state", "target" => "meeting", "value_source" => %{"prompt" => ""}}
    },
    "screens" => %{"home" => %{"type" => "Page", "children" => []}}
  }

  defp with_epochs(block), do: Map.put(@base, "epochs", block)

  test "a well-formed on_rollover passes and is exposed" do
    ast = with_epochs(%{"state" => ["meeting"], "collections" => ["progress"], "on_rollover" => "advance_book"})
    assert EpochValidator.validate(ast) == :ok
    assert Epochs.on_rollover(ast) == "advance_book"
    assert Epochs.declared(ast)["on_rollover"] == "advance_book"
  end

  test "no hook is fine, and the normalized block still carries the key" do
    ast = with_epochs(%{"state" => ["meeting"]})
    assert EpochValidator.validate(ast) == :ok
    assert Epochs.on_rollover(ast) == nil
  end

  test "a missing action is an error" do
    ast = with_epochs(%{"state" => ["meeting"], "on_rollover" => "nope"})
    assert {:error, [msg]} = EpochValidator.validate(ast)
    assert msg =~ "does not exist"
  end

  test "an effect-only action is an error (nobody is on the page)" do
    ast = with_epochs(%{"state" => ["meeting"], "on_rollover" => "just_a_toast"})
    assert {:error, [msg]} = EpochValidator.validate(ast)
    assert msg =~ "client-side effects"
  end

  test "writing a key the rollover resets right after is an error" do
    ast = with_epochs(%{"state" => ["meeting"], "on_rollover" => "resets_meeting"})
    assert {:error, [msg]} = EpochValidator.validate(ast)
    assert msg =~ "resets right after"
  end

  test "a non-string hook is an error" do
    ast = with_epochs(%{"state" => ["meeting"], "on_rollover" => 3})
    assert {:error, [msg]} = EpochValidator.validate(ast)
    assert msg =~ "action id string"
  end

  # WHAT THE HOST WROTE IS NEVER PER-ROUND (owner, Oct 2 2026; walk Journey
  # 16): a volunteer series declared its jobs list per-round, and Start next
  # month put the template's jobs back over the coordinator's own.
  @volunteer %{
    "state" => %{"shifts" => [%{"id" => "s1", "title" => "Tideline sweep", "needed" => 4}], "signed_up" => [], "wear_note" => "Old shoes"},
    "schemas" => %{"signed_up" => %{"fields" => %{"shift_id" => "text", "name" => "text"}}},
    "claims" => %{"source" => "shifts", "item" => "title", "needed" => "needed", "via" => %{"source" => "signed_up", "key" => "shift_id", "who" => "name"}},
    "actions" => %{},
    "screens" => %{
      "home" => %{
        "type" => "Page",
        "children" => [
          %{"type" => "EditInline", "value" => "$state.wear_note"},
          %{"type" => "Agenda", "data_source" => "$state.shifts"}
        ]
      }
    }
  }

  # A single line the host writes may be per-round – this practice's focus,
  # this meeting's prompt (the doctrine's "per-round content").
  test "the host's lists are refused as per-round; a line the host rewrites each round and what guests add are not" do
    ast = Map.put(@volunteer, "epochs", %{"state" => ["shifts", "wear_note"], "collections" => ["signed_up"]})
    assert {:error, msgs} = EpochValidator.validate(ast)
    assert Enum.any?(msgs, &(&1 =~ ~s("shifts" is the host's plan)))
    refute Enum.any?(msgs, &(&1 =~ ~s("wear_note")))
    refute Enum.any?(msgs, &(&1 =~ ~s("signed_up")))
  end

  test "the repair cuts the host's keys out, and drops a block left with nothing" do
    cut = Epochs.strip_host_written(Map.put(@volunteer, "epochs", %{"state" => ["shifts"], "collections" => ["signed_up"]}))
    assert cut["epochs"] == %{"state" => [], "collections" => ["signed_up"]}
    assert EpochValidator.validate(cut) == :ok

    assert Epochs.strip_host_written(Map.put(@volunteer, "epochs", ["shifts", "wear_note"]))["epochs"] ==
             %{"state" => ["wear_note"], "collections" => []}

    gone = Epochs.strip_host_written(Map.put(@volunteer, "epochs", ["shifts"]))
    refute Map.has_key?(gone, "epochs")
  end

  test "a round resets the sign-ups by platform rule, declared or not, and never the jobs" do
    block = Epochs.platform_rounds(%{"state" => ["shifts"], "collections" => []}, @volunteer)
    assert block["collections"] == ["signed_up"]
    assert block["state"] == []
  end
end
