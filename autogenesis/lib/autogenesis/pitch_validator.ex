defmodule Autogenesis.PitchValidator do
  @moduledoc """
  Checks the optional top-level `"pitch"` declaration — the state key holding
  the event's one line (see `Autogenesis.Pitch` for the contract).

  THE FAILURE IS SILENT, which is the only reason this is worth a validator: a
  pitch naming a key that is not seeded reads nothing, the invite falls back to
  the platform's own sentence, and the page looks perfectly fine. Nobody finds
  out from the event — they find out from a link somebody pasted into a group
  chat a week later.

  Checks, and they are `outcome_source`'s grammar exactly:

    * `"pitch"` is a non-empty string;
    * it is a BARE top-level key — `"$state."` is tolerated and stripped, a
      path is not a key;
    * that key is SEEDED in `state`, because the platform only ever READS this
      one and a page that writes its line at runtime has nothing to show a
      link preview before anybody has opened the event;
    * the seed is a STRING. A number or a map there is a different field that
      happens to share a name.

  NOT CHECKED, deliberately: the length. `Pitch.clean/1` drops anything over
  the cap at read time and the page keeps rendering its own text either way, so
  a long line is a page that loses a feature rather than a page that is wrong —
  and failing a tree over prose length would send a working event to `fix_code`
  to have its writing shortened, which is the most expensive defect class here.
  """

  alias Autogenesis.Pitch

  def validate(%{} = ast) do
    case Map.get(ast, "pitch") do
      nil ->
        :ok

      t when is_binary(t) ->
        case errors(t, ast) do
          [] -> :ok
          errs -> {:error, errs}
        end

      other ->
        {:error,
         [
           ~s|pitch: must be the bare name of the state key holding the event's one | <>
             ~s|line, like "pitch" — got #{inspect(other)}|
         ]}
    end
  end

  def validate(_), do: :ok

  defp errors(t, ast) do
    key = t |> String.trim() |> String.replace_prefix("$state.", "")

    state =
      case Map.get(ast, "state") do
        %{} = st -> st
        _ -> %{}
      end

    cond do
      key == "" ->
        [
          "pitch: empty string — name the seeded line the host writes about the event, " <>
            "or remove the key"
        ]

      String.contains?(key, ".") ->
        [
          ~s|pitch: "#{t}" is not a key — name ONE bare top-level state key (the same | <>
            "spelling goal_target and outcome_source use), not a path"
        ]

      not Map.has_key?(state, key) ->
        [
          ~s|pitch: "#{key}" is not a seeded state key — the invite and the link preview | <>
            "would read nothing and fall back to the platform's own sentence, which is " <>
            ~s|invisible from inside the event. Seed it ("#{key}": "one line about the | <>
            ~s|event") and bind it where the host can edit it|
        ]

      not is_binary(Map.get(state, key)) ->
        [
          ~s|pitch: "#{key}" is seeded as #{inspect(Map.get(state, key))} — the event's | <>
            "one line is a string. Name the key holding the sentence, or seed this one " <>
            "as text"
        ]

      Pitch.clean(Map.get(state, key)) == nil ->
        [
          ~s|pitch: "#{key}" is seeded as a blank or over-long line (the cap is | <>
            "#{Pitch.max_length()} characters) — the platform reads one SENTENCE about " <>
            "the event, and drops anything longer rather than truncating it mid-word"
        ]

      true ->
        []
    end
  end
end
