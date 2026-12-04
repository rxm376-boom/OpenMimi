defmodule Autogenesis.BuildEvents do
  @moduledoc """
  Append-only build lifecycle facts that SURVIVE the build row.

  Deleting a build must not erase the historical fact that it existed and what
  happened to it — "user never created a build" and "user created one and
  deleted it" are different funnel truths. No FK to builds on purpose; owner
  rows are purged on account deletion for privacy (see Accounts.delete_user_account).

  Best-effort by design: recording history must never block or fail the
  operation it describes.
  """

  alias Autogenesis.Repo

  @events ~w(created generation_started generation_succeeded generation_failed
             opened_first published visibility_changed deleted purged retried)

  def record(build_id, owner_id, event, props \\ %{})

  def record(build_id, owner_id, event, props)
      when is_integer(build_id) and event in @events do
    Repo.insert_all("build_events", [
      %{
        build_id: build_id,
        owner_id: if(is_integer(owner_id), do: owner_id),
        event: event,
        at: DateTime.utc_now(:second),
        props: safe_props(props)
      }
    ])

    :ok
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  def record(_, _, _, _), do: :ok

  defp safe_props(props) when is_map(props) do
    props
    |> Enum.filter(fn {k, v} ->
      (is_binary(k) or is_atom(k)) and (is_binary(v) or is_number(v) or is_boolean(v))
    end)
    |> Enum.take(10)
    |> Map.new(fn {k, v} ->
      v = if is_binary(v), do: String.slice(v, 0, 200), else: v
      {to_string(k), v}
    end)
  end

  defp safe_props(_), do: %{}

end
