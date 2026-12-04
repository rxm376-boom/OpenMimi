defmodule Autogenesis.NoCustomRolesTest do
  @moduledoc """
  PAGES DO NOT DECLARE ROLES (owner ruling, Sep 16 2026: custom roles are
  clutter). Owner, co-host and guest are the platform's. The custom-role engine
  – a top-level "roles" list with defaults, home screens, inheritance and
  capability flags, `set_member_role`, RoleManager – was deleted, and with it
  the deadlock regressions `role_gate_test.exs` pinned (it is archived outside
  the repo). What remains to pin: a declared list is dropped by repair and
  rejected by validation, a role reference names a built-in or is told what to
  write instead, and the everyone-words still get their own message.
  """

  use ExUnit.Case, async: true

  alias Autogenesis.AstIntegrityValidator, as: IV

  # A minimal AST that is otherwise valid: one screen, one control, one action.
  defp ast(overrides) do
    Map.merge(
      %{
        "initial_screen" => "home",
        "screens" => %{
          "home" => %{
            "type" => "Page",
            "children" => [%{"type" => "Button", "label" => "Log", "action_id" => "log_book"}]
          }
        },
        "actions" => %{
          "log_book" => %{
            "type" => "collection_insert",
            "collection" => "books",
            "value_source" => %{"title" => "$local.draft"}
          }
        }
      },
      overrides
    )
  end

  # A role reference now lives on a node's visible_roles (an action has no
  # role list), so that is where these checks look.
  defp gated(roles) do
    ast(%{
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [%{"type" => "Button", "label" => "Log", "action_id" => "log_book", "visible_roles" => roles}]
        }
      }
    })
  end

  test "repair drops a declared roles list, and the page then validates" do
    declared = ast(%{"roles" => [%{"id" => "coach", "default" => true}, %{"id" => "player"}]})

    repaired = IV.repair(declared)
    refute Map.has_key?(repaired, "roles")
    assert IV.validate(repaired) == :ok
  end

  test "validation rejects a declared roles list and says what to write instead" do
    assert {:error, errors} = IV.validate(ast(%{"roles" => [%{"id" => "staff"}]}))
    msg = Enum.find(errors, &(&1 =~ "roles"))
    assert msg =~ "Pages do not declare roles"
    assert msg =~ "host_only"
  end

  test "built-in role ids are accepted" do
    for builtin <- ~w(owner guest participant visitor) do
      errors =
        case IV.validate(gated([builtin])) do
          :ok -> []
          {:error, e} -> e
        end

      refute Enum.any?(errors, &(&1 =~ "not a role")), "#{builtin} is a built-in role: #{inspect(errors)}"
    end
  end

  test "\"allowed_roles\" became open_to: repair migrates it, validation names the new key" do
    visitor = ast(%{"actions" => %{"log_book" => %{"type" => "collection_insert", "collection" => "books", "value_source" => %{}, "allowed_roles" => ["visitor", "participant"]}}})
    assert IV.repair(visitor)["actions"]["log_book"]["open_to"] == "everyone"
    refute Map.has_key?(IV.repair(visitor)["actions"]["log_book"], "allowed_roles")

    members = ast(%{"actions" => %{"log_book" => %{"type" => "collection_insert", "collection" => "books", "value_source" => %{}, "allowed_roles" => ["participant"]}}})
    assert IV.repair(members)["actions"]["log_book"] == %{"type" => "collection_insert", "collection" => "books", "value_source" => %{}}

    owner = ast(%{"actions" => %{"log_book" => %{"type" => "collection_insert", "collection" => "books", "value_source" => %{}, "allowed_roles" => ["owner"]}}})
    assert IV.repair(owner)["actions"]["log_book"]["host_only"] == true

    assert {:error, errors} = IV.validate(visitor)
    assert Enum.any?(errors, &(&1 =~ "no longer exists" and &1 =~ "open_to"))

    assert {:error, errors} = IV.validate(ast(%{"actions" => %{"log_book" => %{"type" => "collection_insert", "collection" => "books", "value_source" => %{}, "open_to" => "members"}}}))
    assert Enum.any?(errors, &(&1 =~ "The only value is"))
  end

  test "any other id is not a role, and the message points at the platform's gates" do
    assert {:error, errors} = IV.validate(gated(["staff"]))
    msg = Enum.find(errors, &(&1 =~ "staff"))
    assert msg =~ "not a role"
    assert msg =~ "host_only"
    # The old hint told the model to declare the role top-level.
    refute msg =~ "declare it"
    refute msg =~ "top-level"
  end

  test "an everyone-word is told to delete the gate" do
    assert {:error, errors} = IV.validate(gated(["member"]))
    msg = Enum.find(errors, &(&1 =~ "member"))
    assert msg =~ "Leave the gate off"
  end

  test "a control shown only to the owner gets the matching server-side gate" do
    page =
      ast(%{
        "screens" => %{
          "home" => %{
            "type" => "Page",
            "children" => [
              %{"type" => "Button", "label" => "Log", "action_id" => "log_book", "visible_roles" => ["owner"]}
            ]
          }
        }
      })

    assert IV.repair(page)["actions"]["log_book"]["host_only"] == true
  end
end
