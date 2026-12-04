defmodule Autogenesis.Repo.Migrations.AddChannelAndAddressedToBuilds do
  @moduledoc """
  VIRTUAL-PLAN §1 (the channel axis) and §4.1 (the addressed audience).

  ## The channel

  An event's venue may be a LINK instead of a place, or as well as one. Until
  now `location` was structurally a street (`%{"name","address","lat","lon"}`),
  so a virtual host either left it NULL and took every downstream nag, or typed
  a URL into `address` and had it announced, geocoded and privacy-gated as a
  street.

  `setting` is deliberately NOT reused: it is a weather flag
  (`outdoor|indoor|mixed|unknown`, read by `Conditions.outdoors?/1` and printed
  on the host's desk as "Setting: outdoor"), and `mixed` would become ambiguous
  between "some of it is outside" and "some people are on a link".

  NULL is the fourth state and the default, meaning UNSAID. Every event that
  exists reads NULL and behaves exactly as it does today; nothing is backfilled
  and nothing is inferred into a value.

  `join_url` is the link itself. It is the virtual event's ADDRESS and is gated
  as one — same `guest_privacy` rung, same `reveal_at`, redacted in the same
  three places — with one addition the street does not need: a FLOOR. A link
  leak is strictly worse than an address leak (an address means a stranger must
  travel and be seen; a link means an anonymous stranger is in the room
  instantly, and on a recurring event, forever), so it is never shown to
  somebody who has not answered, whatever the rung says. See
  `Autogenesis.Channel`.

  ## The addressed audience

  Every audience rung today is a broadcast — invite_only, link, public. "This
  page is for exactly one named person, and it says their name" is a different
  shape, and it is the shape of an ask.

  `addressed_to` is the NAME, not an id, and that is deliberate: the recipient
  usually has no account and arrives by link, which is the whole moment. It
  changes who the page SPEAKS to, never who may open it — see
  `Autogenesis.Addressed` for why a fourth visibility rung would have been the
  wrong mechanism.
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      # in_person | virtual | hybrid. NULL = unsaid.
      add :channel, :string
      # The join link. Gated like the street, with a floor — see the moduledoc.
      add :join_url, :string
      # The one person this page is addressed to, by name.
      add :addressed_to, :string
    end
  end
end
