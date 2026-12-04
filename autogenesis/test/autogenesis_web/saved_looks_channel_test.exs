defmodule AutogenesisWeb.SavedLooksChannelTest do
  @moduledoc """
  SAVED LOOKS over the wire (Sep 17 2026, owner). The user channel keeps a
  host's looks (list, save, rename, delete, "Use on new events"); the build
  channel's `apply_look` puts one on an event – the owner's own look, on the
  owner's own event, staged into an open edit session or live otherwise; and
  Ask Mimi's `[[look: <name>]]` is the third door, owner only.
  """
  use ExUnit.Case

  import Ecto.Query
  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Repo, Sandbox, SavedLooks}
  alias Autogenesis.Builds.Draft
  alias AutogenesisWeb.BuildChannel
  alias AutogenesisWeb.BuildChannel.Editing

  @raw Jason.encode!(%{
         "initial_screen" => "home",
         "theme" => %{
           "accent" => "#4F46E5",
           "font" => "geometric",
           "mode" => "light",
           "background_image" => "https://example.com/old.jpg"
         },
         "screens" => %{"home" => %{"type" => "Page", "children" => []}},
         "state" => %{},
         "actions" => %{}
       })

  @brand %{"accent" => "#DC2626", "font" => "elegant", "mode" => "dark"}

  @host_kinds ~w(change details call_off back_on)
  @owner_kinds @host_kinds ++ ~w(cohost artwork custom_address again look)

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    owner = user("owner")
    cohost = user("cohost")

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "dinner",
        raw_code: @raw,
        owner_id: owner.id,
        title: "Dinner"
      })

    :ok = Sandbox.add_member(build, cohost.id, "invite")
    {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, true)

    %{owner: owner, cohost: cohost, build: Sandbox.get_build!(build.id)}
  end

  defp stamp, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user(tag) do
    {:ok, u} =
      Autogenesis.Accounts.register_user(%{email: "looks-ch-#{tag}-#{stamp()}@example.com"})

    u
  end

  defp user_socket(u) do
    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{u.id}", %{user_id: u.id})
      |> subscribe_and_join(AutogenesisWeb.UserChannel, "user:#{u.id}", %{})

    socket
  end

  defp build_socket(u, build) do
    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{u.id}", %{user_id: u.id})
      |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{})

    socket
  end

  defp funnel(event, user_id) do
    Repo.all(
      from f in "funnel_events",
        where: f.event == ^event and f.user_id == ^user_id,
        select: f.props
    )
  end

  defp page_theme(build_id),
    do: Sandbox.get_build!(build_id).raw_code |> Jason.decode!() |> Map.fetch!("theme")

  defp extract(text, build, owner?) do
    allowed = if owner?, do: @owner_kinds, else: @host_kinds

    Editing.extract_assistant_actions(text, allowed, %{
      build: build,
      owner?: owner?,
      today: Date.utc_today(),
      user_id: nil
    })
  end

  describe "the user channel" do
    test "save, list (default first, then newest), rename, delete", %{owner: owner} do
      socket = user_socket(owner)

      ref =
        push(socket, "save_look", %{
          "name" => "Brand",
          "theme" => @brand,
          "door" => "make_it_yours"
        })

      assert_reply ref, :ok, %{
        "look" => %{"id" => brand_id, "name" => "Brand", "default" => false, "theme" => theme}
      }

      assert theme["accent"] == "#DC2626"
      assert theme["background_image"] == ""

      ref = push(socket, "save_look", %{"theme" => %{"font" => "playful"}})
      assert_reply ref, :ok, %{"look" => %{"id" => plain_id, "name" => "My look"}}

      assert_reply push(socket, "list_looks", %{}), :ok, %{
        "looks" => [%{"id" => ^plain_id}, %{"id" => ^brand_id}]
      }

      ref = push(socket, "set_default_look", %{"id" => brand_id})

      assert_reply ref, :ok, %{
        "looks" => [
          %{"id" => ^brand_id, "default" => true},
          %{"id" => ^plain_id, "default" => false}
        ]
      }

      assert_reply push(socket, "list_looks", %{}), :ok, %{
        "looks" => [%{"id" => ^brand_id}, %{"id" => ^plain_id}]
      }

      assert_reply push(socket, "rename_look", %{"id" => plain_id, "name" => "Summer"}), :ok, %{
        "look" => %{"name" => "Summer"}
      }

      assert_reply push(socket, "rename_look", %{"id" => plain_id, "name" => "  "}), :error, %{
        code: "invalid"
      }

      assert_reply push(socket, "set_default_look", %{"id" => nil}), :ok, %{"looks" => looks}
      refute Enum.any?(looks, & &1["default"])

      assert_reply push(socket, "delete_look", %{"id" => plain_id}), :ok, %{"ok" => true}
      assert_reply push(socket, "list_looks", %{}), :ok, %{"looks" => [%{"id" => ^brand_id}]}

      assert [%{"door" => "make_it_yours", "theme_keys" => 3}] =
               funnel("look_saved", owner.id) |> Enum.filter(&(&1["door"] == "make_it_yours"))

      assert [_] = funnel("look_renamed", owner.id)
      assert [_] = funnel("look_deleted", owner.id)

      assert Enum.sort(Enum.map(funnel("look_default_set", owner.id), & &1["on"])) == [
               false,
               true
             ]
    end

    test "an invalid theme is refused with code invalid", %{owner: owner} do
      socket = user_socket(owner)

      assert_reply push(socket, "save_look", %{"name" => "X", "theme" => %{"accent" => "red"}}),
                   :error,
                   %{code: "invalid"}

      assert_reply push(socket, "save_look", %{"name" => "X"}), :error, %{code: "invalid"}
    end

    test "someone else's look is not_found on every write", %{owner: owner, cohost: other} do
      {:ok, theirs} = SavedLooks.save(owner.id, "Brand", @brand)
      socket = user_socket(other)

      assert_reply push(socket, "rename_look", %{"id" => theirs.id, "name" => "Mine"}), :error, %{
        code: "not_found"
      }

      assert_reply push(socket, "delete_look", %{"id" => theirs.id}), :error, %{code: "not_found"}

      assert_reply push(socket, "set_default_look", %{"id" => theirs.id}), :error, %{
        code: "not_found"
      }

      assert_reply push(socket, "list_looks", %{}), :ok, %{"looks" => []}
      assert Repo.get(SavedLooks.SavedLook, theirs.id).name == "Brand"
    end
  end

  describe "apply_look" do
    # UX-AUDIT-11 (owner, Sep 24 2026): NOTHING ON THE PAGE IS LIVE UNTIL
    # SAVED. The Make it yours dock is an edit session – the look shows there
    # at once and Keep saves it.
    test "the dock: it waits in the draft, the page wears the whole look once kept", %{
      owner: owner,
      build: build
    } do
      {:ok, look} = SavedLooks.save(owner.id, "Brand", @brand)
      socket = build_socket(owner, build)

      ref = push(socket, "apply_look", %{"look_id" => look.id, "door" => "make_it_yours"})
      assert_reply ref, :ok, %{"theme" => theme, "staged" => true}
      assert theme["accent"] == "#DC2626"
      assert page_theme(build.id)["accent"] == "#4F46E5", "went live before Keep"

      assert_reply push(socket, "publish_draft", %{}), :ok, %{published: true}
      assert page_theme(build.id)["accent"] == "#DC2626"
      assert page_theme(build.id)["font"] == "elegant"
      assert page_theme(build.id)["background_image"] == ""
      assert [%{"door" => "make_it_yours", "staged" => true}] = funnel("look_applied", owner.id)
    end

    test "a card on the desk: it waits, the host's screen stays live, and the desk names it", %{
      owner: owner,
      build: build
    } do
      {:ok, look} = SavedLooks.save(owner.id, "Brand", @brand)
      socket = build_socket(owner, build)

      ref = push(socket, "apply_look", %{"look_id" => look.id, "door" => "ask_mimi"})
      assert_reply ref, :ok, %{"staged" => true, "waiting" => true} = reply
      refute Map.has_key?(reply, "theme")
      refute_push "draft_updated", _, 300

      assert page_theme(build.id)["accent"] == "#4F46E5"
      assert Draft.waiting(Draft.get(build.id)) == ["A saved look"]
    end

    test "staged: an open edit session gets it in the draft, and the live page is untouched", %{
      owner: owner,
      build: build
    } do
      {:ok, look} = SavedLooks.save(owner.id, "Brand", @brand)
      socket = build_socket(owner, build)
      Draft.start(build.id)

      ref = push(socket, "apply_look", %{"look_id" => look.id, "door" => "edit_mode"})
      assert_reply ref, :ok, %{"theme" => theme, "staged" => true}
      assert theme["accent"] == "#DC2626"

      draft_theme =
        Draft.get(build.id) |> Draft.ast_json() |> Jason.decode!() |> Map.fetch!("theme")

      assert draft_theme["accent"] == "#DC2626"
      assert draft_theme["background_image"] == ""

      # The mirror: the page everyone sees still wears the old look.
      assert page_theme(build.id)["accent"] == "#4F46E5"
      assert page_theme(build.id)["background_image"] == "https://example.com/old.jpg"

      assert_push "draft_updated", _
      assert [%{"door" => "edit_mode", "staged" => true}] = funnel("look_applied", owner.id)
    end

    test "draft_theme still stages through the shared write", %{owner: owner, build: build} do
      socket = build_socket(owner, build)

      assert_reply push(socket, "draft_theme", %{"theme" => %{"accent" => "#16A34A"}}), :ok, %{
        ast: %{"theme" => %{"accent" => "#16A34A", "font" => "geometric"}}
      }

      assert page_theme(build.id)["accent"] == "#4F46E5"
    end

    test "a co-host wears one of their OWN looks (UX-AUDIT-12); nobody wears a look that is not theirs", %{
      owner: owner,
      cohost: cohost,
      build: build
    } do
      {:ok, look} = SavedLooks.save(cohost.id, "Theirs", @brand)

      # Owner, Sep 26 2026: co-hosts are trusted with the page, its look too.
      # Like any page change it waits for Save.
      ref =
        push(build_socket(cohost, build), "apply_look", %{
          "look_id" => look.id,
          "door" => "ask_mimi"
        })

      assert_reply ref, :ok, %{"staged" => true}
      assert page_theme(build.id)["accent"] == "#4F46E5"

      # The owner cannot use a look that is not theirs either.
      ref =
        push(build_socket(owner, build), "apply_look", %{
          "look_id" => look.id,
          "door" => "make_it_yours"
        })

      assert_reply ref, :error, %{code: "not_found"}
      assert page_theme(build.id)["accent"] == "#4F46E5"
    end

    test "the Ask Mimi door records the card applied", %{owner: owner, build: build} do
      {:ok, look} = SavedLooks.save(owner.id, "Brand", @brand)

      assert_reply push(build_socket(owner, build), "apply_look", %{
                     "look_id" => look.id,
                     "door" => "ask_mimi"
                   }),
                   :ok,
                   _

      applied =
        Repo.all(
          from f in "funnel_events",
            where: f.event == "host_card_applied" and f.build_id == ^build.id,
            select: f.props
        )

      assert Enum.any?(applied, &(&1["kind"] == "look"))
    end
  end

  describe "Ask Mimi [[look:]]" do
    test "a saved look's name becomes one card, matched ignoring case", %{
      owner: owner,
      build: build
    } do
      {:ok, look} = SavedLooks.save(owner.id, "Brand", @brand)

      {clean, [card]} = extract("Sure.\n[[look: brand]]", build, true)
      assert clean == "Sure."

      assert card == %{
               "kind" => "look",
               "look_id" => look.id,
               "name" => "Brand",
               "confirm" => %{
                 "title" => "Use your look?",
                 "body" => "“Brand” – colours, font and style. The artwork follows.",
                 "ok" => "Use it"
               }
             }

      refute inspect(card) =~ "—"

      offered =
        Repo.all(
          from f in "funnel_events",
            where: f.event == "host_card_offered" and f.build_id == ^build.id,
            select: f.props
        )

      assert Enum.any?(offered, &(&1["kind"] == "look" and &1["door"] == "ask_mimi"))
    end

    test "an unknown name is said, never a card", %{owner: owner, build: build} do
      {:ok, _} = SavedLooks.save(owner.id, "Brand", @brand)
      {clean, actions} = extract("Sure.\n[[look: Summer]]", build, true)

      assert actions == []

      assert clean =~
               "You haven't saved a look called that – save one from A look or the style sheet."
    end

    test "two looks with that name ask which", %{owner: owner, build: build} do
      {:ok, _} = SavedLooks.save(owner.id, "Brand", @brand)
      {:ok, _} = SavedLooks.save(owner.id, "brand", @brand)
      {clean, actions} = extract("[[look: Brand]]", build, true)

      assert actions == []
      assert clean =~ "which one"
    end

    test "a co-host's marker reads THEIR saved looks, not the owner's (UX-AUDIT-12)", %{owner: owner, cohost: cohost, build: build} do
      {:ok, _} = SavedLooks.save(owner.id, "Brand", @brand)
      ctx = %{build: build, owner?: false, today: Date.utc_today(), user_id: cohost.id}

      {clean, actions} = Editing.extract_assistant_actions("Okay.\n[[look: Brand]]", @owner_kinds, ctx)
      assert actions == []
      assert clean =~ "You haven't saved a look called that"

      {:ok, theirs} = SavedLooks.save(cohost.id, "Brand", @brand)
      assert {_, [%{"kind" => "look", "look_id" => id}]} = Editing.extract_assistant_actions("[[look: brand]]", @owner_kinds, ctx)
      assert id == theirs.id
    end

    test "the doctrine names the owner's looks, and says nothing without any" do
      doc = Autogenesis.RuntimeLLM.look_marker_doc(["Brand", "Summer"])
      assert doc =~ "\"Brand\", \"Summer\""
      assert doc =~ "[[look: Brand]]"
      refute doc =~ "—"
      assert Autogenesis.RuntimeLLM.look_marker_doc([]) == nil
    end
  end
end
