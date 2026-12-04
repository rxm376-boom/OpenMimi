defmodule Autogenesis.SubjectModelValidator do
  @moduledoc """
  SUBJECT guard: a person the app TRACKS but who never opens it — the kid on a
  parent's chore chart, a patient on a caseload, a classroom roster. A subject is
  DATA, not identity: a durable collection record shaped
  `{"id","kind":"subject","name",...}`. It is never `$context.caller_id` and never
  carries a role. (Assign work to it by id: `"assignee_id":"$action_payload.
  subject_id"`.) A subject MAY later be promoted to a real member — a platform
  seam — but until then it is pure data.

  TWO MIS-MODELINGS THIS CATCHES, both of which smuggle identity into a subject:

    1. A subject stamped with the caller as its OWN identity — `"kind":"subject"`
       on a map whose `"id"` (or `"caller_id"`) is `$context.caller_id`. A subject
       is not the person viewing the app; its id is a generated record id.
    2. A subject node carrying a platform role GATE — `visible_roles` /
       `open_to` on the same `"kind":"subject"` map. Subjects have no roles;
       roles belong to members. (Bare `role`/`roles` are NOT flagged — a subject
       record may legitimately hold domain data named "role", e.g. a cast member's
       part; only the unambiguous gate keywords flag.)

  DELIBERATELY CONSERVATIVE (under-flag, never reject a working app): fires ONLY on
  a map explicitly marked `"kind" => "subject"`. Plain collection data the author
  didn't tag is never touched. Runs in the binding-validation slot — no extra
  plumbing.

  DECLARED-TOPOLOGY CHECKS (Process :gen_subject_model): when the pipeline knows
  the build's declared subject model (user answer / confident intake), this
  validator additionally enforces the one contract that heuristics could never
  reach — a coherent-but-wrong topology. Today that is exactly one rule, chosen
  for precision:

    * shared_device (pass-and-play, ONE device): the AST must not bind viewer
      identity anywhere. Every player is literally the same caller, so
      `$context.caller_id`/`caller_name` gates, the `mine` derivation,
      `own_only`, and role gates all lock the app to whichever player joined
      first. These are unambiguous on this topology — a legitimate use does not
      exist — so flagging them can never reject a working app.

  With no declared model in the process (legacy builds, direct validator runs,
  tests), the declared checks are skipped entirely and behaviour is identical to
  the heuristic-only validator.
  """

  # Only platform GATE keywords — never legitimate domain data on a record.
  @role_keys ~w(visible_roles open_to)
  # A subject's OWN identity keys. `created_by` is intentionally excluded: a
  # subject's author IS the manager (server-stamped as the caller), so
  # created_by == caller is correct, not a leak.
  @identity_keys ~w(id subject_id)

  def validate(ast) when is_map(ast) do
    case Enum.uniq(scan(ast, []) ++ declared_topology_errors(ast)) do
      [] -> :ok
      msgs -> {:error, msgs}
    end
  end

  def validate(_), do: :ok

  # ---- declared-topology enforcement (shared_device only, see moduledoc) ----

  defp declared_topology_errors(ast) do
    case Process.get(:gen_subject_model) do
      "shared_device" -> shared_device_errors(ast)
      _ -> []
    end
  end

  # Identity constructs that cannot be right on a one-device app. String scan
  # over the encoded document: cheap, total, and exactly as precise as a walk —
  # these tokens have no legitimate homonym anywhere in an AST.
  defp shared_device_errors(ast) do
    json = Jason.encode!(ast)

    [
      {String.contains?(json, "$context.caller"),
       "This build is declared shared_device (pass-and-play on ONE device), but it " <>
         "binds viewer identity ($context.caller_*). Every player IS the same caller " <>
         "on this topology, so identity-gated UI locks out everyone after the first " <>
         "player. Model players as a $state array of seats/names plus a turn index, " <>
         "and drop the $context binding."},
      {String.contains?(json, "\"from\":\"mine\"") or String.contains?(json, "\"from\": \"mine\""),
       "This build is declared shared_device, but uses the \"mine\" derivation. " <>
         "\"Mine\" filters by caller identity, and every player shares one caller here " <>
         "— it returns the same rows for everyone. Filter by the ACTIVE SEAT instead: " <>
         "keep a turn/seat key in $state and use array_filter on the seat's id."},
      {String.contains?(json, "\"own_only\""),
       "This build is declared shared_device, but marks actions own_only. Ownership " <>
         "is caller identity, and all players share one caller — own_only either " <>
         "blocks nobody or everybody. Remove it; on a shared device the seats " <>
         "themselves are the access model."},
      {String.contains?(json, "\"open_to\""),
       "This build is declared shared_device, but opens actions with open_to. " <>
         "Roles attach to people, and a pass-and-play app has exactly one " <>
         "of those. Remove the gates; per-player differences belong on the seat " <>
         "rows in $state."}
    ]
    |> Enum.filter(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
  rescue
    # Encoding failure or any surprise: skip the declared checks rather than
    # fail a build over an advisory layer.
    _ -> []
  end

  # Walk every map/list; a map tagged kind:"subject" is checked for the two
  # identity-leak shapes before recursing into its children.
  defp scan(node, acc) when is_map(node) do
    acc = if subject?(node), do: check_subject(node, acc), else: acc
    Enum.reduce(Map.values(node), acc, &scan/2)
  end

  defp scan(list, acc) when is_list(list), do: Enum.reduce(list, acc, &scan/2)
  defp scan(_other, acc), do: acc

  defp subject?(%{"kind" => "subject"}), do: true
  defp subject?(_), do: false

  defp check_subject(node, acc) do
    acc =
      Enum.reduce(@identity_keys, acc, fn key, a ->
        case Map.get(node, key) do
          v when is_binary(v) -> if caller_identity?(v), do: [identity_error(key) | a], else: a
          _ -> a
        end
      end)

    Enum.reduce(@role_keys, acc, fn key, a ->
      if Map.has_key?(node, key), do: [role_error(key) | a], else: a
    end)
  end

  defp caller_identity?(v), do: String.starts_with?(v, "$context.caller")

  defp identity_error(key) do
    "A record marked \"kind\":\"subject\" sets its \"#{key}\" from the caller " <>
      "identity ($context.caller*). A subject is someone the app TRACKS, not the " <>
      "person viewing it — its id is a generated record id, and its author " <>
      "(created_by) is the manager who added it. Don't bind a subject's identity " <>
      "to $context; if you need the current user AS a member, that's a member, not " <>
      "a subject."
  end

  defp role_error(key) do
    "A record marked \"kind\":\"subject\" carries a \"#{key}\" gate. Subjects have " <>
      "no roles — roles belong to members (people who open the app). Model the " <>
      "subject as plain data; if this person needs their own role-gated view, " <>
      "promote them to a member instead of tagging a subject with a role."
  end
end
