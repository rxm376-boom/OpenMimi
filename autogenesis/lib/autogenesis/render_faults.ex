defmodule Autogenesis.RenderFaults do
  @moduledoc """
  A SECTION OF THE EVENT IS NOT DRAWING, AND ONLY THE HOST CAN FIX IT
  (UX-AUDIT-7 M4).

  The renderer already catches this well. A node that throws draws "This
  section hit a snag – the rest of the event is fine", an unknown component
  draws nothing, and either way the page survives. Every such problem is
  reported once per page as a `render_failed` funnel row carrying the
  component, the kind of failure, the error's type, the node path and whether
  the viewer was owner, member or guest.

  And then nothing read it. No watcher, no brief fact, no desk row. The host –
  the only person who can act on it – was the only person not told, and they
  are also the least likely to notice, because half these failures depend on
  the viewer or on data that arrives later and the host's own copy renders
  fine. Mimi's whole proposition is that the host has a developer; the
  developer was watching a table nobody read. The event page is also what every
  message drives traffic to, so a broken section is paid for on every send.

  ## What counts

  NON-OWNER VIEWERS ONLY. An owner hitting a snag is looking at their own page
  and can see it; the finding is about the guest's device.

  TWO SESSIONS, NOT ONE. One flaky device is not a fault, and a row raised on a
  single report would cost a host an afternoon chasing somebody's browser.
  Two distinct client sessions (or two viewers) is real.

  SINCE THE PAGE LAST CHANGED. A fault the host has already fixed must not sit
  on the desk for a fortnight, and nothing records a SUCCESSFUL render to clear
  it against. So the window opens at `builds.updated_at`: publish a change and
  every earlier report stops counting, and if the section is still broken the
  next viewer says so. Any other write to the build row has the same effect,
  which is conservative in the right direction – the row disappears and comes
  back, rather than persisting after a fix.

  Capped at a fortnight regardless, because a page nobody has opened since
  August is not news.
  """

  import Ecto.Query

  alias Autogenesis.Repo

  # A page reports each problem once per view, so this is a generous ceiling on
  # a fortnight of a busy event and a hard stop on a pathological one.
  @max_rows 500
  @window_days 14

  # One flaky device is not a fault.
  @min_sessions 2

  @doc """
  The sections of this event that are not drawing for other people, worst
  first: `[%{component:, path:, kind:, sessions:, reports:, last_at:}]`.

  Empty for the overwhelming majority of events, at the cost of one indexed
  read. `build` may be the struct (free) or an id.
  """
  def open_for_hosts(build) do
    build = if is_integer(build), do: Autogenesis.Sandbox.get_build(build), else: build

    with %{id: id} <- build,
         %DateTime{} = since <- window_from(build) do
      from(f in "funnel_events",
        where: f.build_id == ^id and f.event == "render_failed" and f.at >= ^since,
        select: %{props: f.props, session: f.client_session_id, at: f.at},
        order_by: [desc: f.at],
        limit: @max_rows
      )
      |> Repo.all()
      |> Enum.reject(&owner_view?/1)
      |> Enum.group_by(&group_key/1)
      |> Enum.map(&summarise/1)
      |> Enum.filter(&real?/1)
      |> Enum.sort_by(&{-&1.sessions, -&1.reports})
    else
      _ -> []
    end
  rescue
    _ -> []
  end

  # The later of "since the page last changed" and "the last fortnight".
  defp window_from(%{updated_at: %DateTime{} = at}) do
    floor = DateTime.add(DateTime.utc_now(), -@window_days, :day)
    if DateTime.compare(at, floor) == :gt, do: at, else: floor
  end

  defp window_from(%{updated_at: %NaiveDateTime{} = at}) do
    case DateTime.from_naive(at, "Etc/UTC") do
      {:ok, dt} -> window_from(%{updated_at: dt})
      _ -> window_from(%{})
    end
  end

  defp window_from(_), do: DateTime.add(DateTime.utc_now(), -@window_days, :day)

  defp owner_view?(%{props: %{"viewer" => "owner"}}), do: true
  defp owner_view?(_), do: false

  # One row per NODE, not per error: the same broken schedule reported by four
  # people is one thing to fix, and the host reads it as one.
  defp group_key(%{props: props}) when is_map(props),
    do: {props["component"] || "a section", props["path"] || "", props["kind"] || "crash"}

  defp group_key(_), do: {"a section", "", "crash"}

  # Two sessions is the rule. A client old enough to send no session id at all
  # falls back to three reports, which is three separate page views – weaker
  # evidence of two people, and still not one device having one bad afternoon.
  defp real?(%{sessions: s}) when s >= @min_sessions, do: true
  defp real?(%{sessions: 0, reports: r}) when r >= 3, do: true
  defp real?(_), do: false

  defp summarise({{component, path, kind}, rows}) do
    %{
      component: component,
      path: path,
      kind: kind,
      reports: length(rows),
      sessions: rows |> Enum.map(& &1.session) |> Enum.reject(&is_nil/1) |> Enum.uniq() |> length(),
      # The query is newest-first and `group_by/2` keeps the order inside each
      # group, so this is the latest without comparing two timestamps whose
      # types depend on the column (`Enum.max(DateTime, …)` raises on a naive
      # one, and this reads a table no schema describes).
      last_at: rows |> List.first() |> then(&(&1 && &1.at))
    }
  end
end
