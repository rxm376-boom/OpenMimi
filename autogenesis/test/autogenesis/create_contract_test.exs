defmodule Autogenesis.CreateContractTest do
  @moduledoc """
  THE CREATE SHEET AND THE CHANNEL HAVE TO AGREE.

  A create-page declaration crosses client -> channel whitelist -> build row,
  and the whitelist is a hand-kept list. When the WHERE section gained its
  outdoors/indoors chips the list was not widened, so `setting` was sent by
  every create and dropped by the channel — the host declared it, intake's
  guess overrode it, and nothing anywhere reported an error. `setting` is in
  `Build.details_fields/0` and the details changeset validates it, so it was
  never a design line; it was an omission that nothing could see.

  This reads both files rather than the prose about them. From outside, a
  dropped key and a delivered one look identical.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.GuestPrivacy
  alias Autogenesis.Sandbox.Build

  @create_dialog "../autogenesis_frontend/lib/ui/create_app_dialog.dart"
  @channel_service "../autogenesis_frontend/lib/services/user_channel_service.dart"
  @user_channel "lib/autogenesis_web/channels/user_channel.ex"
  @rsvps "lib/autogenesis/rsvps.ex"
  @renderer "../autogenesis_frontend/lib/renderer/ast_renderer.dart"

  # Every key the create sheet's _detailsPayload can put on the map.
  defp declared_detail_keys do
    src = Autogenesis.SourceText.read!(@create_dialog)
    [_, body] = Regex.run(~r/get _detailsPayload \{(.*?)\n  \}/s, src)

    Regex.scan(~r/m\['([a-z_]+)'\]\s*=/, body)
    |> Enum.map(fn [_, k] -> k end)
    |> Enum.uniq()
  end

  defp whitelisted_detail_keys do
    src = Autogenesis.SourceText.read!(@user_channel)
    [_, list] = Regex.run(~r/@details_keys ~w\(([^)]*)\)/, src)
    String.split(list, ~r/\s+/, trim: true)
  end

  defp channel_src, do: Autogenesis.SourceText.read!(@user_channel)

  # One handler clause, sliced out of the source: from its own `def` to the
  # next one. Reading the BODY is the point — a call in the right module that
  # never runs in this handler would satisfy a whole-file grep.
  #
  # MATCHED BY REGEX, not by a literal, because a clause head long enough for
  # the formatter to wrap it puts a newline between `handle_in(` and the event
  # name — which `create_past_event` does. A slicer that only finds the
  # one-line spelling raises `:nomatch` on a handler that is perfectly fine.
  defp handler_clause(name) do
    src = channel_src()

    [{start, _} | _] =
      Regex.run(~r/def handle_in\(\s*"#{name}",/, src, return: :index) ||
        flunk("no handle_in clause for #{name} — the slicer's anchor has drifted")

    rest = binary_part(src, start, byte_size(src) - start)

    case :binary.match(rest, "\n  def ") do
      {stop, _} -> binary_part(rest, 0, stop)
      :nomatch -> rest
    end
  end

  # THE DOOR'S WHOLE PATH: its own clause, plus the body of any private helper
  # that clause delegates to.
  #
  # PAST-PLAN: the two clone doors (the gallery's and the past-event door's)
  # now go through ONE `clone_to_build/5`, which is strictly stronger than the
  # duplicated bodies this file was written against — they cannot drift at all
  # any more. But a test that reads only the clause saw the shared calls
  # VANISH and reported the invariant broken, which is the reverse of the
  # truth. So the read follows the delegation, ONE level, and only into
  # helpers that really exist in this module.
  #
  # ONE-PANEL-PLAN §4: `set_build_facts` is split into two public halves
  # (`check_build_facts/3`, `apply_build_facts/4`) so the event channel can
  # hold the write for Save, and it calls them inside a `with` rather than at
  # the start of a line – so the read follows any call in the clause to a
  # helper this module defines, public or private (never another handler).
  defp handler_body(name) do
    clause = handler_clause(name)
    src = channel_src()

    delegated =
      ~r/(?<![.\w])([a-z_][a-zA-Z0-9_]*)\(/
      |> Regex.scan(clause)
      |> Enum.map(fn [_, fun] -> fun end)
      |> Enum.uniq()
      |> Enum.reject(&(&1 in ~w(handle_in handle_info)))
      |> Enum.filter(&Regex.match?(~r/\n  defp? #{&1}\(/, src))
      |> Enum.map_join("\n", &private_body/1)

    clause <> "\n" <> delegated
  end

  defp private_body(name) do
    src = channel_src()

    case Regex.run(~r/\n  defp? #{name}\(/, src, return: :index) do
      [{start, _} | _] ->
        rest = binary_part(src, start + 1, byte_size(src) - start - 1)

        case :binary.match(rest, "\n  def") do
          {stop, _} -> binary_part(rest, 0, stop)
          :nomatch -> rest
        end

      _ ->
        ""
    end
  end

  # The params keys `declared_facts/1` reads: the contract both doors satisfy.
  defp declared_fact_keys do
    [_, body] = Regex.run(~r/defp declared_facts\(params\) do(.*?)\n  end/s, channel_src())

    Regex.scan(~r/params\["([a-z_]+)"\]/, body)
    |> Enum.map(fn [_, k] -> k end)
    |> Enum.uniq()
    |> Enum.sort()
  end

  describe "the create sheet and the channel whitelist" do
    @tag :skip_without_frontend
    test "every key create can send is a key the channel accepts" do
      if File.exists?(@create_dialog) do
        sent = declared_detail_keys()
        taken = whitelisted_detail_keys()

        assert sent != [], "the _detailsPayload scan found nothing — the regex has drifted"

        dropped = sent -- taken

        assert dropped == [],
               "the create sheet sends #{inspect(dropped)} and the channel drops them. " <>
                 "Either widen @details_keys or stop sending them — a declaration " <>
                 "the host makes and the server discards is invisible from both ends."
      end
    end

    test "and every accepted key is one the build row actually has" do
      extra = whitelisted_detail_keys() -- Enum.map(Build.details_fields(), &to_string/1)
      assert extra == [], "the channel accepts #{inspect(extra)}, which details_changeset drops"
    end

    test "setting specifically, because it was the one that was lost" do
      assert "setting" in whitelisted_detail_keys()
      assert :setting in Build.details_fields()
    end
  end

  # THE SECOND DOOR.
  #
  # The gallery lane used to take the slug and nothing else, so an event made
  # from a template had no date, no time, no place, no capacity, no cost, no
  # RSVP deadline and no audience rung — while the prompt lane collected every
  # one of them. Now both doors ask, and the whole reason they share
  # `declared_facts/1` is this file's own lesson: a second hand-kept list is a
  # second place for a declaration to be silently dropped.
  describe "the gallery clone door" do
    test "one whitelist, and both doors go through it" do
      src = channel_src()

      assert length(Regex.scan(~r/defp declared_facts\(/, src)) == 1,
             "declared_facts/1 is the whitelist; a second definition is a second contract"

      # FOUR doors now (PAST-PLAN added the past-event one, CREATE-PLAN the
      # wait screen's confirm), and all of them have to reach the same
      # whitelist — read through the delegation, so this stays true whether a
      # door's body is inline or factored out.
      for door <- [
            "create_build",
            "clone_template_to_build",
            "create_past_event",
            "set_build_facts"
          ] do
        assert handler_body(door) =~ "declared_facts(params)",
               "#{door} does not read the shared whitelist, so its declarations " <>
                 "can drift from the other doors' without any test noticing"
      end
    end

    # THE NEGATIVE CONTROL ON THE ANCHOR, because the assertions above now
    # depend on a delegation being FOLLOWED: if `private_body/1` silently
    # stopped finding anything, every one of them would fail for a reason that
    # has nothing to do with the contract. This says the follow really fired.
    test "the delegation is actually followed" do
      clause = handler_clause("clone_template_to_build")
      whole = handler_body("clone_template_to_build")

      assert byte_size(whole) > byte_size(clause) + 1,
             "the clone door delegates its body to a private helper and the " <>
               "reader did not follow it — every assertion in this describe " <>
               "block is now passing or failing for the wrong reason"

      assert whole =~ "Sandbox.clone_template_to_build("
    end

    test "the clone applies them through the one writer, after the template's own shape" do
      body = handler_body("clone_template_to_build")

      assert body =~ "Builds.apply_creation_declarations("

      # ORDER IS THE RULE: the clone carries the template's archetype and its
      # tbd/ongoing lifecycle first, and the host's answer has to beat the
      # envelope's when the two disagree.
      {clone_at, _} = :binary.match(body, "Sandbox.clone_template_to_build(")
      {apply_at, _} = :binary.match(body, "Builds.apply_creation_declarations(")
      assert clone_at < apply_at
    end

    @tag :skip_without_frontend
    test "and the clone push sends every key that whitelist reads" do
      if File.exists?(@channel_service) do
        src = Autogenesis.SourceText.read!(@channel_service)
        # The method's own closing brace is `\n  }\n`. NOT `\n  }` alone: this
        # signature's named parameters close with `  }) async {`, which is the
        # same two-space brace and swallowed the whole body on the first try.
        [_, body] = Regex.run(~r/Future<Build> cloneTemplate\((.*?)\n  \}\n/s, src)

        sent =
          Regex.scan(~r/payload\['([a-z_]+)'\]\s*=/, body)
          |> Enum.map(fn [_, k] -> k end)
          |> Enum.uniq()
          |> Enum.sort()

        assert sent != [], "the cloneTemplate scan found nothing — the regex has drifted"

        missing = declared_fact_keys() -- sent

        assert missing == [],
               "the clone door's whitelist reads #{inspect(missing)} and the client " <>
                 "never sends them. Either send them or stop reading them — this is " <>
                 "exactly the shape `setting` was lost in."

        # And the other direction, because a key SENT and never read is the
        # same defect seen from the client's end. `title` is the one key that
        # is clone-only by design: on the prompt lane the title comes back
        # from generation, so it is not a declared fact both doors share.
        # `door` is the other: which way in (the gallery or a rail
        # suggestion), for the funnel.
        unread = sent -- (declared_fact_keys() ++ ["title", "door"])

        assert unread == [],
               "the clone push sends #{inspect(unread)} and nothing reads them"

        assert handler_body("clone_template_to_build") =~ ~s(params["title"]),
               "the client sends a name and the handler never reads it"

        assert handler_body("clone_template_to_build") =~ ~s(params["door"]),
               "the client says which way in and the handler never reads it"
      end
    end
  end

  describe "the locked guest list says what would actually unlock it" do
    # It read the ADDRESS gate to explain the LIST gate, so an event that
    # shows everyone the address and keeps its guest list to the hosts told
    # guests "who's going shows once you RSVP" — which was never going to
    # happen, whatever they did.
    test "list_level resolves the list gate, not the address gate" do
      assert GuestPrivacy.list_level(%Build{guest_privacy: "open", guest_list: "hosts"}) == "hosts"
      assert GuestPrivacy.list_level(%Build{guest_privacy: "rsvp", guest_list: "open"}) == "open"
    end

    test "and NULL still follows the address gate, which is what an old event means" do
      assert GuestPrivacy.list_level(%Build{guest_privacy: "rsvp", guest_list: nil}) == "rsvp"
      assert GuestPrivacy.list_level(%Build{guest_privacy: nil, guest_list: nil}) == "open"
      assert GuestPrivacy.list_level(%Build{guest_privacy: "approval", guest_list: ""}) == "approval"
    end

    test "the payload carries it and the renderer reads it" do
      assert Autogenesis.SourceText.read!(@rsvps) =~ "\"list_level\" => Autogenesis.GuestPrivacy.list_level(build)"

      if File.exists?(@renderer) do
        src = Autogenesis.SourceText.read!(@renderer)
        assert src =~ "listLevel"
        assert src =~ "rsvp['list_level']"
        # The whole point: the line no longer branches on the address gate.
        refute src =~ "widget.privacy == 'approval'"
      end
    end
  end
  # THE FOURTH DOOR — CREATE-PLAN §3.
  #
  # The create sheet asks for a sentence now, so almost every fact about an
  # event is set from the wait screen while the page is still building. That
  # makes this door as load-bearing as create itself, and it is the one most
  # likely to be "just quickly" given a field of its own.
  describe "the wait screen's confirm door" do
    test "it writes through the shared creation writer, not its own" do
      body = handler_body("set_build_facts")

      assert body =~ "Builds.apply_creation_declarations(",
             "the confirm must reach the same writer create and the clone use"

      refute body =~ "Sandbox.set_event_details(",
             "a direct details write here is a second creation path, which is " <>
               "how the doors come to disagree about what a declaration means"
    end

    # Any host since Oct 2 2026 (the event's name, When, Where and Who are not
    # the owner's – UX-AUDIT-12 H3); the team and the currency's device stay
    # the owner's. The behaviour: cohost_page_test "the event's facts".
    test "it takes any host, with the owner's own facts kept the owner's" do
      body = handler_body("set_build_facts")

      assert body =~ "Sandbox.host?(build, user_id)",
             "the door must pin the caller to the event's hosts"

      assert body =~ "owner_only_facts(params, build, user_id)",
             "a co-host's call must lose what stays the owner's"
    end

    test "a place merges rather than replaces, so a name cannot drop an address" do
      src = channel_src()

      assert src =~ "defp merge_place(",
             "location is a map column and a details write replaces it whole"

      assert handler_body("set_build_facts") =~ "merge_place(params",
             "the merge has to happen before the whitelist sees the params"
    end

    # "link" writes NOTHING on the create path (the row is already there) and
    # therefore has to write something HERE, or a host who goes invite-only and
    # changes their mind is stuck. The asymmetry is deliberate and this is what
    # keeps it deliberate.
    test "coming back from invite-only actually writes" do
      src = channel_src()

      assert src =~ "defp relink(\"link\", build, user_id) do",
             "the confirm must be able to put the rung back to link"

      assert handler_body("set_build_facts") =~ "relink(params[\"audience\"]",
             "…and the door must call it"
    end
  end
end
