defmodule Autogenesis.ScreeningTest do
  @moduledoc """
  SCREENING — Mimi checks what guests add (Autogenesis.Screening).

  The model is the one stub (`:screening_judge`, standing in for
  `AI.tool_call/4`) and the media fetch the other (`:screening_fetch`); every
  table, gate, watcher and switch is the real one. The judge flags anything
  containing "BAD" — for a photo, the fake bytes carry the word.
  """
  use ExUnit.Case, async: false

  alias Autogenesis.{BuildMessages, Manager, MemoryApprovals, Repo, Running, Sandbox, Screening, Watchers}
  alias Autogenesis.Screening.Check

  import Ecto.Query

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)

    Application.put_env(:autogenesis, :screening_judge, fn system, content, _tool ->
      text =
        case content do
          s when is_binary(s) -> s
          list -> Enum.map_join(list, " ", fn b -> b["text"] || (b["source"] && Base.decode64!(b["source"]["data"])) || "" end)
        end

      usage = %{input_tokens: 1_000, output_tokens: 100}

      cond do
        # A host's own rule: only when the rules actually reached the model.
        text =~ "logo" and system =~ "no brands" ->
          {:ok, %{"okay" => false, "category" => "house_rule", "description" => "A brand logo – your rule says no brands."}, usage}

        text =~ "BROKEN" -> {:error, :http_error}
        text =~ "BAD" -> {:ok, %{"okay" => false, "category" => "harassment", "description" => "It insults someone — by name."}, usage}
        true -> {:ok, %{"okay" => true, "category" => "none", "description" => ""}, usage}
      end
    end)

    Application.put_env(:autogenesis, :screening_fetch, fn url, _kind ->
      {:ok, %{bytes: if(url =~ "bad", do: "BAD PIXELS", else: "fine pixels"), media_type: "image/jpeg"}}
    end)

    Application.put_env(:autogenesis, :screening_sync, true)

    on_exit(fn ->
      Application.delete_env(:autogenesis, :screening_sync)
      Application.delete_env(:autogenesis, :screening_judge)
      Application.delete_env(:autogenesis, :screening_fetch)
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
    end)

    :ok
  end

  defp uniq, do: rem(System.os_time(:microsecond), 100_000_000) + System.unique_integer([:positive])

  defp user!(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "screen-#{tag}-#{uniq()}@example.com"})
    u
  end

  defp build! do
    owner = user!("owner")

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "supper",
        raw_code:
          ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}}),
        owner_id: owner.id,
        title: "Supper Club",
        icon: "🍝"
      })

    {build, owner}
  end

  defp on!(build), do: {:ok, _} = Running.set_enabled(build, "watch:screen", true)

  defp handle!(build) do
    on!(build)
    {:ok, _} = Manager.set(build, %{"act" => %{"on" => true, "screen" => true}})
  end

  defp guest_post(build, body) do
    tok = "tok-#{uniq()}"
    {:ok, m} = BuildMessages.create(build.id, {:participant, tok, "Sam"}, body)
    {m, tok}
  end

  defp check(build_id, subject, ref),
    do: Repo.one(from(c in Check, where: c.build_id == ^build_id and c.subject == ^subject and c.ref == ^ref))

  defp fresh(build), do: Sandbox.get_build!(build.id)

  describe "the verdict" do
    test "okay, a flag, an unknown category and a malformed answer" do
      assert %{verdict: "ok", description: nil} = Screening.parse(%{"okay" => true, "description" => ""})

      assert %{verdict: "flag", category: "hate"} =
               Screening.parse(%{"okay" => false, "category" => "hate", "description" => "x"})

      # A category off the closed list is "other", never stored as written.
      assert %{category: "other"} = Screening.parse(%{"okay" => false, "category" => "rude", "description" => "x"})
      # A flag with no words still says something to the host.
      assert %{description: "It may not be okay to show."} = Screening.parse(%{"okay" => false})
      assert %{verdict: "error"} = Screening.parse(%{"nope" => 1})
    end

    test "the host's sentence is house style" do
      assert %{description: "It insults someone – by name."} =
               Screening.parse(%{"okay" => false, "category" => "harassment", "description" => "It insults someone — by name."})
    end
  end

  describe "the job's switch" do
    test "is off until a host turns it on, and the column follows it" do
      {build, _} = build!()

      assert "screen" in Running.paused_families(build.id)
      assert Screening.mode(build) == :off
      refute MemoryApprovals.gated?(build)

      on!(build)
      b = fresh(build)
      assert b.screening == true
      refute "screen" in Running.paused_families(build.id)
      assert Screening.mode(b) == :tell
      # Mimi checking IS a gate: an unchecked photo waits for her.
      assert MemoryApprovals.gated?(b)

      {:ok, _} = Manager.set(build, %{"act" => %{"on" => true, "screen" => true}})
      assert Screening.mode(fresh(build)) == :handle

      {:ok, _} = Running.set_enabled(build, "watch:screen", false)
      assert Screening.mode(fresh(build)) == :off
      assert "screen" in Running.paused_families(build.id)
    end

    test "Let Mimi handle it all turns it on and hands it over" do
      {build, _} = build!()
      {:ok, _} = Manager.handle_all(build)
      assert Screening.mode(fresh(build)) == :handle
    end

    test "the row is listed, off, pausable" do
      {build, _} = build!()
      row = build |> Running.list() |> Enum.find(&(&1.id == "watch:screen"))
      assert row
      assert row.enabled == false
      assert row.pausable
      assert Running.area_of("watch:screen") == "page"
    end
  end

  describe "chat messages" do
    test "Tell me: a flagged message stays up, its delivery waits, the desk asks" do
      {build, owner} = build!()
      on!(build)
      {m, _tok} = guest_post(build, "you are BAD at cooking")

      Screening.deliver_after_check(build.id, m)

      c = check(build.id, "message", to_string(m.id))
      assert c.verdict == "flag"
      assert c.outcome == nil
      assert c.author_name == "Sam"
      # Still in the chat for everyone.
      assert Enum.any?(BuildMessages.list(build.id).messages, &(&1.id == m.id))
      # Out of the email digest until a host answers.
      assert m.id in Repo.all(Screening.waiting_message_ids_query(build.id))

      [flag] = Screening.open_for_hosts(build.id)
      row = Watchers.screened(%{screen_flags: [flag]}, fresh(build), Date.utc_today())
      assert row.family == "screen"
      assert row.title =~ "Sam"
      assert row.detail =~ "Mimi: It insults someone"
      assert Enum.map(row.proposal.options, & &1["value"]) == ["remove", "keep"]

      assert {:ok, "kept"} = Screening.decide(fresh(build), c.id, "keep", owner.id)
      assert Screening.open_for_hosts(build.id) == []
      assert Repo.all(Screening.waiting_message_ids_query(build.id)) == []
    end

    test "Handle it: a flagged message leaves the chat for everyone, its sender included, with an Undo" do
      {build, owner} = build!()
      handle!(build)
      {m, tok} = guest_post(build, "BAD words")

      Screening.deliver_after_check(build.id, m)

      c = check(build.id, "message", to_string(m.id))
      assert c.outcome == "held"
      assert c.decided_by == "mimi"
      assert Screening.open_for_hosts(build.id) == []

      others = BuildMessages.list(build.id, viewer: {:account, owner.id}).messages
      refute Enum.any?(others, &(&1.id == m.id))
      # As if it had never been sent – for its sender too (they are told).
      mine = BuildMessages.list(build.id, viewer: {:participant, tok}).messages
      refute Enum.any?(mine, &(&1.id == m.id))

      entry = build.id |> Running.log(10) |> Enum.find(&(&1["row"] == "watch:screen"))
      assert entry["summary"] =~ "out of the chat"
      assert entry["undo"] == %{"screening" => c.id, "decision" => "keep"}

      assert {:ok, "kept"} = Screening.decide(fresh(build), c.id, "keep", owner.id)
      assert Enum.any?(BuildMessages.list(build.id, viewer: {:account, owner.id}).messages, &(&1.id == m.id))
    end

    test "a host's own words are never checked" do
      {build, owner} = build!()
      handle!(build)
      {:ok, m} = BuildMessages.create(build.id, owner.id, "BAD joke from the host")

      Screening.deliver_after_check(build.id, m)
      assert check(build.id, "message", to_string(m.id)) == nil
    end

    test "with the job off nothing is checked" do
      {build, _} = build!()
      {m, _} = guest_post(build, "BAD")
      Screening.deliver_after_check(build.id, m)
      assert check(build.id, "message", to_string(m.id)) == nil
    end

    test "a check that fails twice delivers and asks nothing" do
      {build, _} = build!()
      on!(build)
      {m, _} = guest_post(build, "BROKEN model")
      Screening.deliver_after_check(build.id, m)

      assert check(build.id, "message", to_string(m.id)).verdict == "error"
      assert Screening.open_for_hosts(build.id) == []
    end

    test "switching the job off closes flags still waiting on a host" do
      {build, _} = build!()
      on!(build)
      {m, _} = guest_post(build, "BAD")
      Screening.deliver_after_check(build.id, m)

      {:ok, _} = Running.set_enabled(build, "watch:screen", false)
      assert check(build.id, "message", to_string(m.id)).outcome == "kept"
    end
  end

  describe "reports" do
    test "Handle it: Mimi makes the desk's call on a reported message" do
      {build, _} = build!()
      handle!(build)
      {bad, _} = guest_post(build, "BAD thing")
      {fine, _} = guest_post(build, "see you at eight")

      Screening.review_report(build.id, bad, "harassment")
      Screening.review_report(build.id, fine, "spam")

      assert check(build.id, "report", to_string(bad.id)).outcome == "held"
      assert check(build.id, "report", to_string(fine.id)).outcome == "kept"
      assert BuildMessages.get_live(build.id, bad.id).held_at
    end

    test "Tell me: Mimi's read rides the report's own desk row" do
      {build, _} = build!()
      on!(build)
      {bad, _} = guest_post(build, "BAD thing")
      Screening.review_report(build.id, bad, nil)

      assert Screening.report_reads(build.id, [bad.id]) == %{bad.id => "It insults someone – by name."}
      assert check(build.id, "report", to_string(bad.id)).outcome == nil
    end
  end

  describe "the host's own rules" do
    test "ride the system block, with the floor restated; none means the plain prompt" do
      plain = Screening.system_prompt(nil)
      assert Screening.system_prompt("  ") == plain

      ruled = Screening.system_prompt("no brands on clothing")
      assert ruled =~ "<host_rules>\nno brands on clothing\n</host_rules>"
      assert ruled =~ "never make sexual, hate, harassment, self_harm, illegal, private_info okay"
      assert String.starts_with?(ruled, plain)
    end

    test "a message only their rule rules out is flagged under it" do
      {build, owner} = build!()
      on!(build)

      {m1, _} = guest_post(build, "look at the logo on my shirt")
      Screening.deliver_after_check(build.id, m1)
      assert check(build.id, "message", to_string(m1.id)).verdict == "ok"

      assert {:ok, "no brands on people's clothing"} =
               Screening.set_rules(fresh(build), "  no brands on people's clothing  ", owner.id)

      assert Manager.settings_for(fresh(build))["screen_rules"] == "no brands on people's clothing"

      {m2, _} = guest_post(build, "another logo shirt")
      Screening.deliver_after_check(build.id, m2)
      c = check(build.id, "message", to_string(m2.id))
      assert {c.verdict, c.category} == {"flag", "house_rule"}

      assert {:ok, ""} = Screening.set_rules(fresh(build), "", owner.id)
      assert Screening.rules(build.id) == nil
    end
  end

  describe "what a check costs" do
    test "each verdict carries its tokens and price, at the platform model's rates" do
      {build, _} = build!()
      on!(build)
      {m, _} = guest_post(build, "see you at eight")
      Screening.deliver_after_check(build.id, m)

      c = check(build.id, "message", to_string(m.id))
      assert {c.input_tokens, c.output_tokens} == {1_000, 100}
      # 1000 × $3/M + 100 × $15/M = $0.0045 (Sonnet – AI-DOOR-PLAN)
      assert c.cost_micro_usd == 4_500
    end
  end

  describe "guestbook entries and reviews" do
    @book_ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[{"type":"Guestbook","collection":"book"}]}},"state":{},"actions":{},"collections":{"book":{"fields":{"text":"string","name":"string"}}}})

    defp book_build! do
      owner = user!("owner")

      {:ok, build} =
        Sandbox.create_build(%{prompt: "party", raw_code: @book_ast, owner_id: owner.id, title: "Party", icon: "🎉"})

      {build, owner}
    end

    defp sign!(build, key, text) do
      :ok = Autogenesis.Collections.insert(build.id, "book", %{"id" => "row-#{uniq()}", "text" => text, "name" => "Sam", "created_by" => key})
      %{"collection" => "book", "surface" => "internal", "kind" => "guestbook", "member_key" => key, "name" => "Sam", "text" => text}
    end

    defp book_texts(build), do: build.id |> Autogenesis.Collections.list("book") |> Enum.map(& &1["text"])

    test "Handle it: a flagged entry comes down, and the Undo puts the same row back" do
      {build, owner} = book_build!()
      handle!(build)
      entry = sign!(build, "tok-#{uniq()}", "BAD words in the book")

      Screening.screen_entry(build.id, entry)

      [c] = Repo.all(from(c in Check, where: c.build_id == ^build.id and c.subject == "entry"))
      assert c.outcome == "removed"
      assert book_texts(build) == []
      assert c.payload["row"]["text"] == "BAD words in the book"

      assert {:ok, "kept"} = Screening.decide(fresh(build), c.id, "keep", owner.id)
      assert book_texts(build) == ["BAD words in the book"]
    end

    test "Tell me: it stays up and the desk asks" do
      {build, owner} = book_build!()
      on!(build)
      entry = sign!(build, "tok-#{uniq()}", "BAD review words") |> Map.put("kind", "review")

      Screening.screen_entry(build.id, entry)

      assert book_texts(build) == ["BAD review words"]
      [flag] = Screening.open_for_hosts(build.id)
      row = Watchers.screened(%{screen_flags: [flag]}, fresh(build), Date.utc_today())
      assert row.title =~ "review"
      assert Enum.map(row.proposal.options, & &1["value"]) == ["remove", "keep"]

      assert {:ok, "removed"} = Screening.decide(fresh(build), flag.id, "remove", owner.id)
      assert book_texts(build) == []
    end

    test "a clean entry is left alone" do
      {build, _} = book_build!()
      handle!(build)
      Screening.screen_entry(build.id, sign!(build, "tok-#{uniq()}", "lovely night"))
      assert book_texts(build) == ["lovely night"]
      assert Screening.open_for_hosts(build.id) == []
    end
  end

  describe "the person who added it is told" do
    defp told(user_id) do
      Repo.all(
        from(d in Autogenesis.Notifications.Delivery,
          where: d.user_id == ^user_id and fragment("?->>'kind' = 'screen_rejected'", d.data),
          select: d.message
        )
      )
    end

    test "once, in the host's words – never Mimi's description" do
      {build, _} = build!()
      handle!(build)
      guest = user!("g")
      {:ok, m} = BuildMessages.create(build.id, guest.id, "BAD words")

      Screening.deliver_after_check(build.id, m)

      assert [line] = told(guest.id)
      assert line == "Your message on Supper Club wasn't shared with everyone."
      refute line =~ "insults"
    end

    test "a photo kept out is named as one" do
      {build, _} = build!()
      guest = user!("g")
      {:ok, _} = Screening.set_on(build, true)
      c = %Check{build_id: build.id, subject: "photo", author_key: to_string(guest.id)}
      Screening.tell_author(c)
      assert told(guest.id) == ["Your photo on Supper Club wasn't shared with everyone."]
    end
  end

  describe "a hidden drop photo reaches nobody but the hosts" do
    test "not even the guest who added it; a waiting one still reaches them" do
      ast = %{"memories" => %{"source" => "photos", "media" => "image_url"}}

      state = %{
        "photos" => [
          %{"id" => "hid", "created_by" => "7", "image_url" => "a.jpg"},
          %{"id" => "wait", "created_by" => "7", "image_url" => "b.jpg"}
        ]
      }

      scopes = Autogenesis.StateProjection.expand_media_gate(%{}, ast, [], ["hid"])
      viewer = %{owner?: false, roles: [], caller_id: "7"}

      ids = state |> Autogenesis.StateProjection.project(scopes, viewer) |> Map.get("photos") |> Enum.map(& &1["id"])
      assert ids == ["wait"]
    end
  end

  describe "pictures and videos a guest puts on the page" do
    defp key(uid, tag), do: "prompt-uploads/#{uid}/#{Ecto.UUID.generate()}-#{tag}.jpg"

    defp stream_uid, do: :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)

    test "held the moment it lands; clean ones come back, flagged ones stay held" do
      {build, _} = build!()
      handle!(build)
      guest = user!("g")
      ok = key(guest.id, "fine")
      bad = key(guest.id, "bad")

      # Held first, checked after (inline here: `:screening_sync`).
      assert {:held, held} =
               Screening.hold_new_uploads(fresh(build), guest.id, [%{"photo" => "/files/" <> ok}, %{"pic" => "/files/" <> bad}])

      assert held == [bad]
      refute Autogenesis.Uploads.removed?(ok)
      assert Autogenesis.Uploads.removed?(bad)
      c = check(build.id, "upload", bad)
      assert c.outcome == "hidden"

      entry = build.id |> Running.log(10) |> Enum.find(&(&1["row"] == "watch:screen"))
      assert entry["undo"] == %{"screening" => c.id, "decision" => "show"}
    end

    test "for everyone but a host it is as if it had never been posted" do
      bad = "prompt-uploads/9/#{Ecto.UUID.generate()}-bad.jpg"

      state = %{
        "gallery" => [%{"id" => "r1", "photo" => "/files/" <> bad}, %{"id" => "r2", "photo" => "/files/ok.jpg"}],
        "cover" => "https://x/files/" <> bad,
        "title" => "Party"
      }

      guest = %{owner?: false, roles: [], caller_id: "9"}
      host = %{owner?: true, roles: [], caller_id: "1"}

      assert Screening.scrub_for(state, [bad], guest) == %{
               "gallery" => [%{"id" => "r2", "photo" => "/files/ok.jpg"}],
               "cover" => "",
               "title" => "Party"
             }

      assert Screening.scrub_for(state, [bad], host) == state
      assert Screening.scrub_for(state, [], guest) == state
    end

    test "a video is judged on frames across the clip, and held until it is" do
      {build, _} = build!()
      handle!(build)
      guest = user!("g")
      uid = stream_uid()

      %Autogenesis.Uploads.VideoUpload{}
      |> Autogenesis.Uploads.VideoUpload.changeset(%{uid: uid, user_id: guest.id})
      |> Repo.insert!()

      test = self()

      Application.put_env(:autogenesis, :screening_frames, fn url ->
        send(test, {:frames_for, url})
        {:ok, ["frame one", "BAD frame four", "frame six"]}
      end)

      on_exit(fn -> Application.delete_env(:autogenesis, :screening_frames) end)

      assert {:held, [^uid]} =
               Screening.hold_new_uploads(fresh(build), guest.id, [%{"video" => "https://iframe.videodelivery.net/" <> uid}])

      assert_received {:frames_for, _}
      assert check(build.id, "upload", uid).outcome == "hidden"
    end

    test "with Gemini, a video is watched AND heard – a clean picture with a bad soundtrack is flagged" do
      {build, owner} = build!()
      handle!(build)
      {:ok, _} = Screening.set_rules(fresh(build), "no brands on clothing", owner.id)
      guest = user!("g")
      uid = stream_uid()

      %Autogenesis.Uploads.VideoUpload{}
      |> Autogenesis.Uploads.VideoUpload.changeset(%{uid: uid, user_id: guest.id})
      |> Repo.insert!()

      test = self()

      Application.put_env(:autogenesis, :screening_av_judge, fn system, media, what ->
        send(test, {:av, system, media, what})
        # The frames are fine; what gets it flagged is only in the sound.
        {:ok, %{"okay" => false, "category" => "harassment", "description" => "Someone is threatened in the audio."},
         %{input_tokens: 20_000, output_tokens: 50, cost_micro_usd: 6_125}}
      end)

      on_exit(fn -> Application.delete_env(:autogenesis, :screening_av_judge) end)

      Screening.hold_new_uploads(fresh(build), guest.id, [%{"v" => "https://iframe.videodelivery.net/" <> uid}])

      assert_received {:av, system, {:video, ^uid}, what}
      assert what =~ "sound"
      # The host's rules reach Gemini too.
      assert system =~ "no brands on clothing"

      c = check(build.id, "upload", uid)
      assert {c.verdict, c.outcome} == {"flag", "hidden"}
      assert c.description == "Someone is threatened in the audio."
      # Priced at Gemini's rates, not Haiku's.
      assert c.cost_micro_usd == 6_125
    end

    test "a voice clip is held at the file and heard; without Gemini it waits for the host" do
      {build, _} = build!()
      handle!(build)
      guest = user!("g")
      clip = "prompt-uploads/#{guest.id}/#{Ecto.UUID.generate()}-voice.m4a"

      Application.put_env(:autogenesis, :screening_fetch, fn _url, "audio" -> {:ok, %{bytes: "sound", media_type: "audio/mp4"}} end)

      Application.put_env(:autogenesis, :screening_av_judge, fn _system, {:audio, "sound", "audio/mp4"}, _what ->
        {:ok, %{"okay" => false, "category" => "hate", "description" => "A slur is shouted."}, %{input_tokens: 400, output_tokens: 20, cost_micro_usd: 450}}
      end)

      on_exit(fn -> Application.delete_env(:autogenesis, :screening_av_judge) end)

      assert {:held, [^clip]} = Screening.hold_new_uploads(fresh(build), guest.id, ["/files/" <> clip])
      assert Autogenesis.Uploads.removed?(clip)
      assert check(build.id, "upload", clip).outcome == "hidden"

      # No Gemini: nothing can hear it, so it is held for the host, not let through.
      Application.delete_env(:autogenesis, :screening_av_judge)
      other = "prompt-uploads/#{guest.id}/#{Ecto.UUID.generate()}-voice.m4a"
      Screening.hold_new_uploads(fresh(build), guest.id, ["/files/" <> other])

      c = check(build.id, "upload", other)
      assert {c.verdict, c.outcome} == {"error", nil}
      assert Autogenesis.Uploads.removed?(other)
    end

    test "Gemini's usage is priced by modality" do
      usage =
        Autogenesis.Screening.Gemini.usage(%{
          "promptTokenCount" => 10_000,
          "candidatesTokenCount" => 100,
          "promptTokensDetails" => [%{"modality" => "VIDEO", "tokenCount" => 8_000}, %{"modality" => "AUDIO", "tokenCount" => 2_000}]
        })

      # 8000 × $0.30/M + 2000 × $1.00/M + 100 × $2.50/M = 2400 + 2000 + 250 micro-USD
      assert usage == %{input_tokens: 10_000, output_tokens: 100, cost_micro_usd: 4_650}
    end

    test "someone else's upload, a host's, or one with the job off is never held" do
      {build, owner} = build!()
      guest = user!("g")
      other = user!("o")

      assert :ok = Screening.hold_new_uploads(fresh(build), guest.id, ["/files/" <> key(guest.id, "a")])
      handle!(build)
      assert :ok = Screening.hold_new_uploads(fresh(build), guest.id, ["/files/" <> key(other.id, "b")])
      assert :ok = Screening.hold_new_uploads(fresh(build), owner.id, ["/files/" <> key(owner.id, "c")])

      assert Repo.aggregate(from(r in Autogenesis.Uploads.Removal, where: r.build_id == ^build.id), :count) == 0
    end

    test "the host's desk can look at a held picture; nobody else can" do
      k = "prompt-uploads/9/#{Ecto.UUID.generate()}-bad.jpg"
      [_, token] = k |> Screening.preview_url() |> String.split("?preview=")
      assert Screening.preview_ok?(k, URI.decode_www_form(token))
      refute Screening.preview_ok?("prompt-uploads/9/other.jpg", URI.decode_www_form(token))
      refute Screening.preview_ok?(k, "forged")
    end

    test "Show everyone serves it again" do
      {build, owner} = build!()
      on!(build)
      guest = user!("g")
      bad = key(guest.id, "bad")
      Screening.hold_new_uploads(fresh(build), guest.id, ["/files/" <> bad])
      assert Autogenesis.Uploads.removed?(bad)

      [flag] = Screening.open_for_hosts(build.id)
      assert flag.subject == "upload"
      assert {:ok, "shown"} = Screening.decide(fresh(build), flag.id, "show", owner.id)
      refute Autogenesis.Uploads.removed?(bad)
    end
  end

  describe "photos" do
    defp item(url, by), do: %{"id" => "ph-#{uniq()}", "url" => url, "kind" => "image", "by" => by}

    test "Handle it: clean goes up, flagged stays hidden, with an Undo" do
      {build, owner} = build!()
      handle!(build)
      guest = user!("g")
      ok = item("https://x/fine.jpg", guest.id)
      bad = item("https://x/bad.jpg", guest.id)

      Screening.screen_media(build.id, ok)
      Screening.screen_media(build.id, bad)

      assert MemoryApprovals.state_of(build.id, ok["id"]) == "approved"
      assert MemoryApprovals.state_of(build.id, bad["id"]) == "hidden"

      c = check(build.id, "photo", bad["id"])
      assert c.outcome == "hidden"
      assert {:ok, "shown"} = Screening.decide(fresh(build), c.id, "show", owner.id)
      assert MemoryApprovals.state_of(build.id, bad["id"]) == "approved"
    end

    test "Tell me: a flagged photo waits, unseen, for the host" do
      {build, _} = build!()
      on!(build)
      bad = item("https://x/bad.jpg", user!("g").id)

      Screening.screen_media(build.id, bad)

      assert MemoryApprovals.state_of(build.id, bad["id"]) == nil
      assert check(build.id, "photo", bad["id"]).verdict == "flag"
    end

    test "Tell me with the host checking every photo: a clean one still waits for them" do
      {build, _} = build!()
      {:ok, _} = Sandbox.set_event_details(build.id, %{"photo_approval" => true})
      on!(build)
      ok = item("https://x/fine.jpg", user!("g").id)

      Screening.screen_media(build.id, ok)
      assert MemoryApprovals.state_of(build.id, ok["id"]) == nil
    end

    test "a photo Mimi couldn't fetch waits for the host, on the desk" do
      {build, _} = build!()
      handle!(build)
      Application.put_env(:autogenesis, :screening_fetch, fn _, _ -> {:error, "gone"} end)
      p = item("https://x/any.jpg", user!("g").id)

      Screening.screen_media(build.id, p)

      assert MemoryApprovals.state_of(build.id, p["id"]) == nil
      assert check(build.id, "photo", p["id"]).verdict == "error"
    end

    test "turning the job off never shows what Mimi kept back" do
      {build, _} = build!()
      handle!(build)
      Screening.screen_media(build.id, item("https://x/bad.jpg", user!("g").id))

      assert {:ok, %{"kept_photo_check" => true}} = Running.set_enabled(build, "watch:screen", false)
      b = fresh(build)
      assert b.screening == false
      assert b.photo_approval == true
      assert MemoryApprovals.gated?(b)
    end
  end
end
