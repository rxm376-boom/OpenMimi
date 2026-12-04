defmodule Autogenesis.AgentDraftsTest do
  use ExUnit.Case
  import Ecto.Query

  alias Autogenesis.{Accounts, AgentDrafts, Repo, Sandbox}
  alias Autogenesis.Sandbox.{Build, Store}

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    actor = account()
    %{actor: actor}
  end

  defp account do
    {:ok, user} =
      Accounts.register_user(%{email: "draft-#{System.unique_integer([:positive])}@example.test"})

    %{user_id: user.id, client_id: "personal"}
  end

  defp create(actor, opts \\ %{}),
    do:
      AgentDrafts.call(
        "create_draft",
        Map.merge(%{"title" => "Neighborhood meetup", "idempotency_key" => "create"}, opts),
        actor
      )

  defp edit(actor, d, ops, key),
    do:
      AgentDrafts.call(
        "edit_draft",
        %{
          "draft_id" => d["draft_id"],
          "base_revision" => d["revision"],
          "operations" => ops,
          "idempotency_key" => key
        },
        actor
      )

  defp get(d, actor),
    do: AgentDrafts.call("get_draft", %{"draft_id" => d["draft_id"], "view" => "document"}, actor)

  defp publish(d, actor, key \\ "publish"),
    do:
      AgentDrafts.call(
        "publish_draft",
        %{
          "draft_id" => d["draft_id"],
          "base_revision" => d["revision"],
          "idempotency_key" => key
        },
        actor
      )

  test "a named action and its control can be authored atomically and read without the document",
       %{actor: a} do
    {:ok, d} = create(a, %{"facts" => %{"date" => "2027-01-12"}})
    {:ok, %{"document" => tree}} = get(d, a)
    anchor = get_in(tree, ["screens", "home", "children", Access.at(0), "nid"])
    action = %{"type" => "show_toast", "message" => "Thank you!", "open_to" => "everyone"}

    change = %{
      "op" => "set_definition",
      "family" => "action",
      "key" => "welcome",
      "value" => action
    }

    button = %{
      "op" => "insert_block",
      "anchor_nid" => anchor,
      "subtree" => %{"type" => "Button", "label" => "Read welcome", "action_id" => "welcome"}
    }

    assert {:ok, edited} = edit(a, d, [change, button], "welcome")
    read = %{"draft_id" => d["draft_id"], "view" => "definition", "family" => "action"}
    assert {:ok, %{"keys" => keys}} = AgentDrafts.call("get_draft", read, a)
    assert "welcome" in keys

    assert {:ok, %{"value" => %{"message" => "Thank you!"}}} =
             AgentDrafts.call("get_draft", Map.put(read, "key", "welcome"), a)

    assert {:error, :stale_revision, _} = edit(a, d, [change], "stale")
    remove = Map.drop(Map.put(change, "op", "remove_definition"), ["value"])

    assert {:error, :invalid_edit, _} =
             edit(a, edited, [%{"op" => "set_title", "title" => "Uncommitted"}, remove], "remove")

    assert {:ok, %{"title" => "Neighborhood meetup"}} = get(edited, a)
    assert {:ok, _} = publish(edited, a)
  end

  test "named slot choices are applied to the inserted recipe's own collision-free binding", %{
    actor: a
  } do
    {:ok, d} = create(a)
    {:ok, %{"document" => tree}} = get(d, a)
    anchor = get_in(tree, ["screens", "home", "children", Access.at(0), "nid"])
    op = %{"op" => "insert_recipe", "recipe" => "signup_slots", "anchor_nid" => anchor}

    configured =
      Map.put(op, "inputs", %{"choices" => [%{"id" => "north", "label" => "North pickup"}]})

    assert {:ok, edited} = edit(a, d, [op, configured], "rides")
    [one, two] = edited["insertions"]
    [first] = one["seed_keys"]
    [second] = two["seed_keys"]
    assert first != second
    read = %{"draft_id" => edited["draft_id"], "view" => "seed"}
    assert {:ok, %{"value" => []}} = AgentDrafts.call("get_draft", Map.put(read, "key", first), a)

    assert {:ok, %{"value" => [%{"id" => "north", "available" => true, "who" => ""}]}} =
             AgentDrafts.call("get_draft", Map.put(read, "key", second), a)

    assert {:error, :invalid_edit, %{"code" => "invalid_recipe_inputs", "index" => 0}} =
             edit(
               a,
               edited,
               [
                 put_in(configured, ["inputs", "choices"], [
                   %{"id" => "x", "label" => "a"},
                   %{"id" => "x", "label" => "b"}
                 ])
               ],
               "dupes"
             )
  end

  test "Bowling Night named reads locate the exact callout, deposit control, loaders and pulse",
       %{actor: a} do
    {:ok, d} = create(a, %{"template_slug" => "bowling-night"})

    read = fn family, key, options ->
      {:ok, result} =
        AgentDrafts.call(
          "get_draft",
          Map.merge(
            %{
              "draft_id" => d["draft_id"],
              "view" => "definition",
              "family" => family,
              "key" => key
            },
            options
          ),
          a
        )

      result
    end

    remaining = read.("derivation", "still_needed", %{})
    assert %{"family" => "seed", "key" => "headcount"} in remaining["dependencies"]
    callout = Enum.find(remaining["readers"], &(&1["type"] == "Callout"))

    assert {:ok, %{"node" => %{"type" => "Callout"}}} =
             AgentDrafts.call(
               "get_draft",
               %{
                 "draft_id" => d["draft_id"],
                 "view" => "node",
                 "nid" => callout["nid"]
               },
               a
             )

    record = read.("action", "record_deposit", %{})
    assert %{"family" => "schema", "key" => "deposits"} in record["dependencies"]
    assert Enum.any?(record["readers"], &(&1["type"] == "Button"))
    deposits = read.("schema", "deposits", %{})
    assert Enum.any?(deposits["readers"], &(&1["path"] == ["actions", "record_deposit"]))
    assert Enum.any?(deposits["readers"], &(&1["path"] == ["triggers", 1]))
    assert read.("schema", "deposits", %{"limit" => 1})["next_offset"] == 1

    assert Enum.any?(
             read.("action", "load_deposits", %{})["readers"],
             &(&1["path"] == ["on_mount", 0])
           )

    assert %{"family" => "seed", "key" => "headcount"} in read.(
             "pointer",
             "pulse",
             %{}
           )["dependencies"]

    refute Enum.any?(
             read.("derivation", "deposits_confirmed", %{})["readers"],
             &(&1["path"] == ["pulse"])
           )
  end

  test "a host saves a private section once and can install it in another draft", %{actor: a} do
    {:ok, source} = create(a, %{"template_slug" => "bowling-night"})
    {:ok, %{"document" => tree}} = get(source, a)

    section =
      Enum.find(
        tree["screens"]["home"]["children"],
        &(&1["type"] == "Section" and &1["title"] == "Deposits")
      )

    args = %{
      "draft_id" => source["draft_id"],
      "base_revision" => source["revision"],
      "nid" => section["nid"],
      "name" => "Bowling deposits",
      "idempotency_key" => "save-deposits"
    }

    assert {:ok, %{"section" => saved} = first_save} = AgentDrafts.call("save_section", args, a)
    assert {:ok, ^first_save} = AgentDrafts.call("save_section", args, a)
    assert {:ok, %{"sections" => [^saved]}} = AgentDrafts.call("list_saved_sections", %{}, a)
    stranger = account()
    assert {:ok, %{"sections" => []}} = AgentDrafts.call("list_saved_sections", %{}, stranger)
    assert {:error, :not_found, _} = AgentDrafts.call("save_section", args, stranger)

    insert = fn actor, options, key ->
      {:ok, dest} = create(actor, %{"idempotency_key" => key})
      {:ok, %{"document" => doc}} = get(dest, actor)
      anchor = hd(doc["screens"]["home"]["children"])["nid"]

      op =
        Map.merge(
          %{"op" => "insert_saved_section", "id" => saved["id"], "anchor_nid" => anchor},
          options
        )

      edit(actor, dest, [op], "install-" <> key)
    end

    assert {:error, :invalid_section, _} = insert.(stranger, %{}, "private-library")

    assert {:error, :insufficient_scope, _} =
             insert.(
               Map.put(a, :scopes, ["events:write"]),
               %{"enable_delivery" => true},
               "delivery"
             )

    assert {:ok, copy} = insert.(a, %{}, "new-event")
    assert {:ok, %{"document" => copied_tree}} = get(copy, a)
    assert Enum.any?(copied_tree["screens"]["home"]["children"], &(&1["title"] == "Deposits"))

    assert {:ok, %{"valid" => true}} =
             AgentDrafts.call("validate_draft", %{"draft_id" => copy["draft_id"]}, a)
  end

  test "inert drafts, atomic edits, private version-pinned publish, and authorization", %{
    actor: a
  } do
    {:ok, d} = create(a, %{"facts" => %{"date" => "2027-01-12", "capacity" => 10}})
    {:ok, ^d} = create(a, %{"facts" => %{"date" => "2027-01-12", "capacity" => 10}})
    assert {:error, :idempotency_conflict, _} = create(a)
    assert is_nil(Repo.one(from(b in Build, where: b.owner_id == ^a.user_id)))
    assert {:error, :not_found, _} = get(d, account())
    {:ok, view} = get(d, a)
    nid = get_in(view, ["document", "screens", "home", "children", Access.at(0), "nid"])
    assert is_binary(nid)

    {:ok, edited} =
      edit(
        a,
        d,
        [
          %{"op" => "patch_node", "nid" => nid, "props" => %{"content" => "Bring your best idea"}}
        ],
        "copy"
      )

    assert {:error, :stale_revision, _} = publish(d, a, "old")

    assert {:error, :invalid_edit, _} =
             edit(
               a,
               edited,
               [
                 %{"op" => "set_title", "title" => "Discard this"},
                 %{"op" => "patch_node", "nid" => "missing", "props" => %{}}
               ],
               "batch"
             )

    assert {:ok, %{"title" => "Neighborhood meetup"}} = get(edited, a)

    assert {:ok, %{"valid" => true}} =
             AgentDrafts.call("validate_draft", %{"draft_id" => d["draft_id"]}, a)

    assert {:ok, %{"read_only" => true, "mode" => "host"}} =
             AgentDrafts.call(
               "preview_draft",
               %{"draft_id" => d["draft_id"], "revision" => edited["revision"]},
               a
             )

    assert {:error, :stale_revision, _} =
             AgentDrafts.call(
               "preview_draft",
               %{"draft_id" => d["draft_id"], "revision" => d["revision"]},
               a
             )

    assert {:ok, published} = publish(edited, a)
    assert published["visibility"] == "private"
    assert {:ok, ^published} = publish(edited, a)
    b = Sandbox.get_build!(published["event_id"])

    assert {b.capacity, b.lifecycle, b.lifecycle_param, b.visibility} ==
             {10, "dated", "2027-01-12", "private"}

    assert b.raw_code =~ "Bring your best idea"
    assert Sandbox.count_app_versions_for_build(b.id) == 1
  end

  test "custom full document, fork, and disallowed effects", %{actor: a} do
    {:ok, d} = create(a)
    {:ok, view} = get(d, a)

    custom =
      put_in(view["document"], ["screens", "map"], %{
        "type" => "Container",
        "children" => [%{"type" => "Text", "content" => "Private map"}]
      })

    bad =
      put_in(custom, ["actions", "autopilot"], %{
        "type" => "sequence",
        "steps" => [%{"type" => "notify_all"}]
      })

    assert {:error, :invalid_edit, _} =
             edit(a, d, [%{"op" => "replace_surface", "document" => bad}], "bad")

    assert {:ok, d} =
             edit(
               a,
               d,
               [%{"op" => "replace_surface", "surface" => "external", "document" => custom}],
               "fork"
             )

    assert {:ok, view} =
             AgentDrafts.call(
               "get_draft",
               %{"draft_id" => d["draft_id"], "view" => "document", "surface" => "external"},
               a
             )

    assert view["document"]["screens"]["map"]
    {:ok, internal} = get(d, a)
    refute internal["document"]["screens"]["map"]
  end

  test "saved host edits conflict and guest data is preserved", %{actor: a} do
    {:ok, d} = create(a)
    {:ok, p} = publish(d, a)
    id = p["event_id"]
    {:ok, revision} = create(a, %{"event_id" => id, "idempotency_key" => "second"})
    original = Sandbox.get_build!(id)
    {:ok, _} = Sandbox.update_build(original, %{title: "Edited from Flutter"})
    assert {:error, :event_changed, _} = publish(revision, a, "conflict")

    {:ok, fresh} = create(a, %{"event_id" => id, "idempotency_key" => "third"})
    Autogenesis.Builds.Draft.mark_rewriting(id, a.user_id)
    assert {:error, :event_changed, _} = publish(fresh, a, "while-mimi-is-rewriting")
    Autogenesis.Builds.Draft.clear_rewriting(id)
    Store.put_quiet(id, "app_state", %{"claims" => [%{"id" => "claim-123"}]})
    assert {:ok, _} = publish(fresh, a, "save")
    assert Store.get_raw(id, "app_state") == %{"claims" => [%{"id" => "claim-123"}]}
    assert Sandbox.count_app_versions_for_build(id) == 2
  end

  test "a co-host can publish edits to a native page after the host finishes visual editing", %{actor: owner} do
    {:ok, original} = Sandbox.create_build(%{
      owner_id: owner.user_id,
      prompt: "Book club",
      title: "Book club",
      raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})
    })
    cohost = account()
    :ok = Sandbox.add_member(original, cohost.user_id, "invite")
    assert {:error, :not_found, _} = create(cohost, %{"event_id" => original.id})
    {:ok, _} = Sandbox.set_cohost(original.id, cohost.user_id, true)
    {:ok, draft} = create(cohost, %{"event_id" => original.id})
    {:ok, edited} = edit(cohost, draft, [%{"op" => "set_title", "title" => "Sunday book club"}], "rename")

    Autogenesis.Builds.Draft.put_override(original.id, "_c1", "Reading together")
    assert {:error, :event_changed, _} = publish(edited, cohost)
    assert Sandbox.get_build!(original.id).title == original.title
    Autogenesis.Builds.Draft.clear(original.id)

    assert {:ok, _} = publish(edited, cohost)
    saved = Sandbox.get_build!(original.id)
    assert saved.title == "Sunday book club"
    assert saved.owner_id == owner.user_id
  end

  test "template and shell can create detached pages; facts cannot send invitations", %{actor: a} do
    assert {:ok, shell} = create(a, %{"shell" => "gathering"})
    assert {:ok, page} = get(shell, a)
    assert page["document"]["screens"]["after"]

    assert {:ok, _} =
             create(a, %{"template_slug" => "potluck", "idempotency_key" => "from-gallery"})

    assert {:error, :invalid_facts, _} =
             create(a, %{
               "facts" => %{"cohost_emails" => ["other@example.test"]},
               "idempotency_key" => "send"
             })

    assert Repo.aggregate(from(b in Build, where: b.owner_id == ^a.user_id), :count) == 0
  end

  test "template host artwork and recipes survive through an actual publish", %{actor: a} do
    {:ok, d} = create(a, %{"template_slug" => "potluck"})
    {:ok, doc} = get(d, a)
    anchor = doc["document"]["screens"][doc["document"]["initial_screen"]]["children"] |> hd()

    {:ok, edit} =
      edit(
        a,
        d,
        [
          %{"op" => "insert_recipe", "recipe" => "rsvp", "anchor_nid" => anchor["nid"]},
          %{"op" => "set_artwork", "artwork" => %{"motif_display" => "Picnic"}}
        ],
        "custom"
      )

    {:ok, preview} = AgentDrafts.browser_preview(%{"draft_id" => d["draft_id"]}, a)
    expected = Autogenesis.TemplatePhotos.attrs("potluck")
    assert preview["appearance"]["artwork"]["cover_image"] == expected.cover_image
    assert {:ok, %{"published" => true, "event_id" => id}} = publish(edit, a)
    build = Sandbox.get_build!(id)
    assert build.motif_display == "Picnic"
    assert build.cover_credit == expected.cover_credit
    assert build.cover_image == expected.cover_image
    assert build.motif_variant == "photo"

    {:ok, next} = create(a, %{"event_id" => id, "idempotency_key" => "change-cover"})
    change = %{"op" => "set_artwork", "artwork" => %{"cover_image" => "", "motif_variant" => "none"}}
    {:ok, changed} = edit(a, next, [change], "hide")
    {:ok, _} = publish(changed, a, "finish")
    updated = Sandbox.get_build!(id)
    assert updated.motif_variant == "none" and updated.cover_image == ""
    assert is_nil(updated.cover_credit)
  end

  test "the published auction keeps its winner notice and an altered delivery requires messaging authority",
       %{actor: owner} do
    a = Map.put(owner, :scopes, ~w(events:create events:write events:publish))
    {:ok, d} = create(a, %{"template_slug" => "silent-auction"})
    assert {:ok, %{"event_id" => id}} = publish(d, a)
    ast = Jason.decode!(Sandbox.get_build!(id).raw_code)

    assert Enum.any?(
             ast["actions"]["close_lot"]["steps"],
             &(&1["type"] == "notify" and &1["to"] == "$action_payload.winner_id")
           )

    winner = account().user_id
    Sandbox.add_member(Sandbox.get_build!(id), winner, "invite")

    lot = %{
      "id" => "first",
      "title" => "Concert tickets",
      "winner_id" => winner,
      "winner_name" => "Guest",
      "status" => "open"
    }

    close = Map.put(ast["actions"]["close_lot"], "payload", lot)
    context = %{"caller_id" => a.user_id, "build_id" => id, "is_owner" => true}
    {result, _} = Autogenesis.ActionExecutor.execute(close, %{"lots" => [lot]}, context)
    assert [%{"status" => "sold"}] = result["lots"]

    assert Repo.exists?(
             from delivery in Autogenesis.Notifications.Delivery,
               where:
                 delivery.build_id == ^id and delivery.user_id == ^winner and
                   like(delivery.message, "%You won Concert tickets%")
           )

    # Delivery happened before the winner connected an agent. Both clients
    # operate on the native delivery, which only its recipient can acknowledge.
    inbox = %{
      user_id: winner,
      grant_id: winner,
      scopes: ~w(notifications:read notifications:write)
    }

    another = %{inbox | user_id: a.user_id, grant_id: a.user_id}
    {:ok, mine} = Autogenesis.AgentInbox.call("list_notifications", %{}, inbox)

    notice =
      Enum.find(
        mine["notifications"],
        &String.contains?(&1["message"], "You won Concert tickets")
      )

    assert is_integer(notice["notification_id"])
    {:ok, theirs} = Autogenesis.AgentInbox.call("list_notifications", %{}, another)

    refute Enum.any?(
             theirs["notifications"],
             &(&1["notification_id"] == notice["notification_id"])
           )

    ack = %{"notification_id" => notice["notification_id"], "idempotency_key" => "read-win"}

    assert {:error, "not_found", _} =
             Autogenesis.AgentInbox.call("mark_notifications_read", ack, another)

    assert {:ok, %{"read_at" => read_at}} =
             Autogenesis.AgentInbox.call("mark_notifications_read", ack, inbox)

    assert {:ok, winner_delivery} =
             Autogenesis.Notifications.get_delivery(notice["notification_id"], winner)

    assert read_at == DateTime.to_iso8601(winner_delivery.read_at)

    {:ok, opened} = create(a, %{"event_id" => id, "idempotency_key" => "reopen-auction"})
    {:ok, %{"document" => doc}} = get(opened, a)

    changed =
      update_in(doc, ["actions", "close_lot", "steps"], fn steps ->
        Enum.map(steps, fn
          %{"type" => "notify"} = notice -> Map.put(notice, "message", "Your lot is ready.")
          step -> step
        end)
      end)

    {:ok, edited} =
      edit(a, opened, [%{"op" => "replace_surface", "document" => changed}], "edit-notice")

    assert {:error, :forbidden, _} = publish(edited, a, "denied")
    assert {:ok, _} = publish(edited, %{a | scopes: ["messages:send" | a.scopes]}, "authorized")
  end

  test "the original gallery can publish its native startup, while custom drafts cannot add visitor writes",
       %{actor: a} do
    {:ok, draft} = create(a, %{"template_slug" => "long-distance-manager"})
    {:ok, %{"document" => document}} = get(draft, a)
    assert "ensure_my_profile" in document["on_mount"]
    assert "refresh_my_weather" in document["on_mount"]

    changed_startup =
      put_in(document, ["actions", "ensure_my_profile", "condition"], "$context.is_host")

    assert {:error, :invalid_edit, %{"diagnostics" => rejected}} =
             edit(a, draft, [%{"op" => "replace_surface", "document" => changed_startup}], "startup")

    assert Enum.any?(rejected, &(&1["code"] == "mount_requires_read_action"))

    button = %{"type" => "Button", "label" => "Visit list", "action_id" => "open_visit_list"}

    with_button =
      document
      |> put_in(["actions", "open_visit_list"], %{"type" => "navigate", "screen" => "visits"})
      |> update_in(["screens", "home", "children"], &(&1 ++ [button]))

    {:ok, edited} =
      edit(a, draft, [%{"op" => "replace_surface", "document" => with_button}], "button")

    {:ok, published} = publish(edited, a)
    saved = Sandbox.get_build!(published["event_id"]).raw_code |> Jason.decode!()
    assert saved["on_mount"] == document["on_mount"]
    assert saved["actions"]["open_visit_list"]["screen"] == "visits"

    {:ok, blank} = create(a, %{"idempotency_key" => "blank"})

    assert {:error, :invalid_edit, %{"diagnostics" => errors}} =
             edit(a, blank, [%{"op" => "replace_surface", "document" => document}], "inject")

    assert Enum.any?(errors, &(&1["code"] == "mount_requires_read_action"))

    assert {:error, :invalid_facts, _} =
             edit(
               a,
               blank,
               [%{"op" => "set_facts", "facts" => %{"_starter_mounts" => %{}}}],
               "spoof"
             )
  end

  test "publishing registers one carpool schedule and later edits preserve its native pause", %{
    actor: a
  } do
    {:ok, draft} = create(a, %{"template_slug" => "carpool-crew"})
    {:ok, %{"event_id" => id}} = publish(draft, a)

    refresh = fn ->
      Autogenesis.AgentDrafts.PublishWorker.perform(%Oban.Job{args: %{"build_id" => id}})
      Store.get_raw(id, "schedules")["entries"]
    end

    assert [%{"id" => "morning_driver_nudge", "at_minute" => 450, "enabled" => true}] = refresh.()

    assert {:ok, _} =
             Autogenesis.Automations.set_enabled(id, "scheduled", "morning_driver_nudge", false)

    {:ok, next} = create(a, %{"event_id" => id, "idempotency_key" => "carpool-edit"})
    {:ok, _} = publish(next, a, "republish-carpool")
    assert [%{"id" => "morning_driver_nudge", "enabled" => false}] = refresh.()
  end

  test "only a buyer's explicit interaction can place an order", %{actor: a} do
    {:ok, d} = create(a, %{"template_slug" => "bake-sale"})

    {:ok, %{"valid" => true}} =
      AgentDrafts.call("validate_draft", %{"draft_id" => d["draft_id"]}, a)

    {:ok, view} = get(d, a)
    tree = view["document"]

    bad =
      Map.put(tree, "scheduled_actions", [
        %{"id" => "auto", "action_id" => "place_order", "every_minutes" => 60}
      ])

    assert {:error, :invalid_edit, %{"diagnostics" => diags}} =
             edit(a, d, [%{"op" => "replace_surface", "document" => bad}], "auto")

    assert Enum.any?(diags, &(&1["code"] == "order_requires_buyer_action"))
  end

  test "new event editing scope cannot be used to rewrite an existing event", %{actor: a} do
    {:ok, d} = create(a)
    {:ok, p} = publish(d, a)

    assert {:error, :forbidden, _} =
             create(Map.put(a, :scopes, ["events:create"]), %{
               "event_id" => p["event_id"],
               "idempotency_key" => "existing"
             })
  end

  test "host-only words are projected without importing guest participation into the draft" do
    tree =
      Autogenesis.NodeIdentity.stamp(%{
        "state" => %{"pitch" => "Seed", "list" => []},
        "ui" => %{"type" => "EditInline", "value" => "$state.pitch"}
      })

    author =
      AgentDrafts.Compiler.author_document(tree, fn _ ->
        %{"pitch" => "Edited in Flutter", "list" => [%{"name" => "Private guest"}]}
      end)

    assert author["state"]["pitch"] == "Edited in Flutter"
    assert author["state"]["list"] == []
  end

  test "calendar sequence, multiday duration, and managed meeting sync commit once with the new design",
       %{actor: a} do
    {:ok, d} = create(a, %{"facts" => %{"date" => "2027-04-10"}})
    {:ok, created} = publish(d, a)
    first = Sandbox.get_build!(created["event_id"])
    first = Repo.update!(Ecto.Changeset.change(first, lifecycle_end: "2027-04-12"))
    Store.put_quiet(first.id, "call", %{"provider" => "zoom", "external_id" => "example"})
    {:ok, existing} = create(a, %{"event_id" => first.id, "idempotency_key" => "reopen"})

    {:ok, changed} =
      edit(a, existing, [%{"op" => "set_facts", "facts" => %{"date" => "2027-04-14"}}], "move")

    {:ok, p} = publish(changed, a, "publish-edited")
    assert {:ok, ^p} = publish(changed, a, "publish-edited")
    latest = Sandbox.get_build!(first.id)
    assert {latest.lifecycle_param, latest.lifecycle_end} == {"2027-04-14", "2027-04-16"}
    assert latest.revision == (first.revision || 0) + 1

    assert Repo.aggregate(
             from(j in Oban.Job,
               where:
                 j.worker == "Autogenesis.Workers.CallSync" and
                   fragment("?->>'build_id' = ?", j.args, ^to_string(first.id))
             ),
             :count
           ) == 1
  end

  test "new and going browser canvases resolve the guest fork, scoped state, host controls and address gates",
       %{actor: a} do
    {:ok, d} =
      create(a, %{
        "facts" => %{"location" => %{"name" => "The venue", "address" => "42 Example St"}}
      })

    {:ok, p} = publish(d, a)
    b = Sandbox.get_build!(p["event_id"])
    Repo.update!(Ecto.Changeset.change(b, guest_privacy: "rsvp"))
    {:ok, draft} = create(a, %{"event_id" => b.id, "idempotency_key" => "reopen"})
    {:ok, view} = get(draft, a)
    tree = view["document"]

    tree =
      tree
      |> Map.put("state", %{"backstage" => "private field", "headline" => "Welcome"})
      |> Map.put("scopes", %{"backstage" => %{"read_roles" => ["host"]}})
      |> put_in(["screens", "home", "children"], [
        %{"type" => "Text", "content" => "External fork"},
        %{"type" => "Text", "content" => "Hosts only number", "visible_roles" => ["owner"]},
        %{
          "type" => "Text",
          "content" => "Secret host control",
          "visible_when" => "$context.is_host"
        }
      ])

    {:ok, draft} =
      edit(
        a,
        draft,
        [%{"op" => "replace_surface", "surface" => "external", "document" => tree}],
        "fork"
      )

    for {mode, address} <- [{"new", nil}, {"going", "42 Example St"}] do
      {:ok, preview} =
        AgentDrafts.browser_preview(
          %{"draft_id" => draft["draft_id"], "mode" => mode, "surface" => "internal"},
          a
        )

      assert preview["surface"] == "external"
      assert preview["read_only"] == true
      assert preview["context"]["event"]["location"]["address"] == address
      assert preview["rsvp"]["mine"]["status"] == if(mode == "going", do: "going")
      assert preview["document"] |> Jason.encode!() =~ "External fork"
      refute Jason.encode!(preview) =~ "Secret host control"
      refute Jason.encode!(preview) =~ "Hosts only number"
      refute Jason.encode!(preview) =~ "private field"
      refute Map.has_key?(preview["document"], "actions")
      assert preview["preview_url"] =~ Application.fetch_env!(:autogenesis, :urls)[:frontend]
      assert URI.parse(preview["preview_url"]).host != nil
      assert URI.decode_query(URI.parse(preview["preview_url"]).query)["mode"] == mode

      assert {:ok, compact} =
               AgentDrafts.call(
                 "preview_draft",
                 %{"draft_id" => draft["draft_id"], "mode" => mode},
                 a
               )

      assert compact["preview_url"] == preview["preview_url"]
      refute Map.has_key?(compact, "document")
    end

    assert {:error, :not_found, _} =
             AgentDrafts.browser_preview(%{"draft_id" => draft["draft_id"]}, account())
  end

  test "retiring access to stored guest rows requires current impact IDs and preserves the rows",
       %{actor: a} do
    {:ok, d} = create(a)
    {:ok, view} = get(d, a)

    doc =
      view["document"]
      |> put_in(["state", "respondents"], [])
      |> put_in(["actions", "respond"], %{
        "type" => "array_push",
        "open_to" => "everyone",
        "target" => "respondents",
        "value_source" => %{"id" => "$generate_id", "name" => "$context.caller_name"}
      })
      |> update_in(["screens", "home", "children"], fn children ->
        children ++
          [
            %{"type" => "Button", "label" => "Add my name", "action_id" => "respond"},
            %{
              "type" => "Text",
              "content" => "Responses received",
              "visible_when" => "$state.respondents"
            }
          ]
      end)

    {:ok, orig} = edit(a, d, [%{"op" => "replace_surface", "document" => doc}], "rows")
    {:ok, p} = publish(orig, a)
    id = p["event_id"]
    guest = %{"respondents" => [%{"name" => "Private test guest"}]}
    Store.put_quiet(id, "app_state", guest)
    {:ok, reopened} = create(a, %{"event_id" => id, "idempotency_key" => "reopen"})

    {:ok, edited} =
      edit(
        a,
        reopened,
        [
          %{
            "op" => "replace_surface",
            "document" => view["document"]
          }
        ],
        "remove"
      )

    {:ok, report} = AgentDrafts.call("validate_draft", %{"draft_id" => edited["draft_id"]}, a)
    assert [%{"source" => "respondents", "records" => 1, "id" => impact_id}] = report["impacts"]
    refute Jason.encode!(report) =~ "Private test guest"
    assert {:error, :data_review_required, _} = publish(edited, a, "retire")

    assert {:ok, _} =
             AgentDrafts.call(
               "publish_draft",
               %{
                 "draft_id" => edited["draft_id"],
                 "base_revision" => edited["revision"],
                 "confirmed_impacts" => [impact_id],
                 "idempotency_key" => "confirmed"
               },
               a
             )

    assert Store.get_raw(id, "app_state") == guest
  end

  test "a newly agent-published dated event runs standard notices and preserves later host choices",
       %{actor: a} do
    alias Autogenesis.Notifications.Delivery
    alias Autogenesis.Workers.LifecycleSweeper
    day = Date.utc_today() |> Date.add(7)

    {:ok, d} =
      create(a, %{
        "facts" => %{
          "lifecycle" => "dated",
          "lifecycle_param" => Date.to_iso8601(day),
          "rsvp_deadline" => Date.to_iso8601(Date.add(day, -1))
        }
      })

    {:ok, p} = publish(d, a)
    build = Sandbox.get_build!(p["event_id"])
    Sandbox.add_member(build, account().user_id, "invite")
    assert Autogenesis.Running.arc_on?(build.id)
    assert Enum.all?(Autogenesis.HostNews.kinds(), &Autogenesis.HostNews.on?(build.id, &1))
    assert LifecycleSweeper.upcoming(build, Date.utc_today(), 14) != []
    plan = Autogenesis.AgentEvents.Host.plan(build, a.user_id)
    assert Enum.any?(plan["timeline"], &(is_binary(&1["words"]) and &1["words"] != ""))
    count = fn -> Repo.aggregate(from(n in Delivery, where: n.build_id == ^build.id), :count) end
    baseline = count.()

    for delta <- [-7, -1, 0, 1], hour <- [9, 12, 17] do
      at = DateTime.new!(Date.add(day, delta), Time.new!(hour, 0, 0), "Etc/UTC")
      LifecycleSweeper.sweep_dated([build], at)
      LifecycleSweeper.sweep_rsvp([build], at)
    end

    assert count.() > baseline
    assert {:ok, _} = Autogenesis.Running.set_enabled(build, "arc", false, a.user_id)
    {:ok, opened} = create(a, %{"event_id" => build.id, "idempotency_key" => "reopen"})
    {:ok, _} = publish(opened, a, "keep-owner-jobs")
    refute Autogenesis.Running.arc_on?(build.id)
  end

  test "a literal replacement can change authored styling while retaining the block's ID" do
    base = AgentDrafts.Compiler.blank("Custom page")
    path = ["screens", "home", "children", Access.at(0)]
    before = update_in(base, path, &Map.put(&1, "hidden", true))
    replacement = update_in(before, path, &Map.delete(&1, "hidden"))

    assert {:ok, updated} =
             AgentDrafts.Compiler.edit(before, %{
               "op" => "replace_surface",
               "document" => replacement
             })

    assert get_in(before, path)["nid"] == get_in(updated, path)["nid"]
    refute Map.has_key?(get_in(updated, path), "hidden")
  end

  test "the external canvas also enforces the native base policy on legacy fork seeds", %{
    actor: a
  } do
    ext = %{
      "state" => %{"note" => "for hosts"},
      "ui" => %{"type" => "Text", "content" => "$state.note"}
    }

    tree =
      Map.merge(ext, %{
        "scopes" => %{"note" => %{"read_roles" => ["host"]}},
        "audiences" => %{"external" => ext}
      })

    preview =
      Autogenesis.AgentDrafts.Preview.render(
        tree,
        %Build{owner_id: a.user_id, title: "test"},
        %{},
        a,
        "going",
        "external"
      )

    refute Map.has_key?(preview["state"], "note")
    refute Jason.encode!(preview) =~ "for hosts"
  end

  test "Showcase Day shows actual event-day talk times on first host and guest preview and published load",
       %{actor: a} do
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    date = Date.add(Date.utc_today(), 42) |> Date.to_iso8601()
    {:ok, draft} = create(a, %{"template_slug" => "showcase-day", "facts" => %{"date" => date}})
    {:ok, author} = get(draft, a)
    assert Enum.at(author["document"]["state"]["slots"], 0)["at"] == "$event_date@13:00"

    times =
      for clock <- ~w(13:00 13:30 14:00 14:30 15:00 15:30), do: date <> "T" <> clock <> ":00"

    for mode <- ~w(host new going) do
      {:ok, preview} =
        AgentDrafts.browser_preview(%{"draft_id" => draft["draft_id"], "mode" => mode}, a)

      assert Enum.map(preview["state"]["slots"], & &1["at"]) == times
      assert Enum.map(preview["state"]["order"], & &1["at"]) == times
      assert Enum.map(preview["state"]["order_board"], & &1["at"]) == times
    end

    {:ok, published} = publish(draft, a)
    build = Sandbox.get_build!(published["event_id"])
    actor = Map.merge(a, %{grant_id: a.user_id, scopes: ["events:read"]})

    assert {:ok, %{"rows" => agenda}} =
             Autogenesis.AgentEvents.call(
               "get_event",
               %{"event_id" => build.id, "section" => "agenda"},
               actor
             )

    assert Enum.map(agenda, & &1["at"]) == times
    mounted = Autogenesis.Builds.load_state(build, a.user_id)
    assert Enum.map(mounted.state["slots"], & &1["at"]) == times
    assert Enum.map(mounted.state["order_board"], & &1["at"]) == times
  end
end
