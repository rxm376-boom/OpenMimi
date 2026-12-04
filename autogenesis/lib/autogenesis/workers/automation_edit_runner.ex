defmodule Autogenesis.Workers.AutomationEditRunner do
  @moduledoc """
  One automation's page edit, off the state write that fired it
  (`Autogenesis.AutomationEdit.run/3`).

  max_attempts 2: the edit itself is deterministic, and the one model call it
  can make (reconciling a plan the page has outgrown) is spent at most once
  per fire – a second failure is a stuck edit the desk names, not a loop.
  """

  use Oban.Worker, queue: :default, max_attempts: 2

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"build_id" => build_id, "edit_id" => edit_id}}) when is_integer(build_id) and is_binary(edit_id) do
    Autogenesis.AutomationEdit.run(build_id, edit_id)
    :ok
  end

  def perform(_job), do: :ok
end
