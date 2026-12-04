defmodule Autogenesis.LlmResultTest do
  @moduledoc """
  CLEANUP-PLAN §9 live bug "Scheduled AI blocks never fill": the schedule
  runner discarded the AI effects after the executor saved the pending flag.
  The write-back is now `Autogenesis.LlmResult`, shared by the channel and the
  runner.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.LlmResult

  describe "merge – the one shape rule" do
    test "a good result lands and clears pending and error" do
      stored = %{"tip_pending" => true, "tip_error" => "old"}
      out = LlmResult.merge(stored, "tip", "Bring water", false)

      assert out["tip"] == "Bring water"
      assert out["tip_pending"] == false
      refute Map.has_key?(out, "tip_error")
    end

    test "a failure leaves the target alone and says why" do
      stored = %{"quiz" => [%{"q" => "seeded"}], "quiz_pending" => true}
      out = LlmResult.merge(stored, "quiz", {:llm_error, "no model"}, false)

      assert out["quiz"] == [%{"q" => "seeded"}]
      assert out["quiz_pending"] == false
      assert out["quiz_error"] == "no model"
    end

    test "prose where a structure was seeded is a failed read, not a new value" do
      stored = %{"summary" => %{"rows" => []}, "summary_pending" => true}
      out = LlmResult.merge(stored, "summary", "Here is your summary", false)

      assert out["summary"] == %{"rows" => []}
      assert out["summary_error"] =~ "unexpected shape"
    end

    test "append adds to the list" do
      out = LlmResult.merge(%{"ideas" => ["a"]}, "ideas", ["b", "c"], true)
      assert out["ideas"] == ["a", "b", "c"]
    end
  end

  test "only AI effects are work; everything else goes back to the caller" do
    assert LlmResult.fill_task({:toast, "hi", "info"}) == nil
    assert %{target: "tip", append: false} = LlmResult.fill_task({:llm_prompt, "p", "tip", "text", false})
    assert %{target: "card", append: false} = LlmResult.fill_task({:ai_extract, "u", "i", %{}, "card"})

    # A worker's other effects are returned untouched (no client to reach).
    assert LlmResult.run_effects(1, "internal", [{:toast, "hi", "info"}]) == [{:toast, "hi", "info"}]
  end

  test "json output is decoded, fences and all; a bad blob is the empty state" do
    assert LlmResult.decode("```json\n[1,2]\n```", "json") == [1, 2]
    assert LlmResult.decode("not json", "json") == []
    assert LlmResult.decode("plain", "text") == "plain"
  end

  test "both schedule paths run the AI steps instead of discarding them" do
    src = File.read!("lib/autogenesis/workers/schedule_runner.ex")

    # Positive: two call sites, one per path (the cadence and the one-shot).
    assert length(String.split(src, "Autogenesis.LlmResult.stage(")) == 3
    refute src =~ "{ns, _effects} = ActionExecutor.execute"
  end

  test "the channel writes through the same function" do
    src = Autogenesis.SourceText.read!("lib/autogenesis_web/channels/build_channel.ex")
    assert src =~ "Autogenesis.LlmResult.write("
    assert src =~ "Autogenesis.LlmResult.stage("
  end
end
