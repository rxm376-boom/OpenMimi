defmodule Autogenesis.ProfilePrimitiveValidator do
  @moduledoc """
  PROFILE PRIMITIVES guard (Phase 3): never build an INPUT for something the
  platform profile already knows. A build that asks its user to type their
  own Venmo/Instagram/... handle into app state is re-collecting registry
  data the primitives already serve:

    * display / links / tip buttons → owner-fill  `$profile.owner.<field>`
    * stamping onto records at dispatch → caller-stamp `$context.caller_<field>`

  DELIBERATELY CONSERVATIVE (the platform's validator philosophy: under-flag,
  never reject a working app): an input is flagged ONLY when its bind's LEAF
  key is exactly a registry field, optionally wrapped in the unambiguous
  self-referential forms — my_<field>, owner_<field>, <field>_handle,
  <field>_link, <field>_url, and their combinations. A "guest_venmo" or
  "payer_venmo" capture (a legitimate ask — guests have no registry) is NOT
  flagged.
  """

  @social_fields Autogenesis.Accounts.User.social_fields()

  @input_types ~w(TextInput TextArea SearchInput)

  # my_venmo | owner_venmo | venmo | venmo_handle | my_venmo_link | ...
  @bind_pattern ~r/^(?:my_|owner_)?(#{Enum.join(Autogenesis.Accounts.User.social_fields(), "|")})(?:_handle|_link|_url|_username)?$/

  # CAPABILITY LAYER (Phase 3): the identity group (pronouns). Same conservative
  # discipline — only the unambiguous self-referential leaf forms
  # (my_pronouns | owner_pronouns | pronouns) flag; a legit "guest_pronouns"
  # capture does not. Name/avatar are intentionally NOT guarded here: a bare
  # "name" bind is far too generic (event name, pet name, …) to flag safely.
  @identity_pattern ~r/^(?:my_|owner_)?(#{Enum.join(Autogenesis.Accounts.User.identity_fields(), "|")})$/

  # CAPABILITY LAYER (Phase 5): payment handles are mediated — never collected in
  # an input. Guards my_paypal | owner_paypal | paypal | *_handle (venmo/cashapp
  # are also caught by @bind_pattern as legacy socials; harmless overlap).
  @payment_pattern ~r/^(?:my_|owner_)?(#{Enum.join(Autogenesis.Accounts.User.payment_fields(), "|")})(?:_handle|_link|_url|_username)?$/

  # GENERIC PAY-LINK anti-pattern: a build reinventing payment collection with its
  # own hand-pasted URL field — payment_link, pay_link, payout_url, … — rather
  # than the profile primitive. Named-handle patterns above miss it (the field
  # isn't "venmo", and its INPUT often binds a generic $local.pay_draft), so this
  # is caught two ways: a direct input bind to such a key, AND an update_state /
  # set_local write whose TARGET is such a key (the actual "save the link" step).
  # "payments" (a records list) does NOT match — the suffix must be link/url.
  @generic_pay_pattern ~r/^(?:my_|owner_)?(?:payment|pay|payout)_?(?:link|url)$/
  @write_types ~w(update_state set_local_fields set_local)

  def validate(ast) when is_map(ast) do
    # reduce_nodes/3 takes the WHOLE ast and finds the roots itself. It used to
    # be handed each root, found no roots inside a node, and returned [] — so
    # no input bind was ever checked.
    ui_errors = Autogenesis.AstWalker.reduce_nodes(ast, [], &check_node/2)

    errors = collect_pay_targets(Map.get(ast, "actions", %{}), ui_errors)

    case Enum.uniq(errors) do
      [] -> :ok
      msgs -> {:error, msgs}
    end
  end

  def validate(_), do: :ok

  # Scan the actions map (not walked by the UI reducer) for a write whose target
  # is a hand-pasted payment-link key.
  defp collect_pay_targets(%{"type" => t, "target" => target} = node, acc)
       when t in @write_types and is_binary(target) do
    acc = if pay_link_leaf?(target), do: [pay_link_error(target) | acc], else: acc
    Enum.reduce(Map.values(node), acc, &collect_pay_targets/2)
  end

  defp collect_pay_targets(node, acc) when is_map(node),
    do: Enum.reduce(Map.values(node), acc, &collect_pay_targets/2)

  defp collect_pay_targets(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_pay_targets/2)

  defp collect_pay_targets(_other, acc), do: acc

  defp pay_link_leaf?(s),
    do: Regex.match?(@generic_pay_pattern, s |> String.split(".") |> List.last() |> String.downcase())

  defp check_node(node, acc) when is_map(node) do
    with type when type in @input_types <- node["type"],
         bind when is_binary(bind) <- node["bind"],
         leaf <- bind |> String.split(".") |> List.last() |> String.downcase() do
      cond do
        match = Regex.run(@bind_pattern, leaf) -> [social_error(bind, Enum.at(match, 1)) | acc]
        match = Regex.run(@payment_pattern, leaf) -> [payment_error(bind, Enum.at(match, 1)) | acc]
        match = Regex.run(@identity_pattern, leaf) -> [identity_error(bind, Enum.at(match, 1)) | acc]
        Regex.match?(@generic_pay_pattern, leaf) -> [pay_link_error(bind) | acc]
        true -> acc
      end
    else
      _ -> acc
    end
  end

  defp check_node(_node, acc), do: acc

  defp social_error(bind, field) do
    "Input bound to \"#{bind}\" re-collects the platform #{field} handle. " <>
      "The profile registry already knows it — bind the display to " <>
      "\"$profile.owner.#{field}\" (or use SocialRow), and stamp records with " <>
      "\"$context.caller_#{field}\" at dispatch. Remove this input; the platform " <>
      "shows the owner an add-your-#{field} chip automatically when it's unset."
  end

  defp payment_error(bind, field) do
    "Input bound to \"#{bind}\" collects a member's #{field} handle. " <>
      "Payment handles are MEDIATED — never collect them. To let one member pay " <>
      "another, use the \"pay_member\" / \"request_from_member\" action against a " <>
      "member id; the platform resolves the handle and opens a branded deep link. " <>
      "(The owner's own tip link is the exception: open_url to " <>
      "\"$profile.owner.#{field}\".) Remove this input."
  end

  defp pay_link_error(ref) do
    "\"#{ref}\" stores a hand-pasted payment LINK. Don't — the platform already " <>
      "holds the owner's Venmo/Cash App/PayPal in their profile. A PayButton with " <>
      "no \"link\" pays via $profile.owner.venmo/cashapp/paypal automatically; for a " <>
      "plain tip link use open_url to \"https://venmo.com/$profile.owner.venmo\". " <>
      "Remove this payment-link field, its input, and its owner-only save action."
  end

  defp identity_error(bind, field) do
    "Input bound to \"#{bind}\" re-collects the platform #{field}. " <>
      "The profile already knows it — bind the display to " <>
      "\"$profile.owner.#{field}\", and stamp records with " <>
      "\"$context.caller_#{field}\" at dispatch. Remove this input; the platform " <>
      "manages it in profile settings."
  end

  @doc "The guarded registry fields (mirror of Accounts.User.social_fields/0)."
  def social_fields, do: @social_fields
end
