defmodule AutogenesisWeb.DoorController do
  @moduledoc """
  THE DOMAIN DOOR FOR A GUEST (TEAMS-PLAN §1) – two unauthenticated JSON
  doors, because somebody standing at the door of an event open to "anyone at
  lincoln.edu" has no account and no channel: the join refused them.

      POST /api/v1/public/door/code    {build_id, share_token, email, name}
      POST /api/v1/public/door/verify  {build_id, share_token, email, code}

  Both need the event's share token – what every address hands over – so an id
  walked to sends no mail and says nothing. `code` answers the masked address;
  `verify` answers `invite`, the guest's own invitation code, which the app
  joins with (the path every invited guest's link already takes). The rules
  are `Autogenesis.DoorCodes`'; this reads params, throttles and speaks.
  """
  use AutogenesisWeb, :controller

  alias Autogenesis.{DoorCodes, Sandbox, SpamGuard, Visibility}

  def code(conn, %{"build_id" => id, "share_token" => token, "email" => email} = params) when is_binary(email) do
    email = email |> String.trim() |> String.downcase()

    with {:ok, build} <- door_build(id, token),
         true <- SpamGuard.allow?({:door_code_ip, ip(conn)}, [{10, 3_600}, {40, 86_400}]) || :limited,
         true <- SpamGuard.allow?({:door_code, build.id, email}, [{1, 60}, {5, 86_400}]) || :limited,
         true <- SpamGuard.allow?({:door_code_build, build.id}, [{60, 3_600}]) || :limited do
      case DoorCodes.send_code(build, email, params["name"]) do
        {:ok, hint} ->
          json(conn, %{"email_hint" => hint})

        {:error, reason} ->
          track_failed(build, "send", reason)
          refuse(conn, reason)
      end
    else
      :limited -> refuse(conn, :rate_limited)
      _ -> refuse(conn, :not_door)
    end
  end

  def code(conn, _params), do: refuse(conn, :invalid)

  def verify(conn, %{"build_id" => id, "share_token" => token, "email" => email, "code" => code}) when is_binary(email) do
    with {:ok, build} <- door_build(id, token),
         true <- SpamGuard.allow?({:door_verify_ip, ip(conn)}, [{30, 3_600}]) || :limited do
      case DoorCodes.verify(build, email, code) do
        {:ok, invite} ->
          Autogenesis.Funnel.track("door_code_verified", %{build_id: build.id, props: %{"subject" => "guest"}})
          json(conn, %{"invite" => invite})

        {:error, reason} ->
          track_failed(build, "verify", reason)
          refuse(conn, reason)
      end
    else
      :limited -> refuse(conn, :rate_limited)
      _ -> refuse(conn, :not_door)
    end
  end

  def verify(conn, _params), do: refuse(conn, :invalid)

  # Only an event on the domain rung, and only with its own address.
  defp door_build(id, token) do
    with {n, ""} <- Integer.parse(to_string(id)),
         %Sandbox.Build{visibility: "domain"} = build <- Sandbox.get_build(n),
         true <- Visibility.token_matches?(build, token) do
      {:ok, build}
    else
      _ -> :error
    end
  end

  defp ip(conn), do: conn.remote_ip |> :inet.ntoa() |> to_string()

  defp track_failed(build, step, reason) do
    Autogenesis.Funnel.track("door_code_failed", %{
      build_id: build.id,
      props: %{"step" => step, "reason" => to_string(reason)}
    })
  end

  defp refuse(conn, reason) do
    {status, message} = words(reason)
    conn |> put_status(status) |> json(%{"error" => message, "reason" => to_string(reason)})
  end

  defp words(:not_at_domain), do: {422, "That address isn't at the right school or workplace for this event."}
  defp words(:invalid), do: {422, "That doesn't look like an email address."}
  defp words(:no_name), do: {422, "Add your name – it's what the host sees."}
  defp words(:has_account), do: {409, "That address has a Mimi account – sign in with it and you're in."}
  defp words(:removed), do: {403, Autogenesis.EventBans.refusal()}
  defp words(:wrong_code), do: {401, "That code isn't right – check the latest email."}
  defp words(:no_code), do: {401, "That code expired. Send a new one."}
  defp words(:too_many_tries), do: {429, "Too many tries – send a new code."}
  defp words(:rate_limited), do: {429, "A code is already on its way – check your inbox."}
  defp words(:not_door), do: {404, "This event isn't open that way any more."}
  defp words(_), do: {500, "Couldn't do that just now – try again."}
end
