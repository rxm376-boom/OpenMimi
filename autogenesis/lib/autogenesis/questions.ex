defmodule Autogenesis.Questions do
  @moduledoc """
  GUESTS' QUESTIONS TO THE HOST — the mirror of `Autogenesis.Asks`, joined to
  the manager.

  THE GAP THIS CLOSES (FACTS-HANDOFF §3). `QABox` is the component whose whole
  purpose is letting a guest ask the host something, and 17 templates ship one.
  `EventBrief.open_questions` came only from the group CHAT, so a guest who
  asked "is there parking?" in the box the page put there for asking was
  invisible to `Watchers.questions/3` — the watcher that can answer that exact
  question from the event's own declared details. The host got one raw push and
  no desk row.

  IT NEEDS NO POINTER AND NO DECLARATION, which is what makes it small. QABox
  is already a platform primitive in everything but name: the AST wires zero
  actions, `qa_submit` is a reserved channel event, the collection is
  allowlisted from the tree, and the ROW SHAPE is the platform's own —
  `question`, `answer`, `answered`, plus the stamps. So the platform already
  owns the write and the vocabulary; nobody had joined it to the manager. All
  17 corpus uses call the collection `questions`, and the node names it anyway.

  ## Who asked, when the box says the hosts may know

  Who sees who asked is the box's `identity` (Autogenesis.GuestNames:
  anonymous | hosts | everyone), stamped on each row as the promise the asker
  was shown. This module is read only by host-facing surfaces (the brief, the
  desk), so a question carries `from` exactly when that promise – made
  stricter by the box's current setting, never looser – lets the hosts see
  the name. An anonymous question has no name stored at all, and the desk
  says "Someone asked".

  ## The one rule that lives in two engines

  What counts as ANSWERED is the renderer's rule, mirrored here on purpose:

      answered = row["answered"] == true or trim(row["answer"]) != ""

  `_qaBox` splits its rows on exactly that (`answeredRow`), and a guest sees
  only the answered ones. If the two ever disagree, the desk would chase a
  question every guest can already read, or go quiet on one nobody can. The
  drift pair is pinned in `questions_test`.
  """

  alias Autogenesis.{Collections, Sandbox}

  require Logger

  @default_collection "questions"

  # Enough for the watcher to count and to show the oldest; a host with forty
  # open questions has one problem, not forty, and the desk says so in one row.
  @cap 20

  @doc "The Q&A collection name a QABox declares when it declares none."
  def default_collection, do: @default_collection

  @doc """
  Every collection a `QABox` on this page writes into.

  THE CHANNEL'S ALLOWLIST AND THE MANAGER'S READ ARE THIS ONE FUNCTION.
  `build_channel` gates `qa_submit` on it, and the brief reads it: two walks
  would be two answers to "which collections are Q&A boxes", and the failure
  is silent in both directions (a question the host can never be told about,
  or a read of rows no box owns).
  """
  def collections(ast) when is_map(ast) do
    ast |> collect() |> Enum.uniq()
  end

  def collections(_), do: []

  defp collect(%{"type" => "QABox"} = node) do
    [to_string(node["collection"] || @default_collection) | collect_children(node)]
  end

  defp collect(node) when is_map(node), do: collect_children(node)

  defp collect(list) when is_list(list), do: Enum.flat_map(list, &collect/1)

  defp collect(_), do: []

  defp collect_children(node), do: Enum.flat_map(node, fn {_k, v} -> collect(v) end)

  @doc """
  The questions on this page that nobody has answered, oldest first.

  `[%{id, collection, body, at, source: :page}]`, plus `from` when the hosts
  may see who asked. Oldest first because the one that has waited longest is
  the one the host owes.
  """
  def open(%Sandbox.Build{} = build) do
    ast = decode(build.raw_code)
    levels = Autogenesis.GuestNames.map(ast)

    ast
    |> collections()
    |> Enum.flat_map(fn coll ->
      current =
        case Map.get(levels, coll) do
          {_kind, level} -> level
          _ -> Autogenesis.GuestNames.default(:qa)
        end

      build.id
      |> Collections.list(coll)
      |> Enum.reject(&answered?/1)
      |> Enum.map(&row_to_question(&1, coll, current))
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.sort_by(& &1.at)
    |> Enum.take(@cap)
  rescue
    e ->
      Logger.warning("Questions.open failed for build #{inspect(build_id_of(build))}: #{Exception.message(e)}")
      []
  end

  def open(_), do: []

  @doc """
  Has this row been answered? The renderer's `answeredRow` rule, mirrored.
  """
  def answered?(%{} = row) do
    Map.get(row, "answered") == true or String.trim(to_string(Map.get(row, "answer") || "")) != ""
  end

  def answered?(_), do: false

  @doc """
  Write the host's answer onto the row: `answer`, `answered` and `answered_at`
  in one patch.

  THE SAME WRITE THE OWNER'S OWN TAP MAKES. `owner_collection_op "update"`
  builds this exact `collection_update` for this exact purpose (its own comment
  names answering a QABox question), so the desk and the box cannot write a
  half-answered row differently. It runs through `StateServer` rather than
  touching `Collections` directly, because the page's `$state.<collection>` is
  a mirror the on-mount query filled — writing under it would leave every open
  page showing the question as unanswered until somebody reloaded.
  """
  def answer(%Sandbox.Build{} = build, collection, id, text)
      when is_binary(collection) and is_binary(text) do
    trimmed = String.trim(text)
    ast = decode(build.raw_code)

    cond do
      trimmed == "" ->
        {:error, :empty}

      collection not in collections(ast) ->
        {:error, :unknown_collection}

      true ->
        do_answer(build, ast, collection, to_string(id), trimmed)
    end
  end

  def answer(_, _, _, _), do: {:error, :bad_args}

  # Split out so the `rescue` has a head to read its arguments from — a rescue
  # cannot see a variable bound in the body it guards.
  defp do_answer(build, ast, collection, id, text) do
    action = %{
      "type" => "collection_update",
      "collection" => collection,
      "match_key" => "id",
      "match_value" => id,
      "update_payload" => %{
        "answer" => text,
        "answered" => true,
        "answered_at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
      }
    }

    context = %{
      "caller_id" => build.owner_id,
      "build_id" => build.id,
      "is_owner" => true,
      "automation" => true,
      "suppress_triggers" => true,
      "source" => "manager",
      "ast" => ast,
      "local_state" => %{}
    }

    surface = "internal"

    case Autogenesis.Builds.StateServer.update_on(build.id, surface, fn stored ->
           base =
             if map_size(stored) > 0,
               do: stored,
               else: stringify(Map.get(ast, "state", %{}))

           {ns, _effects} =
             Autogenesis.ActionExecutor.execute(action, base, Map.put(context, "surface", surface))

           {ns, ns}
         end) do
      {:ok, new_state} ->
        Phoenix.PubSub.broadcast(
          Autogenesis.PubSub,
          "build_#{build.id}",
          {:app_state_changed, surface, new_state}
        )

        tell_asker(build, new_state, collection, id)
        :ok

      {:error, reason} ->
        {:error, reason}
    end
  rescue
    e ->
      Logger.warning("Questions.answer failed for build #{build.id}: #{Exception.message(e)}")
      {:error, :failed}
  end

  @doc "The asker hears the answer (`Components.notify_answered/2`), from any door that answers."
  def tell_asker(build, state, collection, id) do
    case Enum.find(List.wrap(Map.get(state || %{}, collection)), &(is_map(&1) and to_string(&1["id"]) == to_string(id))) do
      %{} = row -> AutogenesisWeb.BuildChannel.Components.notify_answered(build, row)
      _ -> :ok
    end
  rescue
    _ -> :ok
  end

  defp row_to_question(%{} = row, collection, current) do
    body = String.trim(to_string(Map.get(row, "question") || ""))
    id = Map.get(row, "id")

    if body == "" or is_nil(id) do
      nil
    else
      level = Autogenesis.GuestNames.stricter(current, Autogenesis.GuestNames.row_level(:qa, row))
      name = String.trim(to_string(Map.get(row, "name") || ""))

      %{
        id: to_string(id),
        collection: collection,
        body: body,
        # The platform's own stamp, never a field the page named. "" sorts
        # first, which puts a row nothing dated at the head of the queue —
        # the failure direction that asks rather than forgets.
        at: to_string(Map.get(row, "created_at") || ""),
        source: :page
      }
      |> then(&if(name != "" and Autogenesis.GuestNames.shows_name?(level, true), do: Map.put(&1, :from, name), else: &1))
    end
  end

  defp row_to_question(_, _, _), do: nil

  defp stringify(%{} = m), do: Map.new(m, fn {k, v} -> {to_string(k), v} end)
  defp stringify(_), do: %{}

  defp build_id_of(%{id: id}), do: id
  defp build_id_of(_), do: nil

  defp decode(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode(_), do: %{}
end
