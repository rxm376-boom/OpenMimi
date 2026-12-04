defmodule Autogenesis.BrandAndSizingTest do
  @moduledoc """
  BRAND AND SIZE (owner, Sep 22 2026).

    * A host's BRAND – the logo, its dark-background version, the colours and
      whether new events start in them – is one sanitized map on the account,
      shown to every event as `$profile.owner.logo`, worn by new events, told
      to Mimi, and never reclaimed as an unused upload.
    * SIZES BOTH DOORS CAN SET: the style writer takes the new props, and for
      a name that means different things on different blocks it checks the
      BLOCK's own value set (a Spacer's size is a space step, a Text's is a
      type step).
    * The event's own PHOTO can be short, medium or tall – through the artwork
      door and through an Ask Mimi card – and the generated artwork keeps the
      heights it is composed at.

  Every rule is paired with its mirror: the shape that must be refused.
  """
  use ExUnit.Case

  import Ecto.Query
  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Accounts, Brand, Builds, DeclaredTheme, Motif, Repo, Sandbox, Uploads}
  alias Autogenesis.Builds.Draft
  alias AutogenesisWeb.BuildChannel

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user do
    {:ok, u} = Accounts.register_user(%{email: "brand-#{unique()}@example.com"})
    u
  end

  defp upload(user_id, name \\ "logo.png"),
    do: "https://mimi.example.com/files/prompt-uploads/#{user_id}/#{Ecto.UUID.generate()}-#{name}"

  defp funnel(event, build_id) do
    Repo.all(
      from f in "funnel_events",
        where: f.event == ^event and f.build_id == ^build_id,
        select: f.props
    )
  end

  defp build_socket(user, build) do
    {:ok, _reply, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{})

    socket
  end

  @page ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","children":[]}}})

  defp event(owner, artwork \\ %{}) do
    {:ok, b} = Sandbox.create_build(%{prompt: "dinner", raw_code: @page, owner_id: owner.id, title: "Dinner"})

    if artwork != %{} do
      {:ok, _} = b |> Sandbox.Build.motif_changeset(artwork) |> Repo.update()
    end

    Sandbox.get_build!(b.id)
  end

  # ══ the brand map ═══════════════════════════════════════════════════════════

  describe "Brand.normalize/1" do
    test "keeps our own uploads, exact colours and the switch – and nothing else" do
      logo = upload(7)
      dark = upload(7, "logo-dark.png")

      assert Brand.normalize(%{
               "logo" => "  #{logo} ",
               "logo_dark" => dark,
               "colors" => ["#1e3a8a", "#F59E0B", "#1E3A8A", "#123456"],
               "new_events" => true,
               "tagline" => "not a brand key"
             }) == %{
               "logo" => logo,
               "logo_dark" => dark,
               "colors" => ["#1E3A8A", "#F59E0B"],
               "new_events" => true
             }
    end

    test "refuses an address that is not one of our uploads, and colours that are not #RRGGBB" do
      assert Brand.normalize(%{"logo" => "https://evil.example.com/logo.png"}) == %{}
      assert Brand.normalize(%{"logo" => "not a url"}) == %{}
      assert Brand.normalize(%{"colors" => ["red", "#12345", "#GGGGGG"]}) == %{}
    end

    test "the new-events switch means nothing without colours, and false is kept" do
      assert Brand.normalize(%{"new_events" => true}) == %{}
      assert Brand.normalize(%{"colors" => ["#123456"], "new_events" => false})["new_events"] == false
    end
  end

  describe "the account" do
    test "update_profile stores the sanitized brand and the profile payload carries it" do
      u = user()
      logo = upload(u.id)

      {:ok, updated} =
        Accounts.update_profile(u, %{"brand" => %{"logo" => logo, "colors" => ["#abcdef"], "junk" => 1}})

      assert updated.brand == %{"logo" => logo, "colors" => ["#ABCDEF"]}

      assert AutogenesisWeb.UserChannel.Helpers.serialize_profile(updated)["brand"] ==
               %{"logo" => logo, "colors" => ["#ABCDEF"]}

      # The whole map is replaced: leaving a key out removes it.
      {:ok, cleared} = Accounts.update_profile(updated, %{"brand" => %{"colors" => ["#ABCDEF"]}})
      assert cleared.brand == %{"colors" => ["#ABCDEF"]}
    end

    test "every event reads the owner's logo as $profile.owner.logo, empty when there is none" do
      u = user()
      assert %{"logo" => "", "logo_dark" => ""} = BuildChannel.Access.owner_primitives(u)

      logo = upload(u.id)
      {:ok, u} = Accounts.update_profile(u, %{"brand" => %{"logo" => logo}})
      assert %{"logo" => ^logo, "logo_dark" => ""} = BuildChannel.Access.owner_primitives(u)
    end

    test "the logo is public for an owner, and not a member facet" do
      assert Autogenesis.CapabilityPolicy.scope_for(nil, "logo", :owner) == :public
      # Mirror: never advertised as a $member read.
      refute "logo" in Autogenesis.Accounts.MemberProfile.readable_facets()
      refute "logo" in Autogenesis.CapabilityPolicy.facets_in_group(:identity)
    end

    test "an upload in a brand – or in a saved look's background – is live, never reclaimed" do
      u = user()
      logo = upload(u.id)
      {:ok, _} = Accounts.update_profile(u, %{"brand" => %{"logo" => logo}})
      assert Uploads.reference(Uploads.key_for_url(logo)) == :live

      photo = upload(u.id, "backdrop.jpg")
      {:ok, _} = Autogenesis.SavedLooks.save(u.id, "Beach", %{"background_image" => photo, "accent" => "#123456"})
      assert Uploads.reference(Uploads.key_for_url(photo)) == :live

      # Mirror: an upload nothing holds is not.
      assert Uploads.reference(Uploads.key_for_url(upload(u.id, "nobody.png"))) == :none
    end
  end

  describe "new events wear the brand colours" do
    test "with the switch on, a new event is declared in them – on top of any default look" do
      u = user()
      {:ok, _} = Accounts.update_profile(u, %{"brand" => %{"colors" => ["#112233", "#445566"], "new_events" => true}})

      %{build: b} = Builds.create_from_prompt("a dinner", Accounts.get_user!(u.id))
      assert %{"accent" => "#112233", "accent2" => "#445566"} = DeclaredTheme.get(b.id)
      assert [%{"door" => "prompt"}] = funnel("brand_colors_applied", b.id)
    end

    test "with the switch off, or no colours, nothing is declared" do
      u = user()
      {:ok, _} = Accounts.update_profile(u, %{"brand" => %{"colors" => ["#112233"], "new_events" => false}})
      %{build: b} = Builds.create_from_prompt("a dinner", Accounts.get_user!(u.id))
      assert DeclaredTheme.get(b.id) == %{}
      assert funnel("brand_colors_applied", b.id) == []
    end
  end

  describe "what Mimi is told" do
    test "the logo as a binding and the exact colours; nothing for a host with no brand" do
      u = user()
      assert Brand.prompt_note(u) == nil

      {:ok, u} =
        Accounts.update_profile(u, %{"brand" => %{"logo" => upload(u.id), "colors" => ["#112233", "#445566"]}})

      note = Brand.prompt_note(u)
      assert note =~ ~s("src":"$profile.owner.logo")
      assert note =~ "#112233"
      assert note =~ "#445566"
      # The binding, never the address: a changed logo must follow.
      refute note =~ "prompt-uploads"
    end
  end

  # ══ sizes, both doors ═══════════════════════════════════════════════════════

  defp page_with(node) do
    %{"screens" => %{"home" => %{"type" => "Page", "children" => [node]}}}
  end

  defp style(node, props) do
    {:ok, ast} = Draft.apply_node_op(page_with(node), "set_style", ["screens", "home", "children", 0], node["type"], props)
    get_in(ast, ["screens", "home", "children", Access.at(0)])
  end

  describe "the style writer" do
    test "a picture takes a size, a placement, a fit and corners" do
      img = %{"type" => "Image", "src" => "x"}

      assert %{"width" => "small", "align" => "center", "fit" => "contain", "radius" => "full"} =
               style(img, %{"width" => "small", "align" => "center", "fit" => "contain", "radius" => "full"})

      # Mirror: text alignment is not a picture's placement, "fill" stretches a
      # picture out of shape, and pixels are never a size.
      refute Map.has_key?(style(img, %{"align" => "left"}), "align")
      refute Map.has_key?(style(img, %{"fit" => "fill"}), "fit")
      refute Map.has_key?(style(img, %{"width" => "240px"}), "width")
    end

    test "a name that means different things takes the BLOCK's own values" do
      assert style(%{"type" => "Text", "content" => "hi"}, %{"align" => "right"})["align"] == "right"
      assert style(%{"type" => "Button", "label" => "Go"}, %{"align" => "end"})["align"] == "end"
      refute Map.has_key?(style(%{"type" => "Button", "label" => "Go"}, %{"align" => "right"}), "align")

      assert style(%{"type" => "Spacer"}, %{"size" => "loose"})["size"] == "loose"
      refute Map.has_key?(style(%{"type" => "Spacer"}, %{"size" => "xl"}), "size")
      assert style(%{"type" => "Text", "content" => "hi"}, %{"size" => "xl"})["size"] == "xl"
      refute Map.has_key?(style(%{"type" => "Text", "content" => "hi"}, %{"size" => "loose"}), "size")

      assert style(%{"type" => "Button", "label" => "Go"}, %{"variant" => "ghost"})["variant"] == "ghost"
      refute Map.has_key?(style(%{"type" => "Card", "children" => []}, %{"variant" => "primary"}), "variant")
    end

    test "weight, display, height, scrim and the room inside a banner" do
      text = style(%{"type" => "Text", "content" => "hi"}, %{"weight" => "bold"})
      assert text["weight"] == "bold"
      # Mirror: a weight the renderer does not have leaves the one it had.
      assert style(text, %{"weight" => "heavy"})["weight"] == "bold"

      assert style(%{"type" => "Heading", "content" => "Hi"}, %{"display" => true})["display"] == true
      refute Map.has_key?(style(%{"type" => "Heading", "content" => "Hi", "display" => true}, %{"display" => ""}), "display")

      assert style(%{"type" => "Map", "markers" => "$state.m"}, %{"height" => "400"})["height"] == 400
      refute Map.has_key?(style(%{"type" => "Map", "markers" => "$state.m"}, %{"height" => 5000}), "height")

      assert style(%{"type" => "HeroCard"}, %{"scrim" => "0.3"})["scrim"] == 0.3
      refute Map.has_key?(style(%{"type" => "HeroCard"}, %{"scrim" => 2}), "scrim")

      assert style(%{"type" => "Band", "children" => []}, %{"pad_y" => "loose"})["pad_y"] == "loose"
    end

    test "Mimi's edit lanes may set every new size prop" do
      for prop <- ~w(width fit radius weight display height scrim) do
        assert prop in Draft.style_props()
        assert prop in Autogenesis.StructuralEdit.style_props(), "the edit lane cannot set #{prop}"
      end

      # The lane listed pad_x / pad_y for months while the writer dropped them.
      assert "pad_y" in Draft.style_props()
      assert "pad_x" in Draft.style_props()
    end
  end

  describe "the catalog" do
    test "a picture's closed values are declared, so repair drops the ones the renderer never knew" do
      assert %{"radius" => radius, "width" => _, "fit" => _} = Autogenesis.ComponentReference.prop_enums()["Image"]
      refute "card" in radius

      repaired = Autogenesis.PropEnumRepair.repair(page_with(%{"type" => "Image", "src" => "x", "radius" => "card"}))
      refute Map.has_key?(get_in(repaired, ["screens", "home", "children", Access.at(0)]), "radius")
    end
  end

  describe "the logo block" do
    test "it binds to the owner's profile, sized as a logo, and is in the palette" do
      assert Enum.any?(Autogenesis.InsertTemplates.palette(), &(&1["id"] == "logo"))

      {:ok, node, _seeds, _extras} = Autogenesis.InsertTemplates.materialize_fragment("logo", page_with(%{"type" => "Text"}))

      assert %{
               "type" => "Image",
               "src" => "$profile.owner.logo",
               "src_dark" => "$profile.owner.logo_dark",
               "fit" => "contain",
               "width" => "small",
               "align" => "center"
             } = node
    end
  end

  # ══ the photo's height ══════════════════════════════════════════════════════

  describe "cover height" do
    test "the photo is drawn at the chosen step; the artwork keeps its own" do
      u = user()
      b = event(u, %{cover_image: upload(u.id, "cover.jpg"), motif_variant: "photo"})

      # Unchosen is AUTO (Sep 28 2026); with no shape read yet it draws the 2:1 it always did.
      assert %{"hero_height" => 300, "cover_height" => "auto", "cover_aspect" => 2.0} = Motif.artwork(b)
      assert %{"hero_height" => 420} = Motif.artwork(%{b | cover_height: "tall"})
      assert %{"hero_height" => 200} = Motif.artwork(%{b | cover_height: "short"})

      # Mirror: a quiet band stays the height it is composed at.
      assert %{"hero_height" => 132} = Motif.artwork(%{b | motif_variant: "ground", cover_height: "tall"})
    end

    test "a host sets it through the artwork door – a co-host too (UX-AUDIT-12); a made-up height is refused" do
      owner = user()
      cohost = user()
      b = event(owner, %{cover_image: upload(owner.id, "cover.jpg"), motif_variant: "photo"})
      :ok = Sandbox.add_member(b, cohost.id, "invite")
      {:ok, _} = Sandbox.set_cohost(b.id, cohost.id, true)

      socket = build_socket(owner, b)
      # A page change: it waits for Save (UX-AUDIT-11), then Save writes it.
      assert_reply push(socket, "set_cover_height", %{"height" => "tall"}), :ok, %{"build" => _, "waiting" => true}
      assert_reply push(socket, "draft_start", %{}), :ok, _
      assert_reply push(socket, "publish_draft", %{}), :ok, %{published: true}
      assert Sandbox.get_build!(b.id).cover_height == "tall"
      assert [%{"height" => "tall", "door" => "artwork"}] = funnel("cover_height_set", b.id)

      assert_reply push(socket, "set_cover_height", %{"height" => "huge"}), :error, _
      # Owner, Sep 26 2026: co-hosts are trusted with the page; it waits for
      # Save like the owner's.
      assert_reply push(build_socket(cohost, b), "set_cover_height", %{"height" => "short"}), :ok, %{"waiting" => true}
      assert Sandbox.get_build!(b.id).cover_height == "tall"
    end

    test "Ask Mimi offers it as a card for a photo, and says what it is for otherwise" do
      owner = user()
      photo = event(owner, %{cover_image: upload(owner.id, "cover.jpg"), motif_variant: "photo"})

      assert {:ok, %{"kind" => "artwork", "height" => "short"}} = Autogenesis.HostCard.card("artwork", "height=short", photo)
      # Unchosen is AUTO since Sep 28 2026 (the photo's own shape): asking for
      # it is no change, and asking for medium pins the old 2:1.
      assert :same = Autogenesis.HostCard.card("artwork", "height=auto", photo)
      assert {:ok, %{"height" => "medium"}} = Autogenesis.HostCard.card("artwork", "height=medium", photo)
      assert {:error, _} = Autogenesis.HostCard.card("artwork", "height=giant", photo)

      drawn = event(owner)
      assert {:error, words} = Autogenesis.HostCard.card("artwork", "height=tall", drawn)
      assert words =~ "photo"
    end
  end

  # ══ Ask Mimi's brand card ═══════════════════════════════════════════════════

  describe "the brand card" do
    test "colours the host names become a card; the same colours are :same" do
      owner = user()
      b = event(owner)

      assert {:ok, %{"kind" => "brand", "colors" => ["#1F2A5A", "#C9A227"], "confirm" => %{"lines" => [line]}}} =
               Autogenesis.HostCard.card("brand", "colors=#1f2a5a,#C9A227", b)

      assert line["to"] == "#1F2A5A · #C9A227"

      {:ok, _} = Accounts.update_profile(owner, %{"brand" => %{"colors" => ["#1F2A5A", "#C9A227"]}})
      assert :same = Autogenesis.HostCard.card("brand", "colors=#1F2A5A,#C9A227", b)
    end

    test "a logo must be the owner's own upload; nothing usable is said, not carded" do
      owner = user()
      b = event(owner)

      assert {:ok, %{"logo" => logo}} = Autogenesis.HostCard.card("brand", "logo=#{upload(owner.id)}", b)
      assert logo =~ "prompt-uploads/#{owner.id}/"

      # Mirrors: somebody else's upload, an address from anywhere, and no colour.
      assert {:error, words} = Autogenesis.HostCard.card("brand", "logo=#{upload(owner.id + 1)}", b)
      assert words =~ "Attach"
      assert {:error, _} = Autogenesis.HostCard.card("brand", "logo=https://evil.example.com/x.png", b)
      assert {:error, _} = Autogenesis.HostCard.card("brand", "colors=navy", b)
    end

    test "Mimi's marker reaches the owner as a card and never a co-host" do
      owner = user()
      b = event(owner)
      ctx = %{build: b, owner?: true, today: Date.utc_today(), user_id: owner.id}
      text = "Saved.\n[[brand: colors=#112233,#445566]]"

      {_clean, [card]} = BuildChannel.Editing.extract_assistant_actions(text, ["brand"], ctx)
      assert card["kind"] == "brand"

      assert {_, []} = BuildChannel.Editing.extract_assistant_actions(text, ["brand"], %{ctx | owner?: false})
    end

    test "set_brand merges into the brand; the first colours start new events; a co-host is refused" do
      owner = user()
      cohost = user()
      b = event(owner)
      :ok = Sandbox.add_member(b, cohost.id, "invite")
      {:ok, _} = Sandbox.set_cohost(b.id, cohost.id, true)
      logo = upload(owner.id)
      {:ok, _} = Accounts.update_profile(owner, %{"brand" => %{"logo" => logo}})

      socket = build_socket(owner, b)
      assert_reply push(socket, "set_brand", %{"colors" => ["#112233", "#445566"], "door" => "ask_mimi"}), :ok, %{"brand" => brand}
      # Merged: the logo it had stays.
      assert brand == %{"logo" => logo, "colors" => ["#112233", "#445566"], "new_events" => true}
      assert [%{"source" => "ask_mimi"}] = funnel("brand_colors_saved", b.id)
      assert Enum.any?(funnel("host_card_applied", b.id), &(&1["kind"] == "brand"))

      assert_reply push(socket, "set_brand", %{"logo" => upload(owner.id + 1), "door" => "ask_mimi"}), :error, _
      assert_reply push(build_socket(cohost, b), "set_brand", %{"colors" => ["#000000"], "door" => "ask_mimi"}), :error, %{"code" => "forbidden"}
      assert Brand.get(Accounts.get_user!(owner.id))["colors"] == ["#112233", "#445566"]
    end

    test "every card kind is a marker Mimi's text can carry" do
      # The marker pattern spells its kinds out by hand, a third copy of the
      # list beside HostCard's and the channel's. `brand` was missing from it
      # on the first pass – the card parsed from the tool, and the marker in
      # plain text was left sitting in the answer.
      ctx = %{build: nil, owner?: true, today: Date.utc_today(), user_id: nil}

      for kind <- Autogenesis.HostCard.card_kinds() do
        {clean, _} = BuildChannel.Editing.extract_assistant_actions("Ok. [[#{kind}: x]]", [], ctx)
        assert clean == "Ok.", "[[#{kind}:]] is not recognised as a marker"
      end
    end

    test "a picture on an ask counts only when it is the asker's own upload" do
      assert Brand.own_upload?(upload(7), 7)
      refute Brand.own_upload?(upload(8), 7)
      refute Brand.own_upload?("https://evil.example.com/files/prompt-uploads/7/x.png/../8", 7)
      refute Brand.own_upload?(nil, 7)
    end
  end

  describe "telemetry" do
    test "every event this pass sends is allowlisted, including the two that were being dropped" do
      for e <- ~w(brand_logo_saved brand_logo_removed brand_colors_saved brand_new_events_set
                  brand_colors_applied brand_colors_worn picture_colors_opened picture_colors_applied
                  logo_prompt_tapped photo_colour_offered photo_colour_applied block_size_set cover_height_set) do
        assert e in Autogenesis.Funnel.events(), "#{e} would be dropped"
      end
    end
  end
end
