defmodule Autogenesis.ReviewQueue do
  @moduledoc """
  UX-AUDIT-6 M2 — THE REVIEW SCREEN's reads, for the channel.

  One screen for everything waiting on a host's look (the owner, Sep 19 2026:
  "it can just live on the desk as a button to open when there's something to
  moderate"): the chat's reports, photos / guestbook entries / reviews
  somebody asked about, and what Mimi flagged on "Tell me". The rows are
  `EventBrief.review_rows/1`; this module only counts and serves them.
  """

  def rows(build), do: Autogenesis.EventBrief.review_rows(build)

  @doc "How many things wait, from the three queues directly."
  def count(build_id) when is_integer(build_id) do
    length(Autogenesis.Moderation.open_for_hosts(build_id)) +
      length(Autogenesis.Screening.open_for_hosts(build_id)) +
      length(Autogenesis.Moderation.open_items_for_hosts(build_id))
  rescue
    _ -> 0
  end

  def count(_), do: 0
end
