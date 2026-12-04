defmodule Mix.Tasks.Mimi.Reference do
  use Mix.Task

  @shortdoc "Write Mimi's versioned public authoring reference as JSON"
  @requirements ["compile"]
  @moduledoc """
  Export the same static language reference, recipes, sample templates and tool
  schemas returned by Mimi's MCP server. The command reads the checkout and
  runs without the application server, a database or a model provider.

      mix mimi.reference /tmp/mimi-reference-v1.json
  """

  @impl Mix.Task
  def run([path]) do
    snapshot = Autogenesis.AgentReference.export()
    File.write!(path, [Jason.encode_to_iodata!(snapshot), "\n"])
    Mix.shell().info("Wrote #{length(snapshot.resources)} reference entries to #{path}")
  end

  def run(_), do: Mix.raise("Usage: mix mimi.reference PATH")
end
