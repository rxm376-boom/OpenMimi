defmodule Autogenesis.SavedLooksTest do
  @moduledoc """
  SAVED LOOKS (Sep 17 2026, owner): a host's named looks, and the one marked
  "Use on new events". The context's rules – sanitized, COMPLETE so applying
  replaces the look, one default per host, your own looks only – and every
  creation door starting a new event in the default, each with its mirror
  (the same door with no default leaves the event alone).
  """
  use ExUnit.Case

  import Ecto.Query
  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Accounts, Builds, DeclaredTheme, Repo, Sandbox, SavedLooks, Vibes}
  alias Autogenesis.SavedLooks.SavedLook

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  @brand %{"accent" => "#13579B", "font" => "elegant", "mode" => "dark"}

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user do
    {:ok, u} = Accounts.register_user(%{email: "looks-#{unique()}@example.com"})
    u
  end

  defp join(user) do
    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(AutogenesisWeb.UserChannel, "user:#{user.id}", %{})

    socket
  end

  defp funnel(event, build_id) do
    Repo.all(
      from f in "funnel_events",
        where: f.event == ^event and f.build_id == ^build_id,
        select: f.props
    )
  end

  defp page_theme(build_id),
    do: Sandbox.get_build!(build_id).raw_code |> Jason.decode!() |> Map.get("theme")

  describe "saving" do
    test "the theme is sanitized, then every missing key is filled" do
      u = user()

      {:ok, look} =
        SavedLooks.save(
          u.id,
          "  Brand  ",
          Map.merge(@brand, %{"font" => "<script>x", "accent2" => "not a colour", "junk" => "x"})
        )

      preset = Vibes.expand(Vibes.default_id())

      assert look.name == "Brand"
      # A bad font snaps to the validator's own default; a bad hex is dropped
      # and then filled from the default preset like any other missing key.
      #
      # THE FIXTURE CHANGED WITH THE RULE (Sep 20 2026). It used to be
      # "comic-sans", which was junk when `font` was a closed set of ten and is
      # a perfectly plausible family name now that it is open — so it passes
      # through, and the test would have been asserting the OLD contract. This
      # value cannot be a family under any reading, which is the point.
      assert look.theme["font"] == "geometric"
      assert look.theme["accent"] == "#13579B"
      assert look.theme["mode"] == "dark"
      assert look.theme["accent2"] == preset["accent2"]
      refute Map.has_key?(look.theme, "junk")

      for key <- ~w(density radius surface style), do: assert(look.theme[key] == preset[key], key)

      assert look.theme["background_image"] == ""
      assert look.theme["background_treatment"] == "vivid"
      assert look.theme["motion"] == "on"
      for key <- ~w(background_source background_strength background_blur), do: assert(look.theme[key] == "", key)

      assert Enum.sort(Map.keys(look.theme)) ==
               Enum.sort(
                 # heading_font / body_font "" – a look with none clears the event's (E).
                 # The background's source and sliders "" – back to the ground's own
                 # (COVER-PLAN §2).
                ~w(accent accent2 mode font heading_font body_font density radius surface style background_image background_treatment motion
                   background_source background_strength background_blur cover_tint cover_motion)
               )
    end

    test "a token the host set is never overwritten by a fill" do
      u = user()

      {:ok, look} =
        SavedLooks.save(u.id, "Photo", %{
          "background_image" => "https://example.com/a.jpg",
          "motion" => "off",
          "background_treatment" => "none"
        })

      assert look.theme["background_image"] == "https://example.com/a.jpg"
      assert look.theme["motion"] == "off"
      assert look.theme["background_treatment"] == "none"
    end

    test "a blank name is \"My look\", a long one is cut to 40, and nothing valid is refused" do
      u = user()
      assert {:ok, %{name: "My look"}} = SavedLooks.save(u.id, "   ", @brand)
      assert {:ok, %{name: "My look"}} = SavedLooks.save(u.id, nil, @brand)
      {:ok, long} = SavedLooks.save(u.id, String.duplicate("a", 60), @brand)
      assert String.length(long.name) == 40

      assert {:error, :invalid} =
               SavedLooks.save(u.id, "Nothing", %{"junk" => "x", "accent" => "red"})

      assert {:error, :invalid} = SavedLooks.save(u.id, "Nothing", "not a map")
    end
  end

  describe "one default, your own looks" do
    test "setting a default clears the previous one; nil clears it" do
      u = user()
      {:ok, a} = SavedLooks.save(u.id, "A", @brand)
      {:ok, b} = SavedLooks.save(u.id, "B", @brand)

      {:ok, _} = SavedLooks.set_default(u.id, a.id)
      assert SavedLooks.default_for(u.id).id == a.id

      {:ok, looks} = SavedLooks.set_default(u.id, b.id)
      assert SavedLooks.default_for(u.id).id == b.id
      assert [%{id: first_id, is_default: true} | rest] = looks
      assert first_id == b.id
      assert Enum.all?(rest, &(&1.is_default == false))

      {:ok, _} = SavedLooks.set_default(u.id, nil)
      assert SavedLooks.default_for(u.id) == nil
    end

    test "the database itself refuses a second default" do
      u = user()
      {:ok, a} = SavedLooks.save(u.id, "A", @brand)
      {:ok, b} = SavedLooks.save(u.id, "B", @brand)
      {:ok, _} = SavedLooks.set_default(u.id, a.id)

      assert {:error, cs} = b |> SavedLook.changeset(%{is_default: true}) |> Repo.update()
      assert Keyword.has_key?(cs.errors, :user_id)
    end

    test "someone else's look cannot be read, renamed, deleted or made default" do
      me = user()
      them = user()
      {:ok, theirs} = SavedLooks.save(them.id, "Theirs", @brand)

      assert SavedLooks.get_owned(me.id, theirs.id) == nil
      assert {:error, :not_found} = SavedLooks.rename(me.id, theirs.id, "Mine now")
      assert {:error, :not_found} = SavedLooks.delete(me.id, theirs.id)
      assert {:error, :not_found} = SavedLooks.set_default(me.id, theirs.id)

      # And the mirror: the owner can.
      assert {:ok, %{name: "Renamed"}} = SavedLooks.rename(them.id, theirs.id, "Renamed")
      assert :ok = SavedLooks.delete(them.id, theirs.id)
    end

    test "names match ignoring case and spaces, and only your own" do
      me = user()
      them = user()
      {:ok, mine} = SavedLooks.save(me.id, "Brand Look", @brand)
      {:ok, _} = SavedLooks.save(them.id, "Brand Look", @brand)

      assert [%{id: id}] = SavedLooks.named(me.id, "  brand   LOOK ")
      assert id == mine.id
      assert SavedLooks.named(me.id, "Other") == []
    end

    test "deleting the account takes the looks with it" do
      u = user()
      {:ok, look} = SavedLooks.save(u.id, "Brand", @brand)
      {:ok, _} = SavedLooks.set_default(u.id, look.id)

      {:ok, _} = Accounts.delete_user_account(Accounts.get_user!(u.id))
      assert Repo.get(SavedLook, look.id) == nil
    end
  end

  describe "new events start in the default look" do
    test "the prompt door declares it before generation – and without a default declares nothing" do
      with_default = user()
      {:ok, look} = SavedLooks.save(with_default.id, "Brand", @brand)
      {:ok, _} = SavedLooks.set_default(with_default.id, look.id)

      %{build: b1} = Builds.create_from_prompt("a dinner", Accounts.get_user!(with_default.id))
      assert DeclaredTheme.get(b1.id) == look.theme
      assert [%{"door" => "prompt"}] = funnel("look_default_applied", b1.id)

      # Declared beats generated, token by token, when the page lands.
      generated =
        Jason.encode!(%{
          "theme" => %{"accent" => "#4F46E5", "font" => "geometric"},
          "screens" => %{}
        })

      assert (DeclaredTheme.apply_generated(b1.id, generated)
              |> Jason.decode!())["theme"]["accent"] == "#13579B"

      without = user()
      {:ok, _} = SavedLooks.save(without.id, "Not default", @brand)
      %{build: b2} = Builds.create_from_prompt("a dinner", Accounts.get_user!(without.id))
      assert DeclaredTheme.get(b2.id) == %{}
      assert funnel("look_default_applied", b2.id) == []
    end

    test "a retry keeps the declaration the first attempt made" do
      u = user()
      {:ok, look} = SavedLooks.save(u.id, "Brand", @brand)
      {:ok, _} = SavedLooks.set_default(u.id, look.id)

      %{build: b} = Builds.create_from_prompt("a dinner", Accounts.get_user!(u.id))
      {:ok, _} = Sandbox.update_build(Sandbox.get_build!(b.id), %{raw_code: "bad_code"})
      {:ok, _} = Builds.retry_generation(b.id, u.id)

      assert DeclaredTheme.get(b.id) == look.theme
    end

    test "a template clone wears it in its page – and without a default keeps the template's" do
      u = user()
      {:ok, look} = SavedLooks.save(u.id, "Brand", @brand)
      {:ok, _} = SavedLooks.set_default(u.id, look.id)

      ref = push(join(u), "clone_template_to_build", %{"slug" => "potluck"})
      assert_reply ref, :ok, %{"build" => %{} = summary}, 5_000
      id = summary[:id] || summary["id"]

      assert page_theme(id)["accent"] == "#13579B"
      assert page_theme(id)["font"] == "elegant"
      assert [%{"door" => "template"}] = funnel("look_default_applied", id)

      plain = user()
      ref = push(join(plain), "clone_template_to_build", %{"slug" => "potluck"})
      assert_reply ref, :ok, %{"build" => %{} = summary2}, 5_000
      id2 = summary2[:id] || summary2["id"]

      # The template's own vibe, not the look (and no declaration at all).
      refute page_theme(id2)["accent"] == "#13579B"
      refute page_theme(id2)["font"] == "elegant"
      assert DeclaredTheme.get(id2) == %{}
    end

    test "a past event wears it – and without a default does not" do
      day = Date.utc_today() |> Date.add(-3) |> Date.to_iso8601()
      params = %{"time_shape" => %{"lifecycle" => "dated", "param" => day}}

      u = user()
      {:ok, look} = SavedLooks.save(u.id, "Brand", @brand)
      {:ok, _} = SavedLooks.set_default(u.id, look.id)

      ref = push(join(u), "create_past_event", params)
      assert_reply ref, :ok, %{"build" => %{} = summary}, 5_000
      id = summary[:id] || summary["id"]
      assert DeclaredTheme.get(id) == look.theme
      assert page_theme(id)["accent"] == "#13579B"
      assert [%{"door" => "past_event"}] = funnel("look_default_applied", id)

      plain = user()
      ref = push(join(plain), "create_past_event", params)
      assert_reply ref, :ok, %{"build" => %{} = summary2}, 5_000
      assert DeclaredTheme.get(summary2[:id] || summary2["id"]) == %{}
    end
  end
end
