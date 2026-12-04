defmodule Autogenesis.ScreeningAltTest do
  @moduledoc """
  UX-AUDIT-4 M6 – WHAT A PICTURE SHOWS, from the moderation look.

  Owner (Sep 19 2026): the AI describes a picture "in the same avenue it gets
  reviewed for content moderation", and accessibility and moderation are one
  premium feature. Pinned: a checked picture is described in the one call; a
  picture moderation skips (a host's own, or the job off) is described on its
  own; only what is shown is described to anyone; hiding takes it back; and
  without the feature nothing is described.
  """
  use ExUnit.Case, async: false

  alias Autogenesis.{Manager, Repo, Running, Sandbox, Screening}
  alias Autogenesis.Screening.Check

  import Ecto.Query

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    test = self()

    Application.put_env(:autogenesis, :screening_judge, fn _system, content, tool ->
      send(test, {:judged, tool.input_schema["properties"] |> Map.has_key?("alt")})

      text = Enum.map_join(List.wrap(content), " ", fn b -> b["text"] || (b["source"] && Base.decode64!(b["source"]["data"])) || "" end)
      usage = %{input_tokens: 800, output_tokens: 60}

      if text =~ "BAD",
        do: {:ok, %{"okay" => false, "category" => "harassment", "description" => "Rude.", "alt" => "A rude sign held up — at a party"}, usage},
        else: {:ok, %{"okay" => true, "category" => "none", "description" => "", "alt" => "Six friends laughing around a campfire at night"}, usage}
    end)

    Application.put_env(:autogenesis, :screening_fetch, fn url, _kind ->
      {:ok, %{bytes: if(url =~ "bad", do: "BAD PIXELS", else: "fine pixels"), media_type: "image/jpeg"}}
    end)

    Application.put_env(:autogenesis, :screening_sync, true)

    on_exit(fn ->
      for k <- [:screening_sync, :screening_judge, :screening_fetch, :screening_available],
          do: Application.delete_env(:autogenesis, k)

      Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
    end)

    :ok
  end

  defp uniq, do: rem(System.os_time(:microsecond), 100_000_000) + System.unique_integer([:positive])

  defp user!(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "alt-#{tag}-#{uniq()}@example.com"})
    u
  end

  defp build! do
    owner = user!("owner")

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "supper",
        raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}}),
        owner_id: owner.id,
        title: "Supper Club",
        icon: "🍝"
      })

    {build, owner}
  end

  defp handle!(build) do
    {:ok, _} = Running.set_enabled(build, "watch:screen", true)
    {:ok, _} = Manager.set(build, %{"act" => %{"on" => true, "screen" => true}})
  end

  defp fresh(build), do: Sandbox.get_build!(build.id)
  defp item(url, by), do: %{"id" => "ph-#{uniq()}", "url" => url, "kind" => "image", "by" => by}

  defp check(build_id, subject, ref),
    do: Repo.one(from(c in Check, where: c.build_id == ^build_id and c.subject == ^subject and c.ref == ^ref))

  test "the moderation look asks for the description in the same call" do
    {build, _} = build!()
    handle!(build)
    Screening.screen_media(build.id, item("https://x/fine.jpg", user!("g").id))
    assert_received {:judged, true}
  end

  test "a clean photo is described for everyone, in house style" do
    {build, _} = build!()
    handle!(build)
    Screening.screen_media(build.id, item("https://x/fine.jpg", user!("g").id))
    assert Screening.alts(build.id) == %{"https://x/fine.jpg" => "Six friends laughing around a campfire at night"}
  end

  test "a flagged photo's description is kept back until a host shows it, and hiding takes it away" do
    {build, owner} = build!()
    handle!(build)
    bad = item("https://x/bad.jpg", user!("g").id)
    Screening.screen_media(build.id, bad)

    assert Screening.alts(build.id) == %{}
    c = check(build.id, "photo", bad["id"])
    # Kept on the row, and cleaned to the house style (en dash).
    assert c.payload["alt"] == "A rude sign held up – at a party"

    assert {:ok, "shown"} = Screening.decide(fresh(build), c.id, "show", owner.id)
    assert Screening.alts(build.id)["https://x/bad.jpg"] == "A rude sign held up – at a party"

    assert {:ok, "hidden"} = Screening.decide(fresh(build), c.id, "hide", owner.id)
    refute Map.has_key?(Screening.alts(build.id), "https://x/bad.jpg")
  end

  test "with the job off, a guest's photo is still described" do
    {build, _} = build!()
    Screening.screen_media_async(fresh(build), item("https://x/fine.jpg", user!("g").id))
    assert Screening.alts(build.id)["https://x/fine.jpg"] =~ "campfire"
    # …and nothing was judged into a check row.
    assert Repo.aggregate(from(c in Check, where: c.build_id == ^build.id), :count) == 0
  end

  test "a host's own photo is described though it is never checked" do
    {build, owner} = build!()
    handle!(build)
    Screening.screen_media_async(fresh(build), item("https://x/fine.jpg", owner.id))
    assert Screening.alts(build.id)["https://x/fine.jpg"] =~ "campfire"
    assert Repo.aggregate(from(c in Check, where: c.build_id == ^build.id), :count) == 0
  end

  test "a host's picture on the page is described" do
    {build, owner} = build!()
    key = "prompt-uploads/#{owner.id}/#{Ecto.UUID.generate()}-fine.jpg"

    # The page's own upload types come from the stored object; stand in for it.
    Application.put_env(:autogenesis, :screening_fetch, fn _url, _kind -> {:ok, %{bytes: "fine pixels", media_type: "image/jpeg"}} end)

    if Autogenesis.Uploads.serve_content_type(key) in ~w(image/png image/jpeg image/webp image/gif) do
      Screening.hold_new_uploads(fresh(build), owner.id, [%{"photo" => "/files/" <> key}])
      assert Screening.alts(build.id)[key] =~ "campfire"
    end
  end

  test "without the feature, nothing is described" do
    Application.put_env(:autogenesis, :screening_available, false)
    {build, owner} = build!()
    Screening.screen_media_async(fresh(build), item("https://x/fine.jpg", owner.id))
    assert Screening.alts(build.id) == %{}
  end

  test "a document or a clip moderation isn't checking is not described" do
    {build, owner} = build!()
    Screening.screen_media_async(fresh(build), %{"id" => "f1", "url" => "https://x/menu.pdf", "kind" => "file", "by" => owner.id})
    assert Screening.alts(build.id) == %{}
  end
end
