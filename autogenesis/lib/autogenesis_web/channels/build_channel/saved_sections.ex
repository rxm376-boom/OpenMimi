defmodule AutogenesisWeb.BuildChannel.SavedSections do
  @moduledoc false
  alias Autogenesis.{Builds.Draft, Sandbox, SavedSections}
  alias AutogenesisWeb.BuildChannel.{Components, Editing, Hosting, Support, Writes}

  def handle(event, params, socket) do
    actor = socket.assigns[:user_id]
    build = Sandbox.get_build!(socket.assigns.build_id)

    cond do
      not Writes.editor?(actor, build) ->
        error(socket, "Only event editors can use saved sections.")

      event == "list_saved_sections" ->
        {:reply, {:ok, %{sections: SavedSections.list(actor)}}, socket}

      lock = Hosting.page_locked(socket, event) ->
        lock

      true ->
        edit(event, build, actor, params, socket)
    end
  end

  defp edit(event, build, actor, params, socket) do
    draft = Draft.get(build.id)
    ast = Support.decode_raw_ast(Draft.ast_json(draft) || build.raw_code)

    case event do
      "save_section" ->
        # Only inline word slots are relevant here. Live store state and
        # submitted rows are deliberately never considered template material.
        overrides =
          (draft["state_overrides"] || %{})
          |> Map.filter(fn {key, _} -> Regex.match?(~r/^_c\d+$/, key) end)

        ast = Map.update(ast, "state", overrides, &Map.merge(&1, overrides))

        selector =
          if is_list(params["path"]) and is_binary(params["nid"]),
            do: Map.take(params, ~w(nid path)),
            else: params["nid"] || params["path"]

        case SavedSections.save(actor, ast, selector, params["name"]) do
          {:ok, section} -> {:reply, {:ok, %{section: section}}, socket}
          {:error, reason} -> error(socket, reason)
        end

      "install_saved_section" ->
        with {:ok, changed} <- SavedSections.install_owned(actor, ast, params),
             :ok <- Editing.node_op_semantics_ok("insert", ast, changed),
             {:ok, _draft} <-
               SavedSections.stage_install(build.id, draft, build.raw_code, changed) do
          Components.broadcast_build(
            build.id,
            {:draft_changed, %{build: build, ast: changed, can_undo: true, can_redo: false}}
          )

          {:reply, {:ok, %{ast: changed}}, Phoenix.Socket.assign(socket, :draft_session, true)}
        else
          {:error, reason} -> error(socket, reason)
        end
    end
  end

  defp error(socket, reason) do
    message = if is_binary(reason), do: reason, else: "This section cannot work at that location."
    {:reply, {:error, %{message: message, reason: message}}, socket}
  end
end
