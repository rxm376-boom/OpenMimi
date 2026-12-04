defmodule Autogenesis.Workers.HostDigest do
  @moduledoc """
  ONE EMAIL A DAY ABOUT WHO IS COMING, NOT ONE PER PERSON (owner, Oct 2
  2026; walk Journey 14).

  A host without the app is reached by email when a push would have gone
  (`Notifications`' reach rule). For the news people make on an event – a
  join, an answer, a signature, a sticker (`HostNews`) – that was an email
  each: Jess got five in ten minutes for four people, her co-host seven, all
  titled "Friendsgiving: Friendsgiving". A dinner of fifteen would have sent
  each of them dozens.

  So that news, for a host with no app, is kept beside the event
  (`"host_digest:<uid>"`) and sent once, a few hours after the first line of
  the day: "Friendsgiving – Maria is coming · Priya is coming · Sam joined".
  The in-app row still lands at once; a host with the app still gets the
  push. A view over each event's own rows – no event reads another's records.
  """

  use Oban.Worker, queue: :default, max_attempts: 2

  require Logger

  alias Autogenesis.Sandbox

  @gather_seconds 4 * 3600
  @max_lines 40

  @doc "Keep one line for `uid`'s digest and make sure the day's digest is coming."
  def keep(uid, build_id, line) when is_integer(uid) and is_integer(build_id) and is_binary(line) do
    key = key(uid)

    lines =
      case Sandbox.Store.get_raw(build_id, key, nil) do
        %{"lines" => l} when is_list(l) -> l
        _ -> []
      end

    Sandbox.Store.put_quiet(build_id, key, %{"lines" => Enum.take(lines ++ [line], -@max_lines)})

    %{"user_id" => uid, "date" => Date.to_iso8601(Date.utc_today())}
    |> new(schedule_in: @gather_seconds, unique: [period: 86_400, keys: [:user_id, :date], fields: [:worker, :args]])
    |> Oban.insert()

    Autogenesis.Funnel.track("host_digest_kept", %{user_id: uid, build_id: build_id, props: %{}})
    :ok
  rescue
    e ->
      Logger.warning("HostDigest.keep failed: #{Exception.message(e)}")
      :ok
  end

  def keep(_, _, _), do: :ok

  defp key(uid), do: "host_digest:#{uid}"

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"user_id" => uid}}) when is_integer(uid) do
    send_digest(uid)
    :ok
  rescue
    e ->
      Logger.warning("HostDigest failed for #{inspect(uid)}: #{Exception.message(e)}")
      :ok
  end

  def perform(_), do: :ok

  @doc false
  def send_digest(uid) do
    builds = Autogenesis.Workers.HostBrief.hosted(uid)
    rows = Sandbox.Store.get_raw_many(Enum.map(builds, & &1.id), key(uid))

    sections =
      for b <- builds,
          %{"lines" => [_ | _] = lines} <- [Map.get(rows, b.id)],
          do: {b, lines}

    if sections != [] do
      Enum.each(sections, fn {b, _} -> Sandbox.Store.put_quiet(b.id, key(uid), %{"lines" => []}) end)
      user = Autogenesis.Accounts.get_user!(uid)

      body =
        sections
        |> Enum.map(fn {b, lines} -> "#{b.title}\n" <> Enum.map_join(lines, "\n", &("· " <> &1)) end)
        |> Enum.join("\n\n")

      subject =
        case sections do
          [{b, lines}] -> "#{b.title} – #{length(lines)} new #{if length(lines) == 1, do: "thing", else: "things"} today"
          _ -> "Your events today – #{sections |> Enum.map(&length(elem(&1, 1))) |> Enum.sum()} new things"
        end

      if Autogenesis.Reach.email?(user) do
        unsubscribe_url =
          AutogenesisWeb.Endpoint.url() <> "/eu/" <> Autogenesis.Accounts.email_unsubscribe_token(user, "event")

        Autogenesis.Accounts.UserNotifier.deliver_notification(user.email, subject, body, unsubscribe_url,
          header_image: (match?([_], sections) && Autogenesis.ShareCard.email_image_url(elem(hd(sections), 0).id)) || nil
        )
      end

      Autogenesis.Funnel.track("host_digest_sent", %{
        user_id: uid,
        props: %{"events" => length(sections), "lines" => sections |> Enum.map(&length(elem(&1, 1))) |> Enum.sum()}
      })
    end

    :ok
  end
end
