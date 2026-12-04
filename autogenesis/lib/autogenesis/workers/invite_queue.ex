defmodule Autogenesis.Workers.InviteQueue do
  @moduledoc """
  UX-AUDIT M7 — A WHOLE GUEST LIST, SENT AT A STEADY RATE.

  `Invites.send_many/3` sends the first batch the moment a file lands and
  hands the rest here: `Invites.send_rate/0` invitations a minute, each one
  through `Invites.send/4` exactly as a single invitation goes, under the
  sender's daily ceiling. A host watches it go ("112 of 150 sent") on the
  People list, from the progress row this writes and broadcasts after every
  batch.

  The rate is for the SENDING DOMAIN, not for the host: a burst of hundreds of
  identical invitations from a new domain is what mailbox providers read as
  spam, and once they do, every event's invitations land there.

  One job per batch, chained: each run takes the next slice and schedules the
  one after, so a restart loses at most the slice in flight, and nothing here
  holds a list in memory between minutes.
  """

  use Oban.Worker, queue: :default, max_attempts: 3

  require Logger

  alias Autogenesis.Invites

  @gap_s 60

  @doc "Queue `contacts` (`%{email:, name:}`) for this import, starting in a minute."
  def schedule(build_id, user_id, contacts, import_id, delay_s \\ @gap_s) do
    %{
      "build_id" => build_id,
      "user_id" => user_id,
      "import_id" => import_id,
      "contacts" => Enum.map(contacts, &%{"email" => &1.email, "name" => &1.name})
    }
    |> new(schedule_in: delay_s)
    |> Oban.insert()

    :ok
  rescue
    e ->
      Logger.warning("InviteQueue.schedule failed for build #{build_id}: #{inspect(e)}")
      :ok
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"build_id" => build_id, "user_id" => user_id, "contacts" => contacts, "import_id" => import_id}}) do
    rows = Enum.map(contacts, &%{email: &1["email"], name: &1["name"]})
    {batch, rest} = Enum.split(rows, Invites.send_rate())

    {sent, skipped, stopped?} = Invites.send_batch(build_id, user_id, batch)

    progress = Invites.import_progress(build_id)

    # A NEWER import owns the progress row; this one still sends, and says
    # nothing over the top of it.
    if match?(%{"id" => ^import_id}, progress) do
      left = if stopped?, do: 0, else: length(rest)

      Invites.put_progress(
        build_id,
        progress
        |> Map.update("sent", sent, &(&1 + sent))
        |> Map.update("skipped", skipped, &(&1 + skipped + if(stopped?, do: length(rest), else: 0)))
        |> Map.put("left", left)
        |> Map.put("daily_limit", stopped?)
      )
    end

    if rest != [] and not stopped?,
      do: schedule(build_id, user_id, rest, import_id)

    Autogenesis.Funnel.track("invite_import_batch", %{
      user_id: user_id,
      build_id: build_id,
      props: %{"sent" => sent, "skipped" => skipped, "left" => length(rest), "daily_limit" => stopped?}
    })

    :ok
  end
end
