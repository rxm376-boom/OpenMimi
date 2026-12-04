defmodule AutogenesisWeb.BuildChannel.Preview do
  @moduledoc """
  UX-AUDIT-6 M5 — "AS A GUEST": the host sees their event exactly as a guest
  does, because it IS a guest's copy.

  The phase tabs promised "What a guest sees" and drew the host's own copy:
  the full address, every name, Close RSVPs and the approvals – precisely the
  things a host with privacy settings wants to check. A second, client-side
  rendering of "what a guest would see" would drift from the real one the
  first time a gate changed, so there is none. The host's app opens the
  event through the ordinary GUEST join, on a throwaway socket, carrying a
  short-lived pass the host's own channel signed (`grant/3`). The server
  gates that join through every rule a guest's copy goes through, then:

    * nothing is written – every message but a short list of reads is
      refused (`blocked?/1`), and no join, name or funnel row is recorded;
    * the viewer is `preview:new` (nobody has answered anything) or
      `preview:going` ("after they say Going"), which the gates read as an
      answered, let-in guest (`GuestPrivacy`, `Channel`, the RSVP card's own
      answer) – never as a real person.

  OFFERED ONLY WHEN THE VIEWS DIFFER (owner, Sep 19 2026: a view that is the
  same most of the time taxes the UI). `differences/1` says why a guest's copy
  is not the host's; with none, the tabs show no switch.
  """

  alias Autogenesis.Sandbox

  @salt "guest preview v1"
  @max_age 600
  @modes ~w(new going)

  # Reads a page makes while it paints. Everything else is refused – funnel
  # rows included (`track_event`): a host looking is not a guest arriving.
  @reads ~w(list_messages list_members collection_query fetch_data set_active_surface host_follow)

  def modes, do: @modes

  @doc """
  A pass for one preview join of `build_id`, as `mode` – the host's own
  channel signs it. `edited?` (ONE-PANEL-PLAN §5): opened from the panel, so
  the join draws the host's unsaved changes (`event_for/2`, `with_edited_page/3`).
  """
  def grant(build_id, mode, edited? \\ false) when mode in @modes,
    do: Phoenix.Token.sign(AutogenesisWeb.Endpoint, @salt, %{"b" => build_id, "m" => mode, "e" => edited? == true})

  @doc "The preview this join asked for, verified against the event: a mode, or nil."
  def mode_for(build_id, %{"preview" => token}) when is_binary(token) do
    case Phoenix.Token.verify(AutogenesisWeb.Endpoint, @salt, token, max_age: @max_age) do
      {:ok, %{"b" => ^build_id, "m" => mode}} when mode in @modes -> mode
      _ -> nil
    end
  end

  def mode_for(_, _), do: nil

  @doc "Was this pass signed for the host's unsaved changes?"
  def edited?(build_id, %{"preview" => token}) when is_binary(token) do
    case Phoenix.Token.verify(AutogenesisWeb.Endpoint, @salt, token, max_age: @max_age) do
      {:ok, %{"b" => ^build_id, "e" => true}} -> true
      _ -> false
    end
  end

  def edited?(_, _), do: false

  @doc """
  The event a preview join is drawn from: the saved row, or – for a pass
  signed from the panel – the row with the unsaved look and settings laid
  over it (`StagedSettings.preview/2`). The PAGE stays the saved one here, so
  the join's mount runs against what guests really have and writes nothing
  of the draft's; `with_edited_page/3` swaps the page in afterwards.
  """
  def event_for(build_id, params) do
    build = Sandbox.get_build!(build_id)

    if edited?(build_id, params) do
      build
      |> AutogenesisWeb.BuildChannel.Hosting.with_staged_look()
      |> AutogenesisWeb.BuildChannel.StagedSettings.preview(Autogenesis.Builds.Draft.get(build_id))
    else
      build
    end
  end

  @doc """
  The draft's page over a preview join's payload – its tree, and its words
  over the state – exactly as an editing screen is shown it
  (`Support.draft_view_state/3`). Untouched for any other join.
  """
  def with_edited_page(payload, build, %{} = params) do
    with true <- edited?(build.id, params),
         draft when is_map(draft) <- Autogenesis.Builds.Draft.get(build.id),
         json when is_binary(json) <- Autogenesis.Builds.Draft.ast_json(draft),
         ast when is_map(ast) and map_size(ast) > 0 <- AutogenesisWeb.BuildChannel.Support.decode_raw_ast(json) do
      payload
      |> Map.put(:ast, ast)
      |> Map.update(:state, %{}, &AutogenesisWeb.BuildChannel.Support.draft_view_state(&1, draft, ast))
      |> with_draft_ground(build, ast)
    else
      _ -> payload
    end
  rescue
    _ -> payload
  end

  def with_edited_page(payload, _build, _params), do: payload

  # The page ground follows the draft's theme, as the editing screen's does
  # (`Editing.draft_ground/2`). The serialized event carried the SAVED
  # page's ground, so a host who switched to dark mode and opened Guest view
  # got the dark page's light text on the light page's ground – unreadable
  # (walk, Oct 1 2026).
  defp with_draft_ground(%{build: %{} = detail} = payload, build, ast),
    do: %{payload | build: Map.put(detail, "ground", AutogenesisWeb.BuildChannel.Editing.draft_ground(build, ast))}

  defp with_draft_ground(payload, _build, _ast), do: payload

  @doc "The viewer key a preview stands in as."
  def viewer_key(mode) when mode in @modes, do: "preview:" <> mode

  @doc "Is this key a preview's stand-in, and the answered one?"
  def going?("preview:going"), do: true
  def going?(_), do: false

  def preview?("preview:" <> _), do: true
  def preview?(_), do: false

  @doc "May a preview socket send this? Only the reads a page paints with."
  def blocked?(event), do: event not in @reads

  @doc """
  WHY a guest's copy differs from the host's, in the host's words – `[]` when
  it does not (the tabs then show no switch):

    * the address or the join link waits (a gate, or a reveal);
    * the guest list is kept back;
    * the page has parts only hosts see;
    * the RSVP asks guests questions (their Going step differs from the host's
      card, which has none of it).
  """
  #
  # Cheap on purpose – it rides every event detail the host is sent – so it
  # reads the settings and scans the page's text rather than decoding it.
  def differences(%Sandbox.Build{} = build) do
    raw = build.raw_code || ""

    [
      (Map.get(build, :guest_privacy) not in [nil, "open"] or is_binary(Map.get(build, :reveal_at))) &&
        "The address waits until guests answer",
      Autogenesis.GuestPrivacy.list_level(build) != "open" && "Who's coming is kept back",
      (String.contains?(raw, "$context.is_host") or String.contains?(raw, "$context.is_owner") or
         String.contains?(raw, "\"host_only\":true")) && "Some parts are for hosts only",
      String.contains?(raw, "\"asks\"") && "Guests answer your questions when they say Going"
    ]
    |> Enum.filter(&is_binary/1)
  rescue
    _ -> []
  end

  def differences(_), do: []
end
