defmodule Autogenesis.BuildEnvelopeTest do
  @moduledoc """
  The builder is asked for the TREE and nothing else.

  Title and icon come from intake, which names the event before generation even
  starts (ai.ex writes them at ~895 and broadcasts, so the launcher shows the
  real name while the page is still building). Suggestions are computed by
  Autogenesis.SuggestionCandidates AFTER the build, where they can see the
  finished tree — the in-prompt candidate block only ever ran with
  existing_ast: nil on a fresh build, so it could suggest something the page
  already had.

  This is a SOURCE-reading guard, the same technique create_contract_test and
  context_keys_test use, because what it protects is the shape of a prompt
  string rather than a value any function returns. The doctrine is a product
  surface: putting these fields back is a product decision, and this test is
  what makes it a deliberate one.
  """
  use ExUnit.Case, async: true

  # Project-root relative, matching create_contract_test / context_keys_test:
  # mix test runs from the app root, and a path built off __DIR__ would break
  # the moment this file moves.
  @ai_path "lib/autogenesis/ai.ex"

  defp ai_source, do: Autogenesis.SourceText.read!(@ai_path)

  describe "the emitted envelope" do
    test "a fresh build is asked for the tree and its note, nothing else" do
      src = ai_source()

      # THE NOTE (owner, Sep 30 2026): 1-3 lines to the host after the tree.
      assert src =~ ~S({"ast": { ...AST... }, "note": ["..."], "desk": "..."}),
             "the fresh-build envelope spec is not the tree-and-note form"

      refute src =~ ~S("title": "<1-3 words>"),
             "the builder is being asked for a title again - intake names the event"

      refute src =~ ~S("suggestions": ["<next step>"),
             "the builder is being asked for suggestions again - the platform computes them"

      # AND NOT IN PROSE EITHER. The two refutes above pin the ENVELOPE's shape,
      # so they never saw the two sentences that asked for the same things in
      # words - a doctrine-only route test found both, eight months after the
      # envelope stopped carrying them: "Always also produce a short app title
      # (1-3 words) and a single emoji icon" at the end of a section, and the
      # final checklist's "the envelope includes a 1-3 word title and one emoji
      # icon". An instruction the envelope cannot satisfy is a rule the model
      # either breaks or wastes output on.
      refute src =~ "produce a short app title",
             "the doctrine is asking IN PROSE for a title the envelope has no slot for"

      refute src =~ "word title and one emoji icon",
             "the checklist is asking IN PROSE for a title/icon intake already owns"
    end

    test "an evolve is asked for the tree, its change summary and its note, nothing else" do
      src = ai_source()

      assert src =~ ~S({"ast": { ...complete AST... },)
      assert src =~ ~S("changes": {"added": ["..."], "changed": ["..."], "removed": ["..."]},),
             "the version history's change lists are evolve-only and stay"

      assert src =~ ~S("note": ["..."],),
             "the evolve envelope lost the host's note"

      assert src =~ ~S("desk": "..."}),
             "the evolve envelope lost the desk's part (AskDoors)"

      refute src =~ ~S({"title": "...", "icon": "<emoji>"),
             "the evolve envelope is asking for a title/icon again"

      refute src =~ ~S("suggestions": ["..."],)
    end

    test "neither suggestion block is interpolated into a prompt" do
      src = ai_source()

      refute src =~ ~S[#{suggestions_doctrine()}],
             "suggestions_doctrine/0 is back in a user turn"

      refute src =~ ~S[#{candidates_block}],
             "the candidate block is back in a user turn"

      refute src =~ "candidates_block = candidate_suggestions_block("
    end
  end

  describe "retire is not delete" do
    test "both builders are still on disk, ready to be re-armed" do
      src = ai_source()

      assert src =~ "def suggestions_doctrine do",
             "suggestions_doctrine/0 was deleted rather than retired"

      assert src =~ "def candidate_suggestions_block(",
             "candidate_suggestions_block/2 was deleted rather than retired"
    end
  end

  describe "envelope_meta" do
    test "suggestions come from the platform, computed against the finished tree" do
      src = ai_source()

      assert src =~ "clean_suggestions(platform_suggestions(ast))",
             "suggestions are no longer sourced from the platform"

      refute src =~ "clean_suggestions(m[\"suggestions\"])",
             "the model-emitted suggestions field is being read again"

      assert src =~ "defp envelope_meta(m, ast) do",
             "envelope_meta must take the resolved AST to compute suggestions from it"
    end

    test "a title or icon that still arrives is read, never discarded" do
      src = ai_source()

      # An in-flight or legacy envelope may still carry them. Reading them costs
      # nothing and is the difference between a graceful rollout and a window of
      # events called "Untitled App".
      assert src =~ ~S(title: m["title"],)
      assert src =~ ~S(icon: m["icon"],)

      refute src =~ "title: m[\"title\"] || \"Untitled App\"",
             "the old hardcoded default is back; the prompt's first line is the fallback now"
    end

    test "the title can never land on a placeholder" do
      src = ai_source()

      assert src =~ "(intake && intake.title) || meta.title || title_from_prompt(user_prompt)",
             "the prompt-derived last resort was removed from the fresh-build title write"

      assert src =~ "defp title_from_prompt(prompt) do"
    end
  end
end
