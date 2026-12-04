defmodule Autogenesis.SavedSections do
  @moduledoc "Host-owned reusable sections. Event authorization is checked at the draft entry point."
  import Ecto.Query
  alias Autogenesis.{Repo, SavedSections.Fragment, SavedSections.Section}

  def list(user_id) when is_integer(user_id) do
    from(s in Section, where: s.user_id == ^user_id, order_by: [desc: s.inserted_at, desc: s.id])
    |> Repo.all()
    |> Enum.map(&summary/1)
  end

  def list(_), do: []

  def save(user_id, tree, selector, name) when is_integer(user_id) and is_binary(name) do
    name = String.trim(name)

    with true <- String.length(name) in 1..64,
         {:ok, fragment} <- Fragment.capture(tree, selector),
         {:ok, row} <- Repo.insert(%Section{user_id: user_id, name: name, fragment: fragment}) do
      {:ok, summary(row)}
    else
      false -> {:error, "Give your section a name of 1 to 64 characters."}
      error -> error
    end
  end

  def save(_, _, _, _), do: {:error, "Sign in and choose a name for the section."}

  def install_owned(user_id, tree, %{"id" => id} = args) when is_integer(user_id) do
    with {:ok, uuid} <- Ecto.UUID.cast(id),
         %Section{fragment: fragment} <- Repo.get_by(Section, id: uuid, user_id: user_id) do
      Fragment.install(tree, fragment, args)
    else
      _ -> {:error, "This section is not in your library."}
    end
  end

  def install_owned(_, _, _), do: {:error, "Choose a section from your library."}

  @doc "Atomically stage the verified result only if the event still has the editor’s original draft."
  def stage_install(build_id, expected_draft, expected_raw, new_ast) do
    alias Autogenesis.Builds.Draft
    alias Autogenesis.Sandbox.{Build, Store}

    Repo.transaction(fn ->
      # The build protects a concurrent publication, including the first install
      # before a draft row exists. The store row protects concurrent staging.
      raw =
        Repo.one!(
          from b in Build, where: b.id == ^build_id, lock: "FOR UPDATE", select: b.raw_code
        )

      Repo.insert!(%Store{build_id: build_id, key: "draft", value: %{"active" => false}},
        on_conflict: :nothing,
        conflict_target: [:build_id, :key]
      )

      row =
        Repo.one!(
          from s in Store,
            where: s.build_id == ^build_id and s.key == "draft",
            lock: "FOR UPDATE",
            select: s.value
        )

      current = if row["active"] == true, do: row, else: nil

      if current != expected_draft or raw != expected_raw,
        do:
          Repo.rollback("Another editor changed the page. Refresh it before adding this section.")

      Autogenesis.ReadScope.forget({:store, build_id, "draft"})
      Draft.put_ast(build_id, Jason.encode!(new_ast), "node_op")
    end)
  end

  defp summary(row) do
    %{
      "id" => row.id,
      "name" => row.name,
      "settings" => row.fragment["settings"],
      "delivery" => row.fragment["delivery"]
    }
  end
end
