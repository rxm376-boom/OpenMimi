defmodule Autogenesis.ScopedReference do
  @moduledoc "Stable discovery and explicit contract reads for Mimi's hosted subtree author."
  alias Autogenesis.{AgentReference, AI, CapabilityRegistry, ComponentReference}
  @kinds ~w(component action derivation construct formatter guide recipe topic intent)
  @max_reads 8

  def data_contract do
    """
    A data-only collection_views.<name> declares collection and optional static
    where/order_by/order/limit. It compiles to state, load_<name> and a mount.
    Render its state target separately. For guest agents to submit a custom
    collection_insert, bind visible bounded input controls to $local fields and
    let the server stamp the participant identity. See construct:collection_views.
    """
  end

  def index do
    components = ComponentReference.component_names() -- ComponentReference.retired_from_index()

    """
    Build a declarative subtree. Keep device inputs in $local, shared event values
    in $state, and durable participant records in collections with server-owned
    identity. Bind each control to a declared action; a derived value declares
    its from kind. Preserve the platform's RSVP, financial controls and audience
    boundaries. Bind a List's data_source and supply its row template. For a new
    collection view or schema outside this subtree contract, escalate to the full
    builder. A bounded visible input bound to $local lets a guest agent supply
    that field to an actor-stamped collection_insert.

    COMPONENTS: #{Enum.join(components, ", ")}
    ACTIONS: #{Enum.join(CapabilityRegistry.teachable_actions(), ", ")}
    DERIVATIONS: #{Enum.join(CapabilityRegistry.derivations(), ", ")}
    For exact props, payloads, parameters or worked examples, return decision
    "reference" with reference_ids such as ["component:List","action:collection_upsert"].
    You may also read guide:bindings, guide:custom_interactions, construct:scopes,
    or formatter:date. Request several together. Use "broad_reference" when the
    specific contracts don't cover what you need.
    """
  end

  def call(system, message, tool) do
    options = [max_tokens: 4096, cache: true, model: AI.intake_model(), receive_timeout: 60_000]

    tool =
      tool
      |> update_in(
        [:input_schema, "properties", "decision", "enum"],
        &(&1 ++ ["reference", "broad_reference"])
      )
      |> put_in([:input_schema, "properties", "reference_ids"], %{
        "type" => "array",
        "maxItems" => @max_reads,
        "items" => %{"type" => "string", "maxLength" => 96}
      })

    answer(system, message, tool, options, 0)
  end

  defp answer(system, message, tool, options, round) do
    case AI.tool_call(system, message, tool, options) do
      {:ok, %{"decision" => decision} = reply, usage}
      when decision in ["reference", "broad_reference"] ->
        AI.add_aux_usage(usage, :scoped)
        docs = if decision == "reference" && round < 2, do: documents(reply["reference_ids"])

        if is_binary(docs) do
          answer(system, message <> "\nEXACT MIMI CONTRACTS:\n" <> docs, tool, options, round + 1)
        else
          # Final opportunity with the original reference. It is available for uncommon
          # combinations and when a requested symbol does not exist on this installation.
          final =
            update_in(
              tool,
              [:input_schema, "properties", "decision", "enum"],
              &(&1 -- ["reference", "broad_reference"])
            )

          AI.tool_call(system <> "\n" <> AI.authoring_reference(), message, final, options)
        end

      other ->
        other
    end
  end

  defp documents(ids) when is_list(ids) and length(ids) in 1..@max_reads do
    entries =
      Enum.map(Enum.uniq(ids), fn
        id when is_binary(id) and byte_size(id) <= 96 ->
          with [kind, _] when kind in @kinds <- String.split(id, ":", parts: 2),
               {:ok, entry} <- AgentReference.call("get_reference", %{"id" => id}, nil) do
            Map.drop(entry, [:version, :uri, :title, :related])
          else
            _ -> nil
          end

        _ ->
          nil
      end)

    if Enum.all?(entries, &is_map/1), do: Jason.encode!(entries)
  end

  defp documents(_), do: nil
end
