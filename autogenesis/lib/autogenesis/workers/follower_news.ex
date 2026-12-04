defmodule Autogenesis.Workers.FollowerNews do
  @moduledoc """
  UX-AUDIT-6 H1 — A HOST'S NEW EVENT, TO THE PEOPLE WHO FOLLOW THEM.

  `HostAudience.maybe_tell_followers/1` queues this once per event, the first
  time it is listed on the host's public page. It sends at the invitation
  queue's rate (`Invites.send_rate/0` a minute) for the same reason that one
  does: a burst of identical mail from one domain is what mailbox providers
  read as spam, and once they do, every host's invitations land there.

  One job per slice, chained, like `Workers.InviteQueue`: a restart loses at
  most the slice in flight. Each address is re-checked at send time
  (`HostAudience.send_news/2`), so somebody who stopped or unfollowed between
  the listing and their turn hears nothing.
  """

  use Oban.Worker, queue: :default, max_attempts: 3

  require Logger

  alias Autogenesis.{HostAudience, Invites, Sandbox}

  @gap_s 60

  @doc "Queue news of `build_id` to `emails`, starting in `delay_s` seconds."
  def schedule(build_id, emails, delay_s \\ @gap_s) do
    %{"build_id" => build_id, "emails" => emails}
    |> new(schedule_in: delay_s)
    |> Oban.insert()

    :ok
  rescue
    e ->
      Logger.warning("FollowerNews.schedule failed for build #{build_id}: #{inspect(e)}")
      :ok
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"build_id" => build_id, "emails" => emails}}) do
    case Sandbox.get_build(build_id) do
      # Called off or deleted since it was listed: nobody hears about it.
      %{cancelled_at: nil} = build ->
        {batch, rest} = Enum.split(emails, Invites.send_rate())
        results = Enum.map(batch, &HostAudience.send_news(build, &1))

        if rest != [], do: schedule(build_id, rest)

        Autogenesis.Funnel.track("follower_news_sent", %{
          user_id: build.owner_id,
          build_id: build_id,
          props: %{
            "sent" => Enum.count(results, &(&1 == :sent)),
            "skipped" => Enum.count(results, &(&1 == :skipped)),
            "failed" => Enum.count(results, &(&1 == :failed)),
            "left" => length(rest)
          }
        })

        :ok

      _ ->
        :ok
    end
  end
end
