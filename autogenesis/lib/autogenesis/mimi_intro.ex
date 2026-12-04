defmodule Autogenesis.MimiIntro do
  @moduledoc """
  WHO IS MIMI — said once, to each guest, the first time she speaks to them.

  `Autogenesis.Attribution` tells a guest WHOSE words these are ("Mimi, for
  Sam:"). Nothing ever told them who Mimi is, so the signature named a
  stranger. This is the one line that does.

  TRIGGERED BY MIMI SPEAKING, NOT BY THE INVITE (owner decision, Sep 17 2026).
  Mimi's jobs are off by default, so most events never have her say anything
  to a guest; an introduction at invite would introduce somebody who never
  shows up, and crowd the host's own invitation. So the first Mimi-authored
  delivery a guest receives on an event carries it, and nothing after does.

  WHERE IT GOES. Never the push TITLE — a title truncates (see Attribution's
  moduledoc), and the notification pipeline titles a push with the event's
  name whenever the body and the display text agree, which every caller here
  keeps true. The line is appended to the BODY: the push body, the in-app row
  and the email body. In the group chat a Mimi post is one message to
  everybody, so "first" means the first Mimi post in the event's chat after
  this shipped: it carries the line in `meta["intro"]` and the room draws it
  under that notice.

  WHO NEVER GETS IT. The owner and the co-hosts — they turned Mimi on. And
  anything that is not Mimi's: a host's own words are not a first contact
  with Mimi, so they neither carry the line nor spend it.

  DURABLE. Store row `"mimi_introduced"`:

      %{"keys" => [member key, …], "chat_at" => iso | absent}

  Member keys are the roster's (account id as a string, or participant
  token), so `Identity`'s absorb walk carries a guest's entry across to the
  account they sign in with, and a restart never repeats the line.
  """

  require Logger

  alias Autogenesis.{Attribution, Sandbox}

  @row "mimi_introduced"

  @doc "The Store row the introductions are kept in."
  def row, do: @row

  @doc """
  The introduction. True by construction: guests only ever receive words a
  host approved, sent in the host's name.
  """
  def line(build) do
    b = resolve(build)
    who = (b && Attribution.host_name(b)) || nil

    event =
      case b && Map.get(b, :title) do
        t when is_binary(t) ->
          case String.trim(t) do
            "" -> "this event"
            name -> String.slice(name, 0, 60)
          end

        _ ->
          "this event"
      end

    # FRIENDLY FIRST, owner (Sep 17 2026): a hello, not a disclaimer. That
    # everything she sends is the host's lives one tap away, in the app's
    # "Who's Mimi?" card. IN THE HOST'S WORDS the same day ("mimi.hello" in
    # `Autogenesis.Words`) – with no host name the slot is empty and the
    # sentence closes up ("I'm helping with Taco night").
    Autogenesis.Words.text(b, "mimi.hello", %{
      "host" => if(is_binary(who) and who != "", do: who),
      "event" => event
    })
  end

  @doc "A message with the introduction under it."
  def attach(message, line) when is_binary(message) and is_binary(line), do: message <> "\n\n" <> line

  @doc """
  Plan the introduction for ONE Mimi send: nil when the words are not Mimi's
  (nothing to introduce), else the line and the keys that must not get it —
  everyone already introduced, plus the hosts.
  """
  def plan(build, written_by)

  def plan(build, "mimi") do
    case resolve(build) do
      %{id: id} = b when is_integer(id) ->
        %{build_id: id, line: line(b), skip: MapSet.union(introduced(id), host_keys(b))}

      _ ->
        nil
    end
  rescue
    e ->
      Logger.warning("MimiIntro.plan failed: #{Exception.message(e)}")
      nil
  end

  def plan(_build, _written_by), do: nil

  @doc """
  What ONE recipient receives: `{message, introduced?}`. Pure — the caller
  delivers, then hands the introduced keys to `record/3`.
  """
  def dress(message, nil, _key), do: {message, false}

  def dress(message, %{line: line, skip: skip}, key) when is_binary(message) do
    k = to_string(key || "")

    if k == "" or message == "" or MapSet.member?(skip, k),
      do: {message, false},
      else: {attach(message, line), true}
  end

  def dress(message, _plan, _key), do: {message, false}

  @doc """
  The in-app row's data for a Mimi send: `written_by` so the app can offer
  "Who's Mimi?" on it, and `mimi_intro` on the one row that carries the line
  (so a host correcting the send later keeps it).
  """
  def data(data, "mimi", introduced?) do
    data = Map.put(data || %{}, "written_by", "mimi")
    if introduced?, do: Map.put(data, "mimi_intro", true), else: data
  end

  def data(data, _written_by, _introduced?), do: data || %{}

  @doc "Remember who was introduced, and count it. `channel`: app | email | chat."
  def record(nil, _keys, _channel), do: :ok
  def record(_plan, [], _channel), do: :ok

  def record(%{build_id: id}, keys, channel) when is_list(keys) do
    keys = keys |> Enum.map(&to_string/1) |> Enum.reject(&(&1 == ""))
    current = current_row(id)

    merged =
      current
      |> Map.get("keys", [])
      |> List.wrap()
      |> Enum.concat(keys)
      |> Enum.uniq()

    Sandbox.Store.put_quiet(id, @row, Map.put(current, "keys", merged))
    track(id, channel, length(keys))
    :ok
  rescue
    e ->
      Logger.warning("MimiIntro.record failed: #{Exception.message(e)}")
      :ok
  end

  @doc """
  The chat half. `meta` for a Mimi post: with `"intro"` when this is the first
  Mimi post in the event's chat, untouched otherwise. Marks the chat as
  introduced when it adds the line — call it only for a post about to be made.
  """
  def chat_meta(build_id, meta) when is_integer(build_id) do
    meta = meta || %{}
    current = current_row(build_id)

    if Map.has_key?(current, "chat_at") do
      meta
    else
      now = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
      Sandbox.Store.put_quiet(build_id, @row, Map.put(current, "chat_at", now))
      track(build_id, "chat", 1)
      Map.put(meta, "intro", line(build_id))
    end
  rescue
    e ->
      Logger.warning("MimiIntro.chat_meta failed: #{Exception.message(e)}")
      meta || %{}
  end

  def chat_meta(_build_id, meta), do: meta || %{}

  @doc "The member keys already introduced on this event."
  def introduced(build_id) do
    build_id |> current_row() |> Map.get("keys", []) |> List.wrap() |> Enum.map(&to_string/1) |> MapSet.new()
  end

  defp current_row(build_id) do
    case Sandbox.Store.get_raw(build_id, @row, nil) do
      %{} = m -> m
      _ -> %{}
    end
  end

  defp host_keys(build) do
    [Map.get(build, :owner_id) | Sandbox.cohost_user_ids(build.id)]
    |> Enum.filter(&is_integer/1)
    |> Enum.map(&Integer.to_string/1)
    |> MapSet.new()
  end

  defp track(build_id, channel, count) do
    Autogenesis.Funnel.track("mimi_intro_delivered", %{
      build_id: build_id,
      props: %{"channel" => to_string(channel), "count" => count}
    })
  end

  defp resolve(%{id: _} = build), do: build
  defp resolve(id) when is_integer(id), do: Sandbox.get_build(id)
  defp resolve(_), do: nil
end
