defmodule AutogenesisWeb.PeopleListNamesTest do
  @moduledoc """
  WHO SEES THE NAMES ON A PEOPLE LIST (Sep 16 2026) — a page's own lists of
  people who took part (a door list, who's bringing what, an availability
  grid's marks) and a DatePoll's voters, at the level the host sets on the
  block: guest_list (the default) | hosts | everyone.

  Every viewer here is the one the channel really builds
  (`Writes.scope_viewer`, or a joined socket), and every egress is the real
  `Writes.project_for_socket` with the assigns the join sets — the same
  discipline as `privacy_egress_test`, for the same reason.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{ActionExecutor, GuestNames, Repo, Sandbox}
  alias AutogenesisWeb.BuildChannel
  alias AutogenesisWeb.BuildChannel.Writes

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "pl-#{stamp()}@example.com"})
    %{owner: owner}
  end

  defp stamp, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp page(children, extra \\ %{}) do
    Map.merge(
      %{
        "initial_screen" => "home",
        "screens" => %{"home" => %{"type" => "Page", "children" => children}},
        "state" => %{},
        "actions" => %{}
      },
      extra
    )
  end

  defp create(owner, ast) do
    {:ok, build} =
      Sandbox.create_build(%{prompt: "names", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Names"})

    build
  end

  defp guest_list(build, level) do
    {:ok, _} = Sandbox.set_event_details(build.id, %{"guest_list" => level})
    build
  end

  # The egress every state push takes, with the socket assigns the join sets.
  defp egress(state, build, member_id) do
    build = Sandbox.get_build!(build.id)
    ast = Jason.decode!(build.raw_code)

    socket = %Phoenix.Socket{
      assigns: %{
        scope_viewer: Writes.scope_viewer(member_id, build),
        scope_config: Writes.scopes_for(build),
        guest_names: GuestNames.egress(ast)
      }
    }

    Writes.project_for_socket(state, socket)
  end

  defp names(rows), do: Enum.map(rows, &Map.get(&1, "name"))

  # ── a potluck: who's bringing what, the name stamped by the write ────────

  defp potluck(list_extra \\ %{}, extra_children \\ []) do
    page(
      [Map.merge(%{"type" => "List", "data_source" => "$state.dishes", "template" => %{"type" => "Text", "content" => "$item.dish"}}, list_extra)] ++
        extra_children,
      %{
        "actions" => %{
          "bring" => %{
            "type" => "collection_insert",
            "collection" => "dishes",
            "value_source" => %{"dish" => "$local.dish", "name" => "$context.caller_name", "user_id" => "$context.caller_id"}
          }
        }
      }
    )
  end

  defp dishes do
    [
      %{"id" => "d1", "dish" => "Lasagne", "name" => "Ann", "user_id" => "g-ann", "created_by" => "g-ann"},
      %{"id" => "d2", "dish" => "Salad", "name" => "Bo", "user_id" => "g-bo", "created_by" => "g-bo"}
    ]
  end

  describe "which fields name a person" do
    test "a stamped caller name is a name, a stamped caller id an id, created_by always an id" do
      assert GuestNames.people_fields(potluck()) == %{"dishes" => %{names: ["name"], ids: ["created_by", "user_id"]}}
    end

    test "a name inside a template string is the whole field" do
      ast =
        page([], %{
          "actions" => %{
            "log" => %{"type" => "array_push", "target" => "$state.feed", "value_source" => %{"line" => "$context.caller_name is bringing $local.dish"}}
          }
        })

      assert %{"feed" => %{names: ["line"]}} = GuestNames.people_fields(ast)
    end

    test "negative control: a TYPED name is invisible until it is declared", %{owner: _} do
      typed =
        page([], %{
          "actions" => %{
            "sign" => %{"type" => "collection_insert", "collection" => "signups", "value_source" => %{"name" => "$local.who"}}
          },
          "schemas" => %{"signups" => %{"fields" => %{"name" => "text"}}}
        })

      assert GuestNames.people_fields(typed) == %{}

      declared = put_in(typed, ["schemas", "signups", "names"], ["name"])
      assert GuestNames.people_fields(declared) == %{"signups" => %{names: ["name"], ids: ["created_by"]}}
    end

    test "an input prefilled from caller_name makes the local it binds the caller's name" do
      ast =
        page([%{"type" => "ContactCapture", "fields" => [%{"bind" => "$local.door_name", "from" => "caller_name"}]}], %{
          "actions" => %{
            "join" => %{"type" => "collection_insert", "collection" => "door", "value_source" => %{"name" => "$local.door_name", "note" => "$local.note"}}
          }
        })

      assert %{"door" => %{names: ["name"]}} = GuestNames.people_fields(ast)
    end

    test "a match on the caller selects a row and names nobody; ids alone are not a people list" do
      ast =
        page([], %{
          "actions" => %{
            "vote" => %{
              "type" => "array_upsert",
              "target" => "votes",
              "match" => %{"voter" => "$context.caller_id"},
              "value_source" => %{"pick" => "$action_payload.pick", "voter" => "$context.caller_id"}
            }
          }
        })

      assert GuestNames.people_fields(ast) == %{}
    end

    test "Q&A, sticker and date-poll collections keep their own kinds" do
      ast =
        page([%{"type" => "QABox", "collection" => "questions"}], %{
          "actions" => %{"x" => %{"type" => "collection_insert", "collection" => "questions", "value_source" => %{"name" => "$context.caller_name"}}}
        })

      assert GuestNames.people_fields(ast) == %{}
      assert GuestNames.egress(ast)["questions"] == {:qa, "hosts"}
    end
  end

  describe "the default follows the event's guest list" do
    test "hosts-only list: a guest keeps their own row and the count, loses everyone else's name", %{owner: owner} do
      build = owner |> create(potluck()) |> guest_list("hosts")
      [ann, bo] = egress(%{"dishes" => dishes()}, build, "g-ann")["dishes"]

      assert ann["name"] == "Ann"
      assert ann["user_id"] == "g-ann"
      assert ann["mine"] == true

      refute Map.has_key?(bo, "name")
      assert bo["dish"] == "Salad"
      assert String.starts_with?(bo["user_id"], "anon-")
      assert String.starts_with?(bo["created_by"], "anon-")
      assert bo["mine"] == false
    end

    test "an open list shows every guest the names, untouched", %{owner: owner} do
      build = create(owner, potluck())
      assert egress(%{"dishes" => dishes()}, build, "g-cy")["dishes"] == dishes()
    end

    test "the host always sees everything", %{owner: owner} do
      build = owner |> create(potluck(%{"identity" => "hosts"})) |> guest_list("hosts")
      assert egress(%{"dishes" => dishes()}, build, owner.id)["dishes"] == dishes()
    end

    test "negative control: the page's own list is not cut by the cut that came before", %{owner: owner} do
      build = owner |> create(potluck()) |> guest_list("hosts")
      ast = Jason.decode!(build.raw_code)
      viewer = Writes.scope_viewer("g-cy", Sandbox.get_build!(build.id))
      # map/1 is what the Q&A/sticker cut read; the page's people list is not in it.
      old = GuestNames.scrub_state(%{"dishes" => dishes()}, GuestNames.map(ast), viewer)
      assert names(old["dishes"]) == ["Ann", "Bo"]
    end
  end

  describe "the host's per-block override" do
    test "hosts on an open list hides the names from guests", %{owner: owner} do
      build = create(owner, potluck(%{"identity" => "hosts"}))
      assert names(egress(%{"dishes" => dishes()}, build, "g-cy")["dishes"]) == [nil, nil]
    end

    test "everyone on a hosts-only list shows them", %{owner: owner} do
      build = owner |> create(potluck(%{"identity" => "everyone"})) |> guest_list("hosts")
      assert names(egress(%{"dishes" => dishes()}, build, "g-cy")["dishes"]) == ["Ann", "Bo"]
    end

    test "two blocks on one list: the stricter declared level; a block that says nothing has no say" do
      board = %{"type" => "Leaderboard", "data_source" => "$state.dishes"}
      assert GuestNames.egress(potluck(%{"identity" => "everyone"}, [board]))["dishes"] |> elem(1) == "everyone"

      table = %{"type" => "Table", "data_source" => "$state.dishes", "columns" => [], "identity" => "hosts"}
      assert GuestNames.egress(potluck(%{"identity" => "everyone"}, [table]))["dishes"] |> elem(1) == "hosts"
    end
  end

  describe "the cut follows the rows" do
    setup %{owner: owner} do
      ast =
        potluck(%{"data_source" => "$state.dish_rows", "identity" => "hosts"})
        |> put_in(["actions", "load"], %{"type" => "collection_query", "collection" => "dishes", "target" => "dish_rows"})
        |> put_in(["actions", "load_tables"], %{
          "type" => "collection_query",
          "collection" => "tables",
          "target" => "tables",
          "joins" => [%{"collection" => "dishes", "foreign_key" => "table_id", "as" => "dishes", "type" => "has_many"}]
        })
        |> Map.put("derived_keys", %{"sorted_dishes" => %{"from" => "array_sort", "source" => "dish_rows", "by" => "dish"}})

      %{build: create(owner, ast), ast: ast}
    end

    test "a renamed query target, its derived copy and a join embed are all cut", %{build: build} do
      state = %{
        "dish_rows" => dishes(),
        "sorted_dishes" => dishes(),
        "tables" => [%{"id" => "t1", "label" => "Top table", "dishes" => dishes()}]
      }

      out = egress(state, build, "g-cy")

      for key <- ["dish_rows", "sorted_dishes"] do
        assert names(out[key]) == [nil, nil], "#{key} leaked a name"
      end

      assert names(hd(out["tables"])["dishes"]) == [nil, nil]
      assert hd(out["tables"])["label"] == "Top table"
    end

    test "negative control: the level lands on the root the block reads through its target", %{ast: ast} do
      egress = GuestNames.egress(ast)
      assert {:people, "hosts", _} = egress["dish_rows"]
      assert {:people, "hosts", _} = egress["dishes"]
      assert {:people, "hosts", _} = egress["tables>dishes"]
    end
  end

  defp grid_page(extra \\ %{}) do
      page(
        [
          Map.merge(
            %{"type" => "AvailabilityGrid", "data_source" => "$state.marks", "days" => ["Mon", "Tue"], "mark_action" => "mark", "unmark_action" => "unmark"},
            extra
          )
        ],
        %{
          "state" => %{"marks" => []},
          "actions" => %{
            "mark" => %{
              "type" => "array_upsert",
              "target" => "marks",
              "match" => %{"slot" => "$action_payload.slot", "member" => "$context.caller_id"},
              "value_source" => %{"slot" => "$action_payload.slot", "name" => "$context.caller_name", "member" => "$context.caller_id"}
            },
            "unmark" => %{"type" => "array_remove", "target" => "marks", "match" => %{"slot" => "$action_payload.slot", "member" => "$context.caller_id"}}
          }
        }
      )
    end

  defp marks do
    [
      %{"id" => "m1", "slot" => "Mon", "name" => "Ann", "member" => "g-ann"},
      %{"id" => "m2", "slot" => "Tue", "name" => "Ann", "member" => "g-ann"},
      %{"id" => "m3", "slot" => "Mon", "name" => "Bo", "member" => "g-bo"}
    ]
  end

  @votes [
    %{"id" => "v1", "date" => "2026-10-01", "voter_key" => "g-ann:2026-10-01", "name" => "Ann", "created_by" => "g-ann"},
    %{"id" => "v2", "date" => "2026-10-02", "voter_key" => "g-bo:2026-10-02", "name" => "Bo", "created_by" => "g-bo"}
  ]

  defp poll(extra), do: page([Map.merge(%{"type" => "DatePoll", "collection" => "date_votes", "options" => "$state.days"}, extra)])

  # The value of one column in every data line of a CSV.
  defp column(csv, key) do
    [header | lines] = String.split(csv, "\r\n")
    case header |> String.split(",") |> Enum.find_index(&(&1 == key)) do
      # A column no exported row carries is not in the file at all.
      nil -> Enum.map(lines, fn _ -> "" end)
      idx -> Enum.map(lines, fn line -> line |> String.split(",") |> Enum.at(idx) end)
    end
  end

  describe "an availability grid" do
    test "hosts-only list: names go, the distinct people and the viewer's own marks stay", %{owner: owner} do
      build = owner |> create(grid_page()) |> guest_list("hosts")
      [m1, m2, m3] = egress(%{"marks" => marks()}, build, "g-bo")["marks"]

      assert names([m1, m2, m3]) == [nil, nil, "Bo"]
      # the shading keys on the member: one stand-in per person, stable across their marks
      assert m1["member"] == m2["member"]
      assert m1["member"] != "g-ann"
      assert m3["member"] == "g-bo"
      assert [m1, m2, m3] |> Enum.map(& &1["member"]) |> Enum.uniq() |> length() == 2
    end

    test "the grid's own name_field / member_field are the person fields", %{owner: owner} do
      ast = grid_page(%{"name_field" => "who", "member_field" => "who_id"}) |> Map.put("actions", %{})
      assert GuestNames.people_fields(ast) == %{"marks" => %{names: ["who"], ids: ["created_by", "who_id"]}}

      build = owner |> create(ast) |> guest_list("hosts")
      [row] = egress(%{"marks" => [%{"slot" => "Mon", "who" => "Ann", "who_id" => "g-ann"}]}, build, "g-cy")["marks"]
      refute Map.has_key?(row, "who")
    end

    test "everyone on the grid shows the names on a hosts-only list", %{owner: owner} do
      build = owner |> create(grid_page(%{"identity" => "everyone"})) |> guest_list("hosts")
      assert names(egress(%{"marks" => marks()}, build, "g-cy")["marks"]) == ["Ann", "Ann", "Bo"]
    end
  end

  describe "a date poll's own level" do
    test "hosts on an open guest list: a guest gets the dates, not the voters", %{owner: owner} do
      build = create(owner, poll(%{"identity" => "hosts"}))
      rows = egress(%{"date_votes" => @votes}, build, "g-cy")["date_votes"]
      assert Enum.map(rows, & &1["date"]) == ["2026-10-01", "2026-10-02"]
      assert names(rows) == [nil, nil]
    end

    test "everyone on a hosts-only guest list: a friends' poll shows who voted", %{owner: owner} do
      build = owner |> create(poll(%{"identity" => "everyone"})) |> guest_list("hosts")
      assert names(egress(%{"date_votes" => @votes}, build, "g-cy")["date_votes"]) == ["Ann", "Bo"]
    end

    test "negative control: with no identity the poll still follows the guest list", %{owner: owner} do
      build = owner |> create(poll(%{})) |> guest_list("hosts")
      assert names(egress(%{"date_votes" => @votes}, build, "g-cy")["date_votes"]) == [nil, nil]
    end
  end

  describe "the join and the CSV" do
    test "launch-party: a guest on a hosts-only list never receives the door list's names, the host does", %{owner: owner} do
      tpl = "priv/templates/launch-party.json" |> File.read!() |> Jason.decode!()
      assert tpl["ast"]["schemas"]["door_list"]["names"] == ["name"]

      rows = [
        %{"id" => "d1", "name" => "Ann", "email" => "ann@example.com", "created_by" => "g-ann"},
        %{"id" => "d2", "name" => "Bo", "email" => "bo@example.com", "created_by" => "g-bo"}
      ]

      # The page loads the door list from its collection on mount, as it does live.
      build = owner |> create(tpl["ast"]) |> guest_list("hosts")
      for row <- rows, do: :ok = Autogenesis.Collections.insert(build.id, "door_list", row)

      {:ok, gsock} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
      {:ok, reply, _} = subscribe_and_join(gsock, "build:#{build.id}", %{"share_token" => build.share_token})
      guest_rows = get_in(reply, [:state, "door_list"])
      assert length(guest_rows) == 2
      assert names(guest_rows) == [nil, nil]
      # the guest is told, under the button, who will see their name
      assert reply["names_seen_by"]["actions"]["join_door_list"] == "hosts"
      assert reply["names_seen_by"]["lists"]["door_list"] == "hosts"

      {:ok, oreply, _} =
        AutogenesisWeb.UserSocket
        |> socket("user_socket:#{owner.id}", %{user_id: owner.id})
        |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{})

      assert names(get_in(oreply, [:state, "door_list"])) == ["Ann", "Bo"]
    end

    test "a whole-collection CSV carries what the viewer's screen does", %{owner: owner} do
      ast = potluck() |> put_in(["actions", "csv"], %{"type" => "export_data", "collection" => "dishes"})
      build = owner |> create(ast) |> guest_list("hosts")
      for row <- dishes(), do: :ok = Autogenesis.Collections.insert(build.id, "dishes", row)

      csv = fn caller, host? ->
        ctx = %{"build_id" => build.id, "ast" => ast, "caller_id" => caller, "is_owner" => host?, "roles" => []}
        {_state, effects} = ActionExecutor.execute(ast["actions"]["csv"], %{}, ctx)
        [{:export, _name, body}] = Enum.filter(effects, &match?({:export, _, _}, &1))
        body
      end

      guest = csv.("g-cy", false)
      assert guest |> column("dish") |> Enum.sort() == ["Lasagne", "Salad"]
      assert column(guest, "name") == ["", ""]
      assert guest |> String.split(["\r\n", ","]) |> Enum.filter(&(&1 in ["Ann", "Bo"])) == []
      refute guest |> String.split("\r\n") |> hd() |> String.split(",") |> Enum.member?("mine")

      host = csv.(owner.id, true)
      assert host |> column("name") |> Enum.sort() == ["Ann", "Bo"]
      refute host =~ "anon-"
    end

    test "answering the RSVP re-pushes the names when the list opens on an answer", %{owner: owner} do
      ast = potluck(%{}, [%{"type" => "Rsvp", "title" => "In?"}]) |> put_in(["state", "dishes"], dishes())
      build = create(owner, ast)
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(9) |> Date.to_iso8601())
      build = guest_list(build, "rsvp")

      {:ok, gsock} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
      {:ok, reply, gsock} = subscribe_and_join(gsock, "build:#{build.id}", %{"share_token" => build.share_token})
      assert names(get_in(reply, [:state, "dishes"])) == [nil, nil]

      ref = push(gsock, "set_participant", %{"name" => "Cy", "email" => "cy-#{stamp()}@example.com"})
      assert_reply ref, :ok, _
      ref = push(gsock, "rsvp_set", %{"status" => "going"})
      assert_reply ref, :ok, _, 2_000

      assert named_push?(2_000), "no state push carried the names after the answer"
    end
  end

  defp named_push?(timeout) do
    receive do
      %Phoenix.Socket.Message{event: "state_updated", payload: %{state: %{"dishes" => rows}}} ->
        if Enum.any?(rows, &(&1["name"] == "Ann")), do: true, else: named_push?(timeout)

      _other ->
        named_push?(timeout)
    after
      timeout -> false
    end
  end

  describe "contracts and telemetry" do
    test "the prompt, the validators, the style sheet and the cut read one set of levels" do
      enums = Autogenesis.ComponentReference.prop_enums()

      for type <- GuestNames.people_blocks() do
        assert enums[type]["identity"] == GuestNames.list_levels(), type
        assert "identity" in Autogenesis.ComponentReference.props(type), type
      end

      assert Autogenesis.ComponentReference.reference_block() =~ "identity(guest_list|hosts|everyone)"
      assert "guest_list" in GuestNames.style_levels()

      {:ok, staged} =
        Autogenesis.Builds.Draft.apply_node_op(potluck(), "set_style", ["screens", "home", "children", 0], "List", %{"identity" => "hosts"})

      assert get_in(staged, ["screens", "home", "children", Access.at(0), "identity"]) == "hosts"
    end

    test "a declared name the schema does not have is refused" do
      ast = page([], %{"schemas" => %{"signups" => %{"fields" => %{"name" => "text"}, "names" => ["nom"]}}})
      assert {:error, [msg]} = Autogenesis.CollectionShapeValidator.validate(ast)
      assert msg =~ "names lists 'nom'"

      assert :ok == Autogenesis.CollectionShapeValidator.validate(put_in(ast, ["schemas", "signups", "names"], ["name"]))
    end

    test "the report counts other people's cut rows once per list", %{owner: owner} do
      ast = potluck(%{"data_source" => "$state.dish_rows"}) |> put_in(["actions", "load"], %{"type" => "collection_query", "collection" => "dishes", "target" => "dish_rows"})
      build = owner |> create(ast) |> guest_list("hosts")
      viewer = Writes.scope_viewer("g-ann", Sandbox.get_build!(build.id))

      report = GuestNames.redaction_report(%{"dishes" => dishes(), "dish_rows" => dishes()}, GuestNames.egress(ast), viewer)
      assert report.people_rows == 1
      assert report.people_lists == 1
      assert report.people_levels == ["guest_list"]

      host = Writes.scope_viewer(owner.id, Sandbox.get_build!(build.id))
      assert GuestNames.redaction_report(%{"dishes" => dishes()}, GuestNames.egress(ast), host).people_rows == 0
    end

    test "a host's change reads as from / to / the list the block shows" do
      before = potluck()
      {:ok, after_ast} = Autogenesis.Builds.Draft.apply_node_op(before, "set_style", ["screens", "home", "children", 0], "List", %{"identity" => "everyone"})

      assert GuestNames.identity_change(before, after_ast, ["screens", "home", "children", 0]) ==
               %{"component" => "List", "from" => "guest_list", "to" => "everyone", "collection" => "dishes"}
    end

    test "audiences: what the guest-list setting resolves to, and only lists that name people" do
      a = GuestNames.audiences(potluck(), "rsvp")
      assert a["guest_list"] == "answered"
      assert a["lists"] == %{"dishes" => "answered"}
      assert a["actions"] == %{"bring" => "answered"}

      assert GuestNames.audiences(potluck(%{"identity" => "hosts"}), "open")["actions"] == %{"bring" => "hosts"}
      assert GuestNames.audiences(page([]), "open") == %{"guest_list" => "everyone", "lists" => %{}, "actions" => %{}}
    end
  end
end
