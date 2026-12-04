defmodule AutogenesisWeb.AgentPreviewController do
  use AutogenesisWeb, :controller
  alias Autogenesis.{Accounts, AgentDrafts, Auth}

  defp valid_number?(s), do: is_binary(s) and Regex.match?(~r/\A[1-9]\d{0,15}\z/, s)

  # App-session authors and personal agents use the same document, validation,
  # optimistic revision and data-impact checks. Editing an existing event also
  # rechecks the host role inside the draft transaction.
  def document(conn, %{"operation" => op, "arguments" => args})
      when op in ~w(create_draft get_draft edit_draft validate_draft publish_draft) and
             is_map(args) do
    conn = put_resp_header(conn, "cache-control", "private, no-store")
    %{"inputSchema" => schema} = Enum.find(AgentDrafts.tools(), &(&1["name"] == op))

    with {:ok, id} <- session(conn),
         :ok <- Autogenesis.MCP.Input.validate(args, schema),
         {:ok, result} <-
           AgentDrafts.call(op, args, %{
             user_id: id,
             client_id: "native:page-editor",
             source: :native_page_editor
           }) do
      json(conn, result)
    else
      :unauthorized -> conn |> put_status(401) |> json(%{detail: "Sign in to edit this page."})
      {:error, :not_found, _} -> conn |> put_status(404) |> json(%{detail: "Draft unavailable."})
      {:error, code, detail} -> conn |> put_status(422) |> json(%{code: code, detail: detail})
      {:error, reason} -> conn |> put_status(400) |> json(%{detail: reason})
    end
  end

  def document(conn, _),
    do: conn |> put_status(400) |> json(%{detail: "Invalid page editing request."})

  defp session(conn) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, id} <- Auth.verify_app_bearer(token),
         %{} <- Accounts.get_user(id) do
      {:ok, id}
    else
      _ -> :unauthorized
    end
  end

  def show(conn, params) do
    conn = put_resp_header(conn, "cache-control", "private, no-store")

    with {:ok, id} <- session(conn) do
      if valid_number?(params["revision"]) and valid_number?(params["id"]) do
        args = %{
          "draft_id" => String.to_integer(params["id"]),
          "surface" => params["surface"] || "internal",
          "mode" => params["mode"] || "host"
        }

        case AgentDrafts.browser_preview(args, %{user_id: id, client_id: "mimi-web"}) do
          {:ok, preview} ->
            revision = Map.get(preview, "revision", Map.get(preview, :revision))

            if to_string(revision) == params["revision"] do
              json(conn, preview)
            else
              conn
              |> put_status(409)
              |> json(%{error: "This draft has changed since the review link was created."})
            end

          {:error, _, _} ->
            conn |> put_status(404) |> json(%{error: "Draft unavailable"})
        end
      else
        conn |> put_status(400) |> json(%{error: "A draft revision is required"})
      end
    else
      _ -> conn |> put_status(401) |> json(%{error: "Sign in to review this draft"})
    end
  end
end
