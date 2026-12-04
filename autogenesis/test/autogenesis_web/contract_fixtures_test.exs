defmodule AutogenesisWeb.ContractFixturesTest do
  @moduledoc """
  THE WIRE BETWEEN THE TWO REPOS (Oct 1 2026).

  Every app test builds the server's replies by hand, and every server test
  checks the server's own output. A renamed key in a join reply passed both:
  the server's tests read the new name, the app's fakes still sent the old
  one, and only a walk found it.

  This test drives the REAL channels over three events made the way a host
  makes them (the gallery's "Use this template", with a time shape declared):
  a dated potluck, a weekly run club and a date poll. It captures what the app
  is sent – the join reply as host and as guest, a guest's RSVP, a host's tapped
  action, the home list – and writes each one, as it crosses the wire (JSON),
  to `../autogenesis_frontend/test/contract/`. Beside each reply sits `expect`:
  what the SERVER knows to be true, read from its own tables and functions and
  never from the reply. `test/contract_fixtures_test.dart` feeds each reply
  through the app's real handlers and checks what the app understood against
  `expect`. A key renamed on either side fails there.

  Here, it fails when the server's replies stop having the shape the app was
  last tested against – a key gone or new, a value that changed type. Then:

      $env:CONTRACT_WRITE="1"; mix test test/autogenesis_web/contract_fixtures_test.exs

  rewrites the files, and the app's contract test says whether the app still
  reads them. The page itself (`ast`, `state`, `initial_local`) is the page's
  business, not the wire's, so its insides are not compared here; the app
  test still draws it.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Repo, Rsvps, Sandbox}

  @dir Path.expand("../autogenesis_frontend/test/contract", File.cwd!())

  # A fixed day, years out, so the potluck's date, its labels and where the
  # rail puts it read the same on every regeneration and in every app run
  # until then. The series' next meeting cannot be pinned: it is the coming
  # Thursday, whenever the fixtures were made.
  @dated "2030-06-15"

  # What a device sends at join (DeviceLocale.joinFields).
  @device %{"locale" => "en-US", "timezone" => "America/New_York", "tz_offset" => -240}

  # Page content, not protocol: its insides are compared by the app test.
  @page_keys ~w(ast state initial_local)

  setup do
    # AUTO mode, like every channel test here: a join fans out across many
    # processes. Rows are made unique per run instead.
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  test "the replies the app reads have the shape the app was tested against" do
    stamp = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "contract-host-#{stamp}@example.com"})
    home = user_socket(owner)

    potluck = clone(home, "potluck", %{"lifecycle" => "dated", "param" => @dated})
    series = clone(home, "run-club", %{"lifecycle" => "recurring", "param" => "weekly:thu"})
    undecided = clone(home, "date-poll", %{"lifecycle" => "tbd", "param" => "dated"})

    assert potluck.lifecycle == "dated" and potluck.lifecycle_param == @dated
    assert series.lifecycle == "recurring" and series.lifecycle_param == "weekly:thu"
    assert undecided.lifecycle == "tbd"

    # ── The host opens the potluck, and adds a course ─────────────────────
    {:ok, host_join, host} = host_join(owner, potluck)

    ref =
      push(host, "dispatch_action", %{
        "action_id" => "add_course",
        "payload" => nil,
        "local_state" => %{"new_course" => "Desserts"},
        "dispatch_id" => "contract-#{stamp}"
      })

    assert_reply ref, :ok, add_course, 5_000

    # ── A guest opens the potluck from the link, names themselves, says yes ─
    {:ok, guest} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
    {:ok, guest_join, guest} = subscribe_and_join(guest, "build:#{potluck.id}", Map.put(@device, "share_token", potluck.share_token))
    ana = guest.assigns.guest_id
    assert is_binary(ana)

    assert_reply push(guest, "set_participant", %{"name" => "Ana", "email" => "ana-#{stamp}@example.com"}), :ok, _, 5_000
    assert_reply push(guest, "rsvp_set", %{"status" => "going"}), :ok, rsvp_going, 5_000

    # ── The host opens the series; a guest opens the date poll ───────────
    {:ok, series_join, _} = host_join(owner, series)

    {:ok, other} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
    {:ok, poll_join, other} = subscribe_and_join(other, "build:#{undecided.id}", Map.put(@device, "share_token", undecided.share_token))
    sam = other.assigns.guest_id

    # ── Home: the host's list, after all of the above ─────────────────────
    assert_reply push(home, "list_builds", %{}), :ok, home_list, 5_000

    # Everything below is read back from the server's own tables.
    potluck = Sandbox.get_build!(potluck.id)
    series = Sandbox.get_build!(series.id)
    undecided = Sandbox.get_build!(undecided.id)
    host_key = to_string(owner.id)

    fixtures = %{
      "join_host_dated" => %{
        "about" => "The host opens their dated potluck (build channel join reply).",
        "expect" => join_expect(potluck, host_key, owner: true, tier: "private"),
        "reply" => wire(host_join)
      },
      "join_guest_dated" => %{
        "about" => "A guest opens the potluck from its link, before giving a name.",
        "expect" => join_expect(potluck, ana, owner: false, tier: "external"),
        "reply" => wire(guest_join)
      },
      "rsvp_guest_going" => %{
        "about" => "That guest, named, taps Going (rsvp_set reply).",
        "expect" => %{
          "status" => Rsvps.get(potluck.id, ana).status,
          "going" => Rsvps.counts(potluck.id).going
        },
        "reply" => wire(rsvp_going)
      },
      "dispatch_host_add_course" => %{
        "about" => "The host adds a course from the page (dispatch_action reply).",
        "expect" => %{
          # The action's own words and fields, from the page that ran it.
          "toast" => get_in(AutogenesisWeb.BuildChannel.Support.decode_ast(potluck), ["actions", "add_course", "toast"]),
          "cleared" => "new_course",
          "course" => "Desserts",
          "courses" => length(AutogenesisWeb.BuildChannel.Writes.read_app_state(potluck.id, "internal")["courses"] || [])
        },
        "reply" => wire(add_course)
      },
      "join_host_series" => %{
        "about" => "The host opens their weekly run club.",
        "expect" => join_expect(series, host_key, owner: true, tier: "private"),
        "reply" => wire(series_join)
      },
      "join_guest_undecided" => %{
        "about" => "A guest opens a date poll – an event with no day yet.",
        "expect" => join_expect(undecided, sam, owner: false, tier: "external"),
        "reply" => wire(poll_join)
      },
      "home_list_builds" => %{
        "about" => "The host's home list (list_builds reply), all three events.",
        "expect" => %{
          "events" =>
            for b <- [potluck, series, undecided] do
              %{
                "id" => b.id,
                "title" => b.title,
                "lifecycle" => b.lifecycle,
                "lifecycle_param" => b.lifecycle_param,
                "lifecycle_next" => Autogenesis.Occurrence.next_iso(b),
                "lifecycle_label" => Autogenesis.Occurrence.label(b)
              }
            end
        },
        # By id: two events made in the same second come back in either
        # order, and the rail sorts for itself.
        "reply" => home_list |> wire() |> Map.update!("builds", &Enum.sort_by(&1, fn b -> b["id"] end))
      }
    }

    # Negative controls: a helper that rescued to an empty map would make
    # every expectation trivially true on the app's side.
    for name <- ~w(join_host_dated join_guest_dated join_host_series join_guest_undecided) do
      ev = fixtures[name]["expect"]["event"]
      assert is_map(ev) and ev["title"] not in [nil, ""], "#{name}: no event facts – EventContext.for_build rescued?"
    end

    assert fixtures["dispatch_host_add_course"]["expect"]["toast"] not in [nil, ""]
    assert fixtures["rsvp_guest_going"]["expect"]["status"] == "going"
    assert Map.new(fixtures["home_list_builds"]["reply"]["builds"],
             &{&1["id"], &1["offer_first_invite"]}) ==
             %{potluck.id => false, series.id => true, undecided.id => false}


    subs = %{
      people: %{owner.id => 7001},
      builds: %{potluck.id => 9001, series.id => 9002, undecided.id => 9003},
      strings: [
        {potluck.share_token, "share-potluck"},
        {series.share_token, "share-series"},
        {undecided.share_token, "share-poll"},
        {ana, "guest-ana"},
        {sam, "guest-sam"},
        {"contract-host-#{stamp}@example.com", "host@example.com"},
        {"ana-#{stamp}@example.com", "ana@example.com"},
        # The handle made from that address (the public URL carries it).
        {Autogenesis.Accounts.get_user(owner.id).username, "host"},
        {stamp, "stamp"}
      ]
    }

    # Across every file at once: the RSVP reply carries the potluck's block
    # ids (as map keys) with no page beside it to find them in.
    {nids, rows} = fixtures |> Enum.sort() |> Enum.map(&elem(&1, 1)) |> volatile({[], []})
    subs = Map.update!(subs, :strings, &(&1 ++ Enum.to_list(stand_ins(nids, "nid")) ++ Enum.to_list(stand_ins(rows, "row"))))

    fixtures = Map.new(fixtures, fn {name, f} -> {name, normalize(f, subs)} end)

    if System.get_env("CONTRACT_WRITE") == "1" do
      File.mkdir_p!(@dir)

      for {name, f} <- fixtures do
        File.write!(Path.join(@dir, "#{name}.json"), Jason.encode!(ordered(f), pretty: true) <> "\n")
      end
    else
      problems =
        for {name, f} <- Enum.sort(fixtures),
            problem <- compare(name, f),
            do: problem

      assert problems == [],
             """
             The server's replies no longer match what the app was tested against:

               #{Enum.join(problems, "\n  ")}

             If the change is meant, rewrite the fixtures and run the app's half:

               $env:CONTRACT_WRITE="1"; mix test test/autogenesis_web/contract_fixtures_test.exs
               (in autogenesis_frontend) flutter test test/contract_fixtures_test.dart
             """
    end
  end

  # ── Sockets ──────────────────────────────────────────────────────────────

  defp user_socket(owner) do
    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{owner.id}", %{user_id: owner.id})
      |> subscribe_and_join(AutogenesisWeb.UserChannel, "user:#{owner.id}", @device)

    socket
  end

  defp host_join(owner, build) do
    AutogenesisWeb.UserSocket
    |> socket("user_socket:#{owner.id}", %{user_id: owner.id})
    |> subscribe_and_join(AutogenesisWeb.BuildChannel, "build:#{build.id}", @device)
  end

  # "Use this template", the gallery lane, with its time shape declared.
  defp clone(home, slug, time_shape) do
    ref = push(home, "clone_template_to_build", %{"slug" => slug, "door" => "gallery", "time_shape" => time_shape})
    assert_reply ref, :ok, %{"build" => %{"id" => id}}, 5_000
    Sandbox.get_build!(id)
  end

  # ── What the server knows, for the app to agree with ─────────────────────

  defp join_expect(build, viewer_key, owner: owner?, tier: tier) do
    %{
      "title" => build.title,
      "is_owner" => owner?,
      "viewer_tier" => tier,
      # `$context.event` as the server resolves it for this viewer on every
      # dispatch – the app builds its own from the join reply.
      "event" => Autogenesis.EventContext.for_build(build, viewer_key)
    }
  end

  # ── The wire ─────────────────────────────────────────────────────────────

  # Exactly what the socket serializer sends: atoms, structs and dates as JSON.
  defp wire(reply), do: reply |> Jason.encode!() |> Jason.decode!()

  # Run-specific ids, tokens and addresses become fixed stand-ins, so a
  # regenerated file differs only where the server's answer did. Block ids
  # (`nid`, stamped fresh on every materialize) and row ids are numbered in
  # the order they first appear; some of them are map KEYS
  # (`build.section_roles`), which the shape check would otherwise read as
  # keys gone and keys new on every run.
  test "fixture identifiers preserve literal field names on a fresh database" do
    subs = %{people: %{4 => 7001}, builds: %{4 => 9003}, strings: [{"fixture-token", "fixed"}]}
    fixture = %{"flyer_a4_filename" => "/builds/4/flyer-a4", "id" => 4, "capacity" => 4,
                "owner_id" => 4, "$members" => %{"4" => "host"}}
    assert normalize(fixture, subs) ==
             %{"flyer_a4_filename" => "/builds/9003/flyer-a4", "id" => 9003, "capacity" => 4,
               "owner_id" => 7001, "$members" => %{"7001" => "host"}}
  end

  defp normalize(fixture, subs) do
    strings = subs.strings |> Map.new() |> Map.reject(fn {from, _} -> not is_binary(from) or from == "" end)

    # One alternation, longest first, so nothing is replaced twice and a
    # stand-in is never taken for another run's value.
    strings_re = strings |> Map.keys() |> Enum.sort_by(&(-String.length(&1))) |> Enum.map_join("|", &Regex.escape/1) |> Regex.compile!()
    swap(fixture, Map.merge(subs, %{strings: strings, strings_re: strings_re}))
  end

  defp swap(term, s) when is_map(term) do
    Map.new(term, fn
      {"$members", members} when is_map(members) ->
        {"$members", Map.new(members, fn {k, v} -> {stand_in_id(k, s.people), swap(v, s)} end)}
      {k, v} when k in ["owner_id", "caller_id", "created_by", "user_id"] ->
        {k, stand_in_id(swap(v, s), s.people)}
      {k, v} when k in ["id", "event_id", "build_id"] and is_integer(v) ->
        {k, stand_in_id(v, s.builds)}
      {k, v} ->
        {swap(k, s), swap(v, s)}
    end)
  end

  defp swap(term, s) when is_list(term), do: Enum.map(term, &swap(&1, s))

  defp swap(str, s) when is_binary(str) do
    # Fixture URLs and guest identities must never distribute signed tokens.
    str = Regex.replace(~r/SFMyNTY\.[A-Za-z0-9_=-]+\.[A-Za-z0-9_=-]+/, str, "synthetic-fixture-token")
    str = Regex.replace(s.strings_re, str, &Map.fetch!(s.strings, &1))
    Regex.replace(~r{(/builds/|build:)([0-9]+)\b}, str, fn _, prefix, id ->
      prefix <> stand_in_id(id, s.builds)
    end)
  end

  defp swap(other, _), do: other

  defp stand_in_id(value, ids) when is_integer(value), do: Map.get(ids, value, value)
  defp stand_in_id(value, ids) when is_binary(value) do
    case Integer.parse(value) do
      {id, ""} -> to_string(Map.get(ids, id, id))
      _ -> value
    end
  end
  defp stand_in_id(value, _), do: value

  @uuid ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/

  # Walked with sorted keys, so the same page numbers the same way every run.
  defp volatile(map, acc) when is_map(map) do
    map
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.reduce(acc, fn
      {"nid", v}, {nids, rows} when is_binary(v) -> {[v | nids], rows}
      {_, v}, acc -> volatile(v, acc)
    end)
  end

  defp volatile(list, acc) when is_list(list), do: Enum.reduce(list, acc, &volatile/2)
  defp volatile(str, {nids, rows}) when is_binary(str), do: if(str =~ @uuid, do: {nids, [str | rows]}, else: {nids, rows})
  defp volatile(_, acc), do: acc

  defp stand_ins(found, prefix) do
    found
    |> Enum.reverse()
    |> Enum.uniq()
    |> Enum.with_index(1)
    |> Map.new(fn {v, i} -> {v, "#{prefix}#{String.pad_leading(to_string(i), 3, "0")}"} end)
  end

  defp ordered(map) when is_map(map),
    do: map |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(fn {k, v} -> {k, ordered(v)} end) |> Jason.OrderedObject.new()

  defp ordered(list) when is_list(list), do: Enum.map(list, &ordered/1)
  defp ordered(other), do: other

  # ── Shape ────────────────────────────────────────────────────────────────

  defp compare(name, fresh) do
    path = Path.join(@dir, "#{name}.json")

    case File.read(path) do
      {:ok, body} -> diff(Jason.decode!(body), fresh, name)
      {:error, _} -> ["#{name}: no fixture at #{path}"]
    end
  end

  defp diff(old, new, path) when is_map(old) and is_map(new) do
    gone = for k <- Map.keys(old), not Map.has_key?(new, k), do: "#{path}.#{k} is gone"
    added = for k <- Map.keys(new), not Map.has_key?(old, k), do: "#{path}.#{k} is new"

    inner =
      for k <- Map.keys(old), Map.has_key?(new, k), k not in @page_keys, problem <- diff(old[k], new[k], "#{path}.#{k}"),
        do: problem

    Enum.sort(gone ++ added) ++ inner
  end

  # Lists in the protocol hold one kind of thing: the first of each stands
  # for the rest, and how many there are is the data's business.
  defp diff([o | _], [n | _], path), do: diff(o, n, "#{path}[0]")
  defp diff(old, new, _path) when is_list(old) and is_list(new), do: []

  # A value that is sometimes absent (nil) is not a change of shape.
  defp diff(nil, _, _), do: []
  defp diff(_, nil, _), do: []

  defp diff(old, new, path) do
    if kind(old) == kind(new), do: [], else: ["#{path} was #{kind(old)}, now #{kind(new)}"]
  end

  defp kind(v) when is_boolean(v), do: "a boolean"
  defp kind(v) when is_number(v), do: "a number"
  defp kind(v) when is_binary(v), do: "a string"
  defp kind(v) when is_map(v), do: "a map"
  defp kind(v) when is_list(v), do: "a list"
end
