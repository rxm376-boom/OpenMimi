defmodule Autogenesis.AgentNative.Projection do
  @moduledoc false

  # Account/event operations can return a complete Flutter view, including
  # checkout secrets, door codes and participant credentials. Only
  # release the documented display fields below, even inside nested lists.
  # Dynamic-key maps (e.g. app state keyed by guest devices) stay in Mimi.
  @containers ~w(activity album archive automation automations build builds chat check_in commitments concerns decisions events friends host inbox invites items jobs look looks member members messages motif motifs muted notifications occasions open_decisions options pending people person place places plan profile recent requests results room rows rule rules schedules team teams templates threads users)
  @numbers ~w(id build_id user_id team_id rule_id event_id invite_id notification_id check_in_id message_id request_id version revision votes party limit page total count remaining unread_count lat lon score)
  @flags ~w(ok success changed enabled active saved more has_more accepted read going pending pinned can_undo can_redo already can_act acts starts_events)
  @strings ~w(title name label display_name username role kind status type category description caption address updated_at inserted_at starts_at ends_at sentence detail confirm warning line words action)
  @fields Enum.uniq(@numbers ++ @flags ++ @strings ++ @containers)
  @bytes 12_000
  @depth 5
  @rows 30

  def reply(name, status, payload) when is_map(payload) do
    {result, _} = object(payload, @depth, @bytes)
    result = if status == "error", do: Map.merge(result, error_code(payload)), else: result
    specific(name, status, payload, result)
  end

  def reply(_, _, _), do: %{}

  # Watch's one-use preview names a rule held for this host and event. This
  # reference supports its native confirmation. No other "token" is projected.
  defp specific("preview_watch", "ok", %{"token" => token}, result)
       when is_binary(token) and byte_size(token) == 24, do: Map.put(result, "token", token)

  # These purpose-bound links are the native operation's deliverable. They
  # authorize a single designated file operation. Guest and login credentials
  # in unrelated payloads never share this exit.
  @media %{
    "request_prompt_upload_url" => ~w(upload_url file_url),
    "request_memory_upload_url" => ~w(upload_url file_url),
    "request_audio_upload_url" => ~w(upload_url file_url),
    "request_video_upload_url" => ~w(upload_url uid playback_url thumbnail_url),
    "request_video_tus_upload" => ~w(tus_url uid playback_url thumbnail_url),
    "request_memory_video_upload" => ~w(tus_url uid playback_url thumbnail_url),
    "resolve_picture_pick" => ["url"],
    "media_download_url" => ["url"],
    "memory_zip_url" => ["url"],
    "event_embed" => ~w(embed_code embed_preview)
  }
  defp specific(name, "ok", payload, result) when is_map_key(@media, name) do
    for {field, value} <- Map.take(payload, @media[name]),
        is_binary(value) and byte_size(value) <= 4096,
        into: result,
        do: {field, value}
  end

  defp specific("search_pictures", "ok", %{"results" => rows}, result) when is_list(rows) do
    # PicturePicker signs these media choices for this event. The ids are
    # inputs to set_cover_image and resolve_picture_pick, never user ids.
    choices =
      rows
      |> Enum.take(8)
      |> Enum.filter(&is_map/1)
      |> Enum.map(fn row ->
        for {field, value} <- Map.take(row, ~w(id title credit provider)),
            is_binary(value) and byte_size(value) <= 2048,
            into: %{},
            do: {field, value}
      end)

    Map.put(result, "results", choices)
  end

  defp specific(_, _, _, result), do: result

  # 'code' in a success payload can be an admission credential.
  defp error_code(%{"code" => code}) when is_binary(code) do
    if Regex.match?(~r/^[a-z][a-z0-9_]{0,59}$/, code), do: %{"code" => code}, else: %{}
  end

  defp error_code(_), do: %{}

  defp object(map, depth, budget) do
    Enum.reduce_while(@fields, {%{}, budget}, fn key, {out, left} ->
      if left < 32 do
        {:halt, {out, left}}
      else
        case value(key, Map.get(map, key), depth, left - byte_size(key) - 8) do
          :omit -> {:cont, {out, left}}
          {v, rest} -> {:cont, {Map.put(out, key, v), rest}}
        end
      end
    end)
  end

  defp value(key, n, _, remaining) when key in @numbers and is_number(n), do: {n, remaining - 22}
  defp value(key, b, _, remaining) when key in @flags and is_boolean(b), do: {b, remaining - 5}

  defp value(key, str, _, remaining) when key in @strings and is_binary(str) do
    shortened = String.slice(str, 0, 300)
    bytes = byte_size(shortened)
    if bytes <= remaining, do: {shortened, remaining - bytes}, else: :omit
  end

  defp value(key, m, depth, remaining) when key in @containers and is_map(m) and depth > 0,
    do: object(m, depth - 1, remaining)

  defp value(key, rows, depth, remaining)
       when key in @containers and is_list(rows) and depth > 0 do
    {list, rest} =
      rows
      |> Enum.take(@rows)
      |> Enum.reduce_while({[], remaining}, fn row, {seen, left} ->
        cond do
          left < 32 ->
            {:halt, {seen, left}}

          is_map(row) ->
            {projected, rest} = object(row, depth - 1, left - 3)
            {:cont, {[projected | seen], rest}}

          true ->
            {:cont, {seen, left}}
        end
      end)

    {Enum.reverse(list), rest}
  end

  defp value(_, _, _, _), do: :omit
end
