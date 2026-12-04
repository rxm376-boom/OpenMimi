defmodule AutogenesisWeb.Robots do
  @moduledoc """
  WHAT A SEARCH ENGINE MAY KEEP (UX-AUDIT-4 L1, Sep 19 2026).

  "Anyone with the link" means the people the host sends it to, not the
  internet. But the edge sends Google and Bing to an event's share page on
  purpose – that is how a link unfurls as a card – and the page carried the
  title, the date, the picture and "12 going" with nothing telling a search
  engine to leave it out. A child's birthday posted once in a public group
  could turn up in search under the host's name.

  ## The rule – written here and nowhere else

  An event may be indexed only when the host put it on their public page:
  anyone with the link AND shown to everyone (`share_with` "everyone",
  PUBLIC-PAGE-PLAN), not called off (it comes off the page then too), and the
  page itself switched on (`PublicPages.on?/1`, Sep 27 2026 – an "Everyone"
  event whose host turned the page off is on no page). See `indexable?/1`.
  Everything else an event door answers says `noindex`.

  ## Default deny

  This module is also a plug, run by the router's `:crawler` pipeline over
  every share, card, calendar, poster and page door. It puts
  `x-robots-tag: noindex` on the answer FIRST, and a door lifts it only for
  what the rule allows (`for_event/2`, `allow/1`). A door somebody adds later
  is kept out of search until it opts in, which is the direction to fail in.

  The HTML `<meta name="robots">` tag is READ OFF that header (`meta/1`), so
  the page and the header cannot disagree.

  ## What stays in search, on purpose

    * the host's public page, `mimi.example/<handle>` – finding it is its
      job, and the public memories it carries with it;
    * an everyone event's own card;
    * the website embeds, as part of the HOST'S site: `noindex,
      indexifembedded` keeps the bare frame out of results while letting a
      search engine read it inside the page that embeds it.

  Link previews are untouched: messaging apps' unfurlers do not read robots
  directives, and every Open Graph tag is still there.
  """

  import Plug.Conn

  @header "x-robots-tag"
  @noindex "noindex"
  @embed "noindex, indexifembedded"

  @behaviour Plug

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts), do: deny(conn)

  @doc "THE RULE: may a search engine keep this event?"
  def indexable?(%{} = build) do
    Map.get(build, :visibility) == "link" and Map.get(build, :share_with) == "everyone" and
      is_nil(Map.get(build, :cancelled_at)) and Autogenesis.PublicPages.on?(Map.get(build, :owner_id))
  end

  def indexable?(_), do: false

  @doc "The answer for one event: indexable when the rule says so, else noindex."
  def for_event(conn, build), do: if(indexable?(build), do: allow(conn), else: deny(conn))

  @doc "Lift the default: this answer may be indexed."
  def allow(conn), do: delete_resp_header(conn, @header)

  @doc "Keep this answer out of search."
  def deny(conn), do: put_resp_header(conn, @header, @noindex)

  @doc "A website embed: out of search on its own, readable inside the host's page."
  def embedded(conn), do: put_resp_header(conn, @header, @embed)

  @doc "The embed directive, for the frame's own `<meta>`."
  def embed_directive, do: @embed

  @doc """
  The `<meta name="robots">` tag matching the answer's header, or "" when the
  answer may be indexed.
  """
  def meta(conn) do
    case get_resp_header(conn, @header) do
      [value | _] -> ~s(<meta name="robots" content="#{Plug.HTML.html_escape(value)}">)
      [] -> ""
    end
  end
end
