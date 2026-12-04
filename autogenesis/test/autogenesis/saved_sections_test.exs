defmodule Autogenesis.SavedSectionsTest do
  use ExUnit.Case
  alias Autogenesis.{Accounts, AstWalker, NodeIdentity, Repo, SavedSections}
  alias Autogenesis.SavedSections.Fragment

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    :ok
  end

  defp bowling do
    path = Application.app_dir(:autogenesis, "priv/templates/bowling-night.json")
    path |> File.read!() |> Jason.decode!() |> Map.fetch!("ast") |> NodeIdentity.stamp()
  end

  defp user do
    {:ok, user} =
      Accounts.register_user(%{
        email: "sections-#{System.unique_integer([:positive])}@example.com"
      })

    user.id
  end

  defp destination do
    NodeIdentity.stamp(%{
      "ui" => %{
        "type" => "Page",
        "children" => [%{"type" => "Rsvp", "headcount_target" => "going"}]
      },
      "state" => %{"going" => 2, "_c0" => "Keep this", "unrelated" => 99}
    })
  end

  defp deposit_nid(tree),
    do:
      tree["screens"]["home"]["children"]
      |> Enum.find(&(&1["title"] == "Deposits"))
      |> Map.fetch!("nid")

  test "one private Bowling deposits section installs twice with independent forms, loads, scopes and settings" do
    source = bowling()
    nid = deposit_nid(source)

    source =
      source
      |> put_in(["state", "deposits"], [%{"payer_name" => "guest-private", "id" => "old-id"}])

    owner = user()
    assert {:ok, section} = SavedSections.save(owner, source, nid, "League deposits")
    assert section["delivery"]

    assert Enum.sort(Enum.map(section["settings"], & &1["key"])) == [
             "deposit_amount",
             "deposit_due"
           ]

    assert [^section] = SavedSections.list(owner)
    stranger = user()
    assert SavedSections.list(stranger) == []
    dest = destination()

    args = %{
      "id" => section["id"],
      "anchor" => dest["ui"]["nid"],
      "placement" => "inside",
      "settings" => %{"deposit_amount" => 15, "deposit_due" => "2027-01-15"}
    }

    assert {:error, _} = SavedSections.install_owned(stranger, dest, args)
    assert {:ok, once} = SavedSections.install_owned(owner, dest, args)

    assert {:ok, twice} =
             SavedSections.install_owned(
               owner,
               once,
               Map.merge(args, %{
                 "enable_delivery" => true,
                 "settings" => %{"deposit_amount" => 25}
               })
             )

    assert MapSet.difference(
             Autogenesis.ValidatorSuite.flat(once),
             Autogenesis.ValidatorSuite.flat(dest)
           ) == MapSet.new()

    assert MapSet.difference(
             Autogenesis.ValidatorSuite.flat(twice),
             Autogenesis.ValidatorSuite.flat(once)
           ) == MapSet.new()

    [first_loader, second_loader] = twice["on_mount"]
    first = String.replace_suffix(first_loader, "load_deposits", "")
    second = String.replace_suffix(second_loader, "load_deposits", "")
    assert first != second
    # Even a completely emptied event might retain rows under the old names.
    {:ok, fresh} = SavedSections.install_owned(owner, dest, args)
    refute hd(fresh["on_mount"]) in twice["on_mount"]
    assert twice["state"]["#{first}deposit_amount"] == 15
    assert twice["state"]["#{second}deposit_amount"] == 25
    assert twice["state"]["#{first}deposit_due"] == "2027-01-15"
    assert twice["state"]["_c0"] == "Keep this"
    assert twice["state"]["going"] == 2
    assert twice["state"]["#{first}deposits"] == []
    assert twice["state"]["#{second}deposits"] == []
    assert twice["actions"]["#{first}confirm_deposit"]["host_only"]

    assert twice["actions"]["#{second}record_deposit"]["on_true"]
           |> hd()
           |> Map.fetch!("collection") ==
             "#{second}deposits"

    assert twice["actions"]["#{first}load_deposits"]["target"] == "#{first}deposits"
    assert twice["on_mount"] == ["#{first}load_deposits", "#{second}load_deposits"]
    assert twice["scopes"]["#{first}deposits"] == source["scopes"]["deposits"]
    assert twice["derived_keys"]["#{first}my_deposit"]["source"] == "#{first}deposits"

    assert [schedule] = twice["scheduled_actions"]
    assert schedule["action_id"] == "#{second}nudge_organiser"
    assert schedule["id"] == "#{second}deposit_nudge"

    assert [trigger] = twice["triggers"]
    assert trigger["collection"] == "#{second}deposits"
    refute Autogenesis.AgentDrafts.DeliveryProgram.sends?(once)
    refute Jason.encode!(twice) =~ "guest-private"
    refute Map.has_key?(twice["schemas"], "memories")
    ids = AstWalker.reduce_nodes(twice, [], &[&1["nid"] | &2])
    assert Enum.uniq(ids) == ids
    refute nid in ids
    assert Jason.encode!(once["ui"]) =~ "$state.going"
    assert Jason.encode!(once["ui"]) =~ "#{first}confirm_deposit"
    assert Jason.encode!(once["ui"]) =~ "$context.is_host"

    {:ok, build} =
      Autogenesis.Sandbox.create_build(%{
        owner_id: owner,
        prompt: "League",
        raw_code: Jason.encode!(twice)
      })

    ctx = %{
      "build_id" => build.id,
      "caller_id" => "new-player",
      "caller_name" => "Ana",
      "guest_open" => true
    }

    Autogenesis.ActionExecutor.execute(
      once["actions"]["#{first}record_deposit"],
      once["state"],
      ctx
    )

    assert [%{"id" => receipt, "amount" => 15, "confirmed" => false}] =
             Autogenesis.Collections.list(build.id, "#{first}deposits")

    assert [] = Autogenesis.Collections.list(build.id, "#{second}deposits")
    confirm = Map.put(once["actions"]["#{first}confirm_deposit"], "payload", receipt)

    Autogenesis.ActionExecutor.execute(confirm, once["state"], %{
      "build_id" => build.id,
      "is_host" => true,
      "caller_id" => owner
    })

    assert [%{"confirmed" => true}] = Autogenesis.Collections.list(build.id, "#{first}deposits")

    assert {:error, _} =
             SavedSections.install_owned(
               owner,
               dest,
               put_in(args["settings"]["deposit_due"], "yesterday")
             )
  end

  test "state, filtered aliases and seal flags retain their privacy on the new event" do
    source =
      NodeIdentity.stamp(%{
        "ui" => %{
          "type" => "Page",
          "children" => [
            %{
              "type" => "Section",
              "children" => [
                %{"type" => "Text", "content" => "$state.private_score"},
                %{
                  "type" => "List",
                  "data_source" => "$state.qualified",
                  "template" => %{"type" => "Text", "content" => "$item.name"}
                }
              ]
            }
          ]
        },
        "state" => %{"private_score" => 0, "players" => [], "revealed" => false},
        "derived_keys" => %{
          "qualified" => %{
            "from" => "array_filter",
            "source" => "players",
            "match_key" => "qualifies",
            "match_value" => true
          }
        },
        "scopes" => %{
          "private_score" => %{"read_roles" => ["host"]},
          "qualified" => %{"sealed_until" => "revealed", "while_sealed" => "none"},
          "players" => %{"hide_fields" => %{"email" => %{"read_roles" => ["owner"]}}}
        }
      })

    assert {:ok, fragment} = Fragment.capture(source, hd(source["ui"]["children"])["nid"])
    destination = destination()

    assert {:ok, tree} =
             Fragment.install(destination, fragment, %{
               "anchor" => destination["ui"]["nid"],
               "placement" => "inside"
             })

    first =
      tree["scopes"]
      |> Map.keys()
      |> Enum.find(&String.ends_with?(&1, "_private_score"))
      |> String.replace_suffix("private_score", "")

    assert tree["scopes"]["#{first}private_score"] == source["scopes"]["private_score"]
    assert tree["scopes"]["#{first}players"] == source["scopes"]["players"]
    assert tree["scopes"]["#{first}qualified"]["sealed_until"] == "#{first}revealed"
    assert tree["state"]["#{first}revealed"] == false

    state =
      Map.merge(tree["state"], %{
        "#{first}private_score" => 42,
        "#{first}qualified" => [%{"name" => "Ann"}]
      })

    view =
      Autogenesis.StateProjection.project(state, tree["scopes"], %{
        owner?: false,
        roles: [],
        caller_id: "guest"
      })

    refute Map.has_key?(view, "#{first}private_score")
    assert view["#{first}qualified"] in [nil, []]
  end

  test "ancestor visibility survives installation, and implicit local bindings cannot collide" do
    guards = %{"show" => "$context.is_host", "visible_roles" => ["host"], "hidden" => true}

    tree =
      NodeIdentity.stamp(%{
        "ui" => %{
          "type" => "Page",
          "children" => [
            Map.merge(
              guards,
              %{
                "type" => "Card",
                "children" => [
                  %{
                    "type" => "Section",
                    "children" => [
                      %{"type" => "TextInput", "bind" => "$local.size"}
                    ]
                  }
                ]
              }
            )
          ]
        }
      })

    dest =
      NodeIdentity.stamp(%{
        "ui" => %{
          "type" => "Page",
          "children" => [
            %{"type" => "TextInput", "bind" => "$local.s1_size"}
          ]
        }
      })

    section = tree["ui"]["children"] |> hd() |> Map.fetch!("children") |> hd()
    assert {:ok, saved} = Fragment.capture(tree, section["nid"])

    assert {:ok, installed} =
             Fragment.install(dest, saved, %{
               "anchor" => dest["ui"]["nid"],
               "placement" => "inside"
             })

    [old, inserted] = installed["ui"]["children"]
    assert old["bind"] == "$local.s1_size"
    assert Map.take(inserted, Map.keys(guards)) == guards
    [local] = Map.keys(installed["local"])
    refute local == "s1_size"
    assert Jason.encode!(inserted) =~ "$local.#{local}"
  end

  test "data-only triggers and clocks keep working with delivery off, including named steps" do
    source =
      NodeIdentity.stamp(%{
        "ui" => %{
          "type" => "Page",
          "children" => [
            %{
              "type" => "Section",
              "children" => [%{"type" => "Text", "content" => "$state.counter"}]
            }
          ]
        },
        "state" => %{"counter" => 0, "met" => false},
        "actions" => %{
          "flag" => %{"type" => "update_state", "target" => "met", "value_source" => true},
          "flag_nested" => %{"type" => "sequence", "steps" => ["flag"]},
          "tell" => %{"type" => "notify", "to" => "$owner", "message" => "Reached"}
        },
        "triggers" => [
          %{
            "when" => "$state.counter >= 2",
            "do" => [
              %{"type" => "sequence", "steps" => ["flag_nested"]},
              %{"type" => "sequence", "steps" => ["tell"]}
            ]
          }
        ],
        "scheduled_actions" => [
          %{
            "id" => "clock",
            "action_id" => "flag_nested",
            "at_minute" => 600,
            "only_if" => "$state.counter"
          }
        ]
      })

    {:ok, fragment} = Fragment.capture(source, hd(source["ui"]["children"])["nid"])
    dest = destination()

    {:ok, tree} =
      Fragment.install(dest, fragment, %{"anchor" => dest["ui"]["nid"], "placement" => "inside"})

    [clock] = tree["scheduled_actions"]
    first = String.replace_suffix(clock["action_id"], "flag_nested", "")
    assert clock["id"] == "#{first}clock"

    assert hd(tree["triggers"])["do"] == [
             %{"type" => "sequence", "steps" => ["#{first}flag_nested"]}
           ]

    assert tree["actions"]["#{first}flag_nested"]["steps"] == ["#{first}flag"]

    {state, _effects} =
      Autogenesis.ActionExecutor.execute(
        %{"type" => "update_state", "target" => "#{first}counter", "value_source" => 2},
        tree["state"],
        %{"ast" => tree, "is_host" => true}
      )

    assert state["#{first}met"] == true
    refute Autogenesis.AgentDrafts.DeliveryProgram.sends?(tree)
  end

  test "declines an external page dependency before creating a broken section" do
    tree = bowling()
    nid = deposit_nid(tree)

    tree =
      put_in(tree, ["actions", "record_deposit"], %{"type" => "navigate", "screen" => "manage"})

    assert {:error, message} = Fragment.capture(tree, nid)
    assert message =~ "event-specific"
  end
end
