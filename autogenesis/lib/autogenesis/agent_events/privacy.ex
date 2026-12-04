defmodule Autogenesis.AgentEvents.Privacy do
  @moduledoc """
  Contact and secret minimization for delegated event reads. The host's human
  channel may read a roster's contact fields. Discovery, summaries and display
  labels shared with an agent use this additional purpose-specific projection.
  """

  alias Autogenesis.StateProjection

  @secret_fields ~w(password passcode pin_code door_code token access_token refresh_token
                    api_key auth_key credential credentials secret ssn credit_card card_number
                    private_note private_notes home_address personal_address emergency_contact
                    member_key customer_token guest_token participant_token ip_address)
  @email ~r/[\p{L}\p{N}.!#$%&'*+\/=?^_`{|}~-]+@[\p{L}\p{N}-]+(?:\.[\p{L}\p{N}-]+)+/iu
  @scheme ~r/\b(?:mailto|tel|sms|facetime):|\b(?:bearer|basic)\s+[A-Za-z0-9+_\/.=-]{8,}/i
  @iso ~r/\b\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d\d:\d\d)?)?\b/
  @phone ~r/(?<![\p{L}\p{N}_])(?:\+\s*)?\(?\d{1,4}(?:[\s().-]*\d){5,14}(?![\p{L}\p{N}_])/u

  def sensitive_key?(key) when is_binary(key) do
    key
    |> String.split(~r/[.\[\]\/]/, trim: true)
    |> Enum.any?(fn part ->
      name = part |> Macro.underscore() |> String.downcase() |> String.replace(~r/[\s-]+/, "_")

      StateProjection.pii_field?(name) or name in @secret_fields or
        Enum.any?(
          ~w(_password _passcode _secret _access_token _api_key),
          &String.ends_with?(name, &1)
        )
    end)
  end

  def sensitive_key?(_), do: false

  def safe_text(value, field \\ nil)

  def safe_text(value, field) when is_binary(value) do
    if sensitive_key?(field) or contact?(value), do: nil, else: value
  end

  def safe_text(_, _), do: nil

  defp contact?(text) do
    Regex.match?(@email, text) or Regex.match?(@scheme, text) or phone_contacts(text) != []
  end

  @doc "Keep the surrounding words in a room message when removing contact details."
  def without_contacts(text) when is_binary(text) do
    text = text |> String.replace(@email, "[omitted]") |> String.replace(@scheme, "[omitted]")
    Enum.reduce(phone_contacts(text), text, &String.replace(&2, &1, "[omitted]"))
  end

  defp phone_contacts(text) do
    for [candidate] <- Regex.scan(@phone, Regex.replace(@iso, text, " ")),
        digits = candidate |> String.replace(~r/\D/, "") |> byte_size(),
        digits in 10..15 or (digits in 7..9 and Regex.match?(~r/[ (.)+-]/, candidate)),
        do: candidate
  end

  @doc "Remove contact-bearing fields and strings from bounded event summaries."
  def redact(value) when is_map(value) and not is_struct(value) do
    for {key, v} <- value,
        not sensitive_key?(to_string(key)) and not is_nil(safe_text(to_string(key))),
        into: %{},
        do: {key, redact(v)}
  end

  def redact(value) when is_list(value), do: Enum.map(value, &redact/1) |> Enum.reject(&is_nil/1)
  def redact(value) when is_binary(value), do: safe_text(value)
  def redact(value), do: value

  @doc "Whether a data label refers to a restricted field, including a field explicitly scoped by the page."
  def display_field?(source, field, scopes) do
    not sensitive_key?(source) and not sensitive_key?(field) and
      not is_map(get_in(scopes || %{}, [source, "hide_fields", field]))
  end
end
