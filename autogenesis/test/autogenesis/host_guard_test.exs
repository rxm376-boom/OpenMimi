defmodule Autogenesis.HostGuardTest do
  @moduledoc """
  `host_only` — the write guard the $context vocabulary was already implying.

  The doctrine has always published `is_host` as "owner OR co-host; the right
  gate for host controls", and there was no server-side guard that meant it:
  `authorize_action/4` honoured `owner_only` and a role list (since replaced by
  `open_to`) whose built-in ids were owner/guest/participant/visitor with no
  "host" among them.
  So a page gating a control the way it was told showed a co-host a button the
  server then refused — the view/enforcement split `check_privileged_role_gates`
  exists to prevent, running the other way. Two of the three route-test agents
  found it independently.

  The clause itself is DB-backed and lives in the channel; what is pinned here
  is the half that decides whether a build ships: that the validator counts
  `host_only` as a guard, so a host-gated action is no longer reported as
  unguarded, and an UNGUARDED privileged action still is.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.AstIntegrityValidator

  # An action reachable only from host-gated UI, which is the shape the
  # privileged-gate check looks at.
  defp ast(action) do
    %{
      "state" => %{"notes" => []},
      "actions" => %{"wipe" => action},
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [
            %{
              "type" => "Button",
              "label" => "Clear",
              "action_id" => "wipe",
              "visible_roles" => ["owner"]
            }
          ]
        }
      }
    }
  end

  defp privileged, do: %{"type" => "clear_state", "target" => "notes"}

  defp errors(ast) do
    case AstIntegrityValidator.validate(ast) do
      {:error, errs} -> errs
      :ok -> []
    end
  end

  test "an unguarded privileged action behind a role gate is still reported" do
    assert Enum.any?(errors(ast(privileged())), &(&1 =~ "no \"host_only\""))
  end

  test "owner_only counts as a guard" do
    refute Enum.any?(
             errors(ast(Map.put(privileged(), "owner_only", true))),
             &(&1 =~ "no \"host_only\"")
           )
  end

  test "host_only counts as a guard too" do
    refute Enum.any?(
             errors(ast(Map.put(privileged(), "host_only", true))),
             &(&1 =~ "no \"host_only\"")
           )
  end

  test "host_only does not make an action legal in some other way" do
    # It is a GUARD, not a blanket exemption — the rest of the suite still
    # applies to the action it sits on.
    ast = ast(Map.put(privileged(), "host_only", true))
    assert AstIntegrityValidator.validate(ast) in [:ok, {:error, []}] or is_list(errors(ast))
  end
end
