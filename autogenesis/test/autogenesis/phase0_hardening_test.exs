defmodule Autogenesis.Phase0HardeningTest do
  @moduledoc """
  Phase 0 (events pivot) — write-gate hardening before anonymous crowds.

  Covers the executor side: open_url scheme validation, privileged-notify
  sanitization + trigger fan-out budget; and the channel's pure helpers:
  dispatch-descending mutation flattening and the declared-input-bind
  collection behind update_input.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ActionExecutor
  alias AutogenesisWeb.BuildChannel

  # ====================================================================
  # open_url scheme gate
  # ====================================================================

  defp open_url_effects(url) do
    {_state, effects} = ActionExecutor.execute(%{"type" => "open_url", "url" => url}, %{})
    for {:open_url, u} <- effects, do: u
  end

  test "open_url passes http and https through unchanged" do
    assert open_url_effects("https://example.com/a?b=1") == ["https://example.com/a?b=1"]
    assert open_url_effects("http://example.com") == ["http://example.com"]
  end

  test "open_url drops javascript:, data:, file:, and intent: schemes" do
    assert open_url_effects("javascript:alert(1)") == []
    assert open_url_effects("data:text/html,<script>1</script>") == []
    assert open_url_effects("file:///etc/passwd") == []
    assert open_url_effects("intent://scan/#Intent;end") == []
  end

  test "open_url drops a whitespace-cloaked javascript: URL" do
    assert open_url_effects("  javascript:alert(1)") == []
  end

  test "open_url normalizes a bare host to https" do
    assert open_url_effects("example.com/menu") == ["https://example.com/menu"]
  end

  test "open_url drops schemeless junk that is not host-shaped" do
    assert open_url_effects("not a url") == []
    assert open_url_effects(":evil") == []
  end

  test "open_url gates the URL AFTER state resolution (attacker-influenced state)" do
    state = %{"link" => "javascript:alert(1)"}

    {_s, effects} =
      ActionExecutor.execute(%{"type" => "open_url", "url" => "$state.link"}, state)

    assert for({:open_url, u} <- effects, do: u) == []
  end

  # ====================================================================
  # privileged notify: sanitization + trigger budget
  # ====================================================================

  test "sanitize_notify_message strips control chars and caps length" do
    assert ActionExecutor.sanitize_notify_message("a\x00b\x1Fc") == "abc"

    long = String.duplicate("x", 600)
    assert String.length(ActionExecutor.sanitize_notify_message(long)) == 500

    assert ActionExecutor.sanitize_notify_message(nil) == ""
    assert ActionExecutor.sanitize_notify_message(%{"not" => "a string"}) == ""
  end

  test "notify_contact: the owner, a co-host and automations may send; a guest and a page load may not" do
    allowed? = &ActionExecutor.contact_notify_allowed?(%{"$context" => &1})

    assert allowed?.(%{"is_owner" => true})
    assert allowed?.(%{"is_owner" => false, "is_host" => true})
    assert allowed?.(%{"automation" => true})

    refute allowed?.(%{"is_owner" => false, "is_host" => false})
    refute allowed?.(%{"on_mount" => true, "suppress_triggers" => true})
    refute allowed?.(%{})
  end

  test "notify budget: owner trips are unmetered" do
    state = %{"$context" => %{"is_owner" => true, "automation_source" => "trigger"}}

    assert Enum.all?(1..50, fn _ ->
             ActionExecutor.privileged_notify_budget_ok?(state, -System.unique_integer([:positive]))
           end)
  end

  test "notify budget: non-trigger automation (schedulers/workers) is unmetered" do
    state = %{"$context" => %{"automation" => true}}

    assert Enum.all?(1..50, fn _ ->
             ActionExecutor.privileged_notify_budget_ok?(state, -System.unique_integer([:positive]))
           end)
  end

  test "notify budget: a guest-tripped trigger spends a per-build budget" do
    state = %{"$context" => %{"is_owner" => false, "automation" => true, "automation_source" => "trigger"}}
    build_id = -System.unique_integer([:positive])

    results = Enum.map(1..12, fn _ -> ActionExecutor.privileged_notify_budget_ok?(state, build_id) end)

    # 10/hour burst cap: the first 10 pass, the rest are refused.
    assert Enum.take(results, 10) == List.duplicate(true, 10)
    assert Enum.drop(results, 10) == List.duplicate(false, 2)
  end

  # ====================================================================
  # authorize_write_scope mutation flattening — dispatch descent
  # ====================================================================

  @actions_map %{
    "hidden_write" => %{"type" => "set_timestamp", "target" => "secret_key"},
    "loop_a" => %{"type" => "sequence", "steps" => ["loop_b"]},
    "loop_b" => %{"type" => "sequence", "steps" => ["loop_a"]}
  }

  defp mutation_targets(action) do
    BuildChannel.mutations(action, @actions_map)
    |> Enum.map(& &1["target"])
  end

  test "mutations descends dispatch inline case branches" do
    action = %{
      "type" => "dispatch",
      "on" => "$local.mode",
      "cases" => %{"a" => [%{"type" => "increment_number", "target" => "count"}]}
    }

    assert mutation_targets(action) == ["count"]
  end

  test "mutations resolves a dispatch case naming an AST action" do
    action = %{"type" => "dispatch", "on" => "$local.mode", "cases" => %{"x" => "hidden_write"}}
    assert mutation_targets(action) == ["secret_key"]
  end

  test "mutations descends the dispatch default branch" do
    action = %{
      "type" => "dispatch",
      "on" => "$local.mode",
      "cases" => %{},
      "default" => [%{"type" => "array_push", "target" => "rows", "value" => %{}}]
    }

    assert mutation_targets(action) == ["rows"]
  end

  test "mutations resolves bare-string sequence steps from the actions map" do
    action = %{"type" => "sequence", "steps" => ["hidden_write"]}
    assert mutation_targets(action) == ["secret_key"]
  end

  test "mutations survives a named-action cycle" do
    action = %{"type" => "sequence", "steps" => ["loop_a"]}
    assert mutation_targets(action) == []
  end

  test "mutations still flattens sequence and conditional (no regression)" do
    action = %{
      "type" => "sequence",
      "steps" => [
        %{"type" => "increment_number", "target" => "a"},
        %{
          "type" => "conditional",
          "on_true" => [%{"type" => "set_timestamp", "target" => "b"}],
          "on_false" => [%{"type" => "set_timestamp", "target" => "c"}]
        }
      ]
    }

    assert mutation_targets(action) == ["a", "b", "c"]
  end

  # ====================================================================
  # update_input declared-bind allowlist
  # ====================================================================

  test "collect_input_binds finds node binds and normalizes bare keys to $local" do
    ast = %{
      "screens" => [
        %{
          "type" => "Page",
          "children" => [
            %{"type" => "TextInput", "bind" => "$state.shared_note"},
            %{"type" => "TextInput", "bind" => "draft"}
          ]
        }
      ]
    }

    set = BuildChannel.collect_input_binds(ast)
    assert MapSet.member?(set, "$state.shared_note")
    assert MapSet.member?(set, "$local.draft")
    refute MapSet.member?(set, "$state.other_key")
  end

  test "collect_input_binds reaches binds in non-node data lists (Form fields)" do
    ast = %{
      "children" => [
        %{
          "type" => "Form",
          "fields" => [%{"label" => "Name", "bind" => "$state.rsvp_name"}]
        }
      ]
    }

    assert MapSet.member?(BuildChannel.collect_input_binds(ast), "$state.rsvp_name")
  end

  test "collect_input_binds includes Tabs active_tab and the renderer fallback" do
    ast = %{"children" => [%{"type" => "Tabs", "active_tab" => "$local.section"}]}
    set = BuildChannel.collect_input_binds(ast)
    assert MapSet.member?(set, "$local.section")
    # Renderer-hardcoded fallback bind is always allowed.
    assert MapSet.member?(set, "$local.active_tab")
  end

  test "collect_input_binds descends audience forks" do
    ast = %{
      "children" => [],
      "audiences" => %{
        "external" => %{"children" => [%{"type" => "TextInput", "bind" => "$state.guest_field"}]}
      }
    }

    assert MapSet.member?(BuildChannel.collect_input_binds(ast), "$state.guest_field")
  end
end
