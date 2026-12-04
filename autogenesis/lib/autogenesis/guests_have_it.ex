defmodule Autogenesis.GuestsHaveIt do
  @moduledoc """
  AI-DOOR-PLAN (owner, Sep 22 2026) — DO GUESTS HAVE THIS EVENT YET?

  The rule it USED to serve: anything Mimi writes waits for the host once
  guests have the event, and lands live before that. The owner replaced it on
  Sep 24 2026 (UX-AUDIT-11): nothing on the page is live until saved, from the
  first minute, whichever door – so `target/2` no longer reads this. The fact
  is still recorded, and still answers "have guests got it" for the funnel and
  anything else that asks.

  WHAT "HAVE IT" MEANS. Not "was shared": a screenshot of the link, a link
  pasted into a group chat by a friend of a friend, an invitation forwarded
  on – none of those reach the server, so "shared" is unknowable. The moment
  that IS knowable is the first time somebody outside the hosting team opens
  it. So:

    * counted: any real open of the event by somebody who is not the owner or
      a co-host – an account holder or a link guest, in the app or on the web
      (every way in is a channel join);
    * not counted: the host's own "As a guest" preview (a stand-in, not a
      person); a co-host; and the link previews a chat app fetches when a link
      is pasted (an HTTP read of the event's header – no join – which would
      otherwise flip the switch the moment the host shares it).

  SET ONCE, NEVER CLEARED. A guarded UPDATE (`first_outside_open_at IS NULL`)
  so two first opens racing cannot move it, and nothing ever unsets it: once
  somebody has seen the page, they have seen it. "Run it again" makes a fresh
  event, which starts with nobody.
  """

  require Logger

  alias Autogenesis.Repo

  @doc """
  Record an open of `build` by `user_id` (nil for a link guest). The caller
  has already excluded the "As a guest" preview; this excludes the hosting
  team. Returns true when THIS open was the first outside one.
  """
  def mark(%{id: build_id} = build, user_id, door \\ "link") do
    cond do
      Map.get(build, :first_outside_open_at) != nil ->
        false

      is_integer(user_id) and AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        false

      true ->
        now = DateTime.utc_now() |> DateTime.truncate(:second)

        case Repo.query(
               "UPDATE builds SET first_outside_open_at = $1 WHERE id = $2 AND first_outside_open_at IS NULL",
               [now, build_id]
             ) do
          {:ok, %{num_rows: 1}} ->
            Autogenesis.Funnel.track("event_first_outside_open", %{
              build_id: build_id,
              props: %{"door" => door, "hours_since_created" => hours_since(Map.get(build, :inserted_at), now)}
            })

            true

          _ ->
            false
        end
    end
  rescue
    e ->
      Logger.warning("GuestsHaveIt.mark failed for build #{inspect(Map.get(build, :id))}: #{Exception.message(e)}")
      false
  end

  @doc """
  Has anybody outside the hosting team opened it? Read FRESH from the row: a
  job that loaded the build before somebody opened it must not act on the
  stale answer, because the wrong answer here puts Mimi's words in front of a
  guest unseen.
  """
  def seen?(build_id) when is_integer(build_id) do
    case Repo.query("SELECT first_outside_open_at FROM builds WHERE id = $1", [build_id]) do
      {:ok, %{rows: [[nil]]}} -> false
      {:ok, %{rows: [[_at]]}} -> true
      # Unreadable: the safe answer is "yes" – the add waits for the host.
      _ -> true
    end
  rescue
    _ -> true
  end

  def seen?(%{id: id}), do: seen?(id)

  @doc """
  Where something Mimi wrote onto the page goes: `:live` or `:draft`.

  NOTHING ON THE PAGE IS LIVE UNTIL SAVED (owner, Sep 24 2026 – UX-AUDIT-11).
  The earlier rule – live until guests have the event, the draft after – is
  gone: an add the host accepted waits for their Save from the first minute,
  so every door to the page follows one rule. Two exceptions, both the host's
  own say-so:

    * an add the host explicitly let through on leaving edit mode
      (`consented: true` – "Save now, add the rest when ready");
    * Mimi's OWN adds under "let Mimi shape the page" (`auto: true`) – that
      switch is the host's standing consent, and they are logged with an
      Undo. Not under an open draft, though: landing live there would be
      overwritten by that draft's Save, so it joins the draft instead.

  `seen?/1` still answers "have guests got it" for everything else that asks.
  """
  def target(build_id, opts \\ []) do
    cond do
      # The host said so on the way out of edit mode ("Save now – add the
      # rest when ready": `PendingAdds.allow_live/2`).
      Keyword.get(opts, :consented) == true -> :live
      Autogenesis.Builds.Draft.active?(build_id) -> :draft
      Keyword.get(opts, :auto) == true -> :live
      true -> :draft
    end
  end

  defp hours_since(%NaiveDateTime{} = at, now), do: div(DateTime.diff(now, DateTime.from_naive!(at, "Etc/UTC")), 3600)
  defp hours_since(%DateTime{} = at, now), do: div(DateTime.diff(now, at), 3600)
  defp hours_since(_, _), do: nil
end
