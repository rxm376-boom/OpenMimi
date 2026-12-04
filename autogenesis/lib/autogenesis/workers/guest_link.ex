defmodule Autogenesis.Workers.GuestLink do
  @moduledoc """
  UX-AUDIT M1 — THE WAY BACK IN, for a guest who left an email and has not
  answered anything.

  The confirmation of an ANSWER is `GuestConfirm`'s, sent the moment the
  answer settles. But a guest can also leave an email somewhere that is not an
  answer — the chat's name prompt, a guestbook — and the client then skips the
  "screenshot this code" screen because the code is on its way to their inbox.
  So something must still put it there.

  Armed by `set_participant` a few minutes out, and it re-asks at send time:
  if a confirmation has already gone to this guest, it does nothing. Almost
  every guest leaves their email on the way to answering, so almost every one
  of these jobs is a no-op — that is the point: one email, never two.
  """

  use Oban.Worker, queue: :default, max_attempts: 1

  require Logger

  @delay_s 180

  @doc "Arm the link-back for this guest."
  def schedule(build_id, token) when is_integer(build_id) and is_binary(token) do
    %{"build_id" => build_id, "token" => token}
    |> new(schedule_in: @delay_s)
    |> Oban.insert()

    :ok
  rescue
    e ->
      Logger.warning("GuestLink.schedule failed for build #{build_id}: #{inspect(e)}")
      :ok
  end

  def schedule(_, _), do: :ok

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"build_id" => build_id, "token" => token}}) do
    if Autogenesis.GuestConfirm.sent?(build_id, token) do
      :ok
    else
      Autogenesis.GuestConfirm.deliver(build_id, token, "link")
      :ok
    end
  end
end
