defmodule Autogenesis.ScreeningBlurTest do
  @moduledoc """
  BLUR INSTEAD OF KEEPING OUT (owner, Sep 27 2026).

  A flagged picture the model says a blur fixes – and ONLY a house rule or a
  private detail – is blurred where the SAME answer says (its `regions`, one
  call – owner, Sep 27 2026), looked at again, and shared blurred; the
  original is kept, held, for the host. The host decides whether blur is on
  at all; with it off nothing changes.

  Stubs: the judge (`:screening_judge`), the fetch (`:screening_fetch`), the
  pixels (`:screening_blur`) and the files (`:screening_blur_store`, an
  Agent). The judge flags "LOGO" as a house rule a blur fixes (with boxes),
  "NUDE" as sexual (and asks for a blur it must not get), and passes anything
  carrying "BLURRED". Every table, hold and decision is real.
  """
  use ExUnit.Case, async: false

  alias Autogenesis.{HostCard, Manager, MemoryApprovals, Repo, Running, Sandbox, Screening, Uploads, Watchers}
  alias Autogenesis.Screening.{Blur, Check}

  import Ecto.Query

  defmodule Files do
    @moduledoc false
    use Agent
    def start_link(_), do: Agent.start_link(fn -> %{} end, name: __MODULE__)
    def seed(key, bytes), do: Agent.update(__MODULE__, &Map.put(&1, key, bytes))
    def get(key), do: Agent.get(__MODULE__, &Map.get(&1, key))
    def all, do: Agent.get(__MODULE__, & &1)

    def read(key) do
      case get(key) do
        nil -> {:error, :missing}
        bytes -> {:ok, bytes}
      end
    end

    def put(key, bytes), do: seed(key, bytes)
    def drop_thumb(_key), do: :ok
  end

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    start_supervised!(Files)
    test = self()

    Application.put_env(:autogenesis, :screening_judge, fn system, content, tool ->
      text = Enum.map_join(List.wrap(content), " ", fn b -> b["text"] || (b["source"] && Base.decode64!(b["source"]["data"])) || "" end)
      props = tool.input_schema["properties"]
      offered = Map.has_key?(props, "fix") and Map.has_key?(props, "regions") and system =~ "ALLOWS A BLUR"
      send(test, {:judged, offered})
      boxes = Process.get(:boxes, [[100, 200, 300, 450]])
      usage = %{input_tokens: 1_000, output_tokens: 100}

      cond do
        text =~ "BLURRED" and text =~ "STILL" ->
          {:ok, %{"okay" => false, "category" => "house_rule", "description" => "Still a logo."}, usage}

        text =~ "BLURRED" ->
          {:ok, %{"okay" => true, "category" => "none", "description" => "", "alt" => "Friends on a boat, a shirt blurred"}, usage}

        text =~ "LOGO" ->
          {:ok,
           %{
             "okay" => false,
             "category" => "house_rule",
             "description" => "A brand logo on a shirt.",
             "fix" => if(offered, do: "blur", else: nil),
             "regions" => if(offered, do: boxes, else: nil)
           }, usage}

        text =~ "NUDE" ->
          {:ok, %{"okay" => false, "category" => "sexual", "description" => "Nudity.", "fix" => "blur", "regions" => [[0, 0, 500, 500]]}, usage}

        true ->
          {:ok, %{"okay" => true, "category" => "none", "description" => ""}, usage}
      end
    end)

    Application.put_env(:autogenesis, :screening_fetch, fn url, _kind ->
      key = Uploads.key_for_url(url) || url
      {:ok, %{bytes: Files.get(key) || "fine pixels", media_type: "image/jpeg"}}
    end)

    Application.put_env(:autogenesis, :screening_blur, fn bytes, boxes, ext ->
      send(test, {:blurred, boxes, ext})
      {:ok, "BLURRED " <> bytes}
    end)

    Application.put_env(:autogenesis, :screening_blur_store, Files)
    Application.put_env(:autogenesis, :screening_sync, true)

    on_exit(fn ->
      for k <- [:screening_sync, :screening_judge, :screening_fetch, :screening_blur, :screening_blur_store],
          do: Application.delete_env(:autogenesis, k)

      Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
    end)

    :ok
  end

  defp uniq, do: rem(System.os_time(:microsecond), 100_000_000) + System.unique_integer([:positive])

  defp user!(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "blur-#{tag}-#{uniq()}@example.com"})
    u
  end

  defp build! do
    owner = user!("owner")

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "boat party",
        raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}}),
        owner_id: owner.id,
        title: "Boat Party",
        icon: "⛵"
      })

    {build, owner}
  end

  defp on!(build), do: {:ok, _} = Running.set_enabled(build, "watch:screen", true)

  defp handle!(build) do
    on!(build)
    {:ok, _} = Manager.set(build, %{"act" => %{"on" => true, "screen" => true}})
  end

  defp blur!(build, owner), do: {:ok, true} = Screening.set_blur(build, true, owner.id)
  defp fresh(build), do: Sandbox.get_build!(build.id)
  defp key(uid, tag, ext \\ "jpg"), do: "prompt-uploads/#{uid}/#{Ecto.UUID.generate()}-#{tag}.#{ext}"

  # A drop photo: our own upload, its bytes in the fake store.
  defp photo!(guest, bytes, ext \\ "jpg") do
    k = key(guest.id, "boat", ext)
    Files.seed(k, bytes)
    {k, %{"id" => "ph-#{uniq()}", "url" => Uploads.file_url(k), "kind" => "image", "by" => guest.id}}
  end

  defp check(build_id, subject, ref),
    do: Repo.one(from(c in Check, where: c.build_id == ^build_id and c.subject == ^subject and c.ref == ^ref))

  describe "the host's say" do
    test "off by default, and with it off nothing changes: the question is not even asked" do
      {build, _} = build!()
      handle!(build)
      refute Screening.blur_on?(build)
      {k, p} = photo!(user!("g"), "LOGO pixels")

      Screening.screen_media(build.id, p)

      assert_received {:judged, false}
      refute_received {:blurred, _, _}
      assert MemoryApprovals.state_of(build.id, p["id"]) == "hidden"
      assert Files.get(k) == "LOGO pixels"
    end

    test "any host turns it on; the desk reads it; Run it again carries it" do
      {build, owner} = build!()
      blur!(build, owner)
      assert Screening.blur_on?(fresh(build))
      assert Manager.settings_for(fresh(build))["screen_blur"] == true
      assert Manager.settings_for(fresh(build))["screen_blur_works"] == true
      assert File.read!("lib/autogenesis/reuse.ex") =~ "screen_rules screen_blur"
    end
  end

  describe "Handle it" do
    test "a logo is blurred where the judge said, looked at again and shared blurred – the original kept, held" do
      {build, owner} = build!()
      handle!(build)
      blur!(build, owner)
      guest = user!("g")
      {k, p} = photo!(guest, "LOGO pixels")

      Screening.screen_media(build.id, p)

      assert_received {:judged, true}
      assert_received {:blurred, [[100, 200, 300, 450]], ".jpg"}

      # One copy for everyone: the blur is at the photo's own key.
      assert Files.get(k) == "BLURRED LOGO pixels"
      assert MemoryApprovals.state_of(build.id, p["id"]) == "approved"
      refute Uploads.removed?(k)

      c = check(build.id, "photo", p["id"])
      assert c.outcome == "blurred"
      assert %{"applied" => true, "original" => original, "key" => blur_key, "boxes" => 1} = c.payload["blur"]
      assert Files.get(original) == "LOGO pixels"
      # The original and the made blur are the host's only.
      assert Uploads.removed?(original)
      assert Uploads.removed?(blur_key)
      # Two looks, both on the row – the boxes came with the first.
      assert c.input_tokens == 2_000
      assert c.cost_micro_usd == Autogenesis.AI.Cost.helper_micro_usd(2_000, 200)
      # Nothing waits on the desk.
      assert Screening.open_for_hosts(build.id) == []
    end

    test "Undo puts the original back at the photo's key" do
      {build, owner} = build!()
      handle!(build)
      blur!(build, owner)
      {k, p} = photo!(user!("g"), "LOGO pixels")
      Screening.screen_media(build.id, p)
      c = check(build.id, "photo", p["id"])

      assert {:ok, "shown"} = Screening.decide(fresh(build), c.id, "show", owner.id)
      assert Files.get(k) == "LOGO pixels"
      assert check(build.id, "photo", p["id"]).payload["blur"]["applied"] == false
      assert MemoryApprovals.state_of(build.id, p["id"]) == "approved"
    end

    test "a blurred picture still not okay is kept out – a bad box never shows the logo" do
      {build, owner} = build!()
      handle!(build)
      blur!(build, owner)
      {k, p} = photo!(user!("g"), "LOGO STILL pixels")

      Screening.screen_media(build.id, p)

      assert MemoryApprovals.state_of(build.id, p["id"]) == "hidden"
      assert Files.get(k) == "LOGO STILL pixels"
      c = check(build.id, "photo", p["id"])
      assert c.outcome == "hidden"
      refute Map.has_key?(c.payload || %{}, "blur")
    end

    test "no boxes to cover: kept out" do
      {build, owner} = build!()
      handle!(build)
      blur!(build, owner)
      Process.put(:boxes, [])
      {_k, p} = photo!(user!("g"), "LOGO pixels")

      Screening.screen_media(build.id, p)

      refute_received {:blurred, _, _}
      assert MemoryApprovals.state_of(build.id, p["id"]) == "hidden"
    end

    test "what is never okay is never blurred, whatever the model asks" do
      {build, owner} = build!()
      handle!(build)
      blur!(build, owner)
      {_k, p} = photo!(user!("g"), "NUDE pixels")

      Screening.screen_media(build.id, p)

      refute_received {:blurred, _, _}
      assert MemoryApprovals.state_of(build.id, p["id"]) == "hidden"
      assert Screening.parse(%{"okay" => false, "category" => "sexual", "fix" => "blur"}).fix == nil
      assert Screening.parse(%{"okay" => false, "category" => "private_info", "fix" => "blur"}).fix == :blur
    end

    test "a GIF is not blurred – a still of one frame is not the picture" do
      {build, owner} = build!()
      handle!(build)
      blur!(build, owner)
      {_k, p} = photo!(user!("g"), "LOGO pixels", "gif")

      Screening.screen_media(build.id, p)

      assert_received {:judged, false}
      assert MemoryApprovals.state_of(build.id, p["id"]) == "hidden"
    end
  end

  describe "a picture a guest puts on the page" do
    test "Tell me: the blur waits beside it on the desk; Share blurred puts it in and serves it" do
      {build, owner} = build!()
      on!(build)
      blur!(build, owner)
      guest = user!("g")
      k = key(guest.id, "sign")
      Files.seed(k, "LOGO pixels")

      Screening.hold_new_uploads(fresh(build), guest.id, ["/files/" <> k])

      assert Uploads.removed?(k)
      assert Files.get(k) == "LOGO pixels"
      [flag] = Screening.open_for_hosts(build.id)
      assert is_binary(flag.blur) and flag.blur =~ "?preview="

      row = Watchers.screened(%{screen_flags: [flag]}, fresh(build), Date.utc_today())
      assert Enum.map(row.proposal.options, & &1["value"]) == ["blur", "show", "hide"]
      assert row.detail =~ "Mimi blurred that part"

      assert {:ok, "blurred"} = Screening.decide(fresh(build), flag.id, "blur", owner.id)
      assert Files.get(k) == "BLURRED LOGO pixels"
      refute Uploads.removed?(k)
      assert k not in Screening.held_needles(build.id)
      assert Screening.open_for_hosts(build.id) == []
    end

    test "Handle it: blurred and served, with the original kept" do
      {build, owner} = build!()
      handle!(build)
      blur!(build, owner)
      guest = user!("g")
      k = key(guest.id, "sign", "png")
      Files.seed(k, "LOGO pixels")

      Screening.hold_new_uploads(fresh(build), guest.id, ["/files/" <> k])

      assert_received {:blurred, _, ".png"}
      assert Files.get(k) == "BLURRED LOGO pixels"
      refute Uploads.removed?(k)
      c = check(build.id, "upload", k)
      assert c.outcome == "blurred"
      assert Files.get(c.payload["blur"]["original"]) == "LOGO pixels"

      # Keep hidden afterwards: the original goes back under the hold.
      assert {:ok, "hidden"} = Screening.decide(fresh(build), c.id, "hide", owner.id)
      assert Files.get(k) == "LOGO pixels"
      assert Uploads.removed?(k)
    end
  end

  describe "the words, the card and the pixels" do
    test "the guest's notice is the host's words, and editable" do
      {build, _} = build!()
      assert Autogenesis.Words.text(build, "screen.blurred", %{"title" => "Boat Party", "what" => "photo"}) ==
               "Your photo on Boat Party was shared with part of it blurred."
    end

    test "Ask Mimi: [[rules: blur=on]] is a card, and nothing when it is already so" do
      {build, owner} = build!()
      on!(build)

      assert {:ok, %{"kind" => "rules", "blur" => true, "turn_on" => false} = card} = HostCard.card("rules", "blur=on", fresh(build))
      assert [%{"key" => "blur", "to" => "Blur that part"}] = card["confirm"]["lines"]

      blur!(build, owner)
      assert :same = HostCard.card("rules", "blur=on", fresh(build))
      assert {:ok, %{"blur" => false}} = HostCard.card("rules", "blur=off", fresh(build))
      # A rule is still a rule.
      assert {:ok, %{"text" => "No logos"}} = HostCard.card("rules", "add=No logos", fresh(build))
    end

    test "only well-formed boxes are kept from the answer, at most eight" do
      boxes = [[10, 10, 50, 50], [50, 50, 10, 10], [0, 0, 2000, 10], [1, 2, 3], "x", [5, 5, 9, 9.5]]
      assert Screening.parse(%{"okay" => false, "category" => "house_rule", "fix" => "blur", "regions" => boxes}).regions == [[10, 10, 50, 50]]

      many = for i <- 0..11, do: [i, i, i + 10, i + 10]
      assert length(Screening.parse(%{"okay" => false, "category" => "house_rule", "fix" => "blur", "regions" => many}).regions) == 8
      assert Screening.parse(%{"okay" => false, "category" => "house_rule"}).regions == []
    end

    test "a box on the 0–1000 scale becomes padded pixels inside the picture" do
      assert Blur.pixels([100, 200, 300, 450], 1000, 500) == {180, 42, 290, 116}
      assert Blur.pixels([0, 0, 1000, 1000], 640, 480) == {0, 0, 640, 480}
    end

    test "only our own stills in a format a blur is written back in" do
      assert Blur.blurrable_key?("prompt-uploads/3/#{Ecto.UUID.generate()}-a.jpeg")
      assert Blur.blurrable_key?("prompt-uploads/3/#{Ecto.UUID.generate()}-a.webp")
      refute Blur.blurrable_key?("prompt-uploads/3/#{Ecto.UUID.generate()}-a.gif")
      refute Blur.blurrable_key?("https://media.giphy.com/x.gif")
      refute Blur.blurrable_key?(nil)
    end
  end
end
