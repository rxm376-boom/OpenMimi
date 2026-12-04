defmodule Autogenesis.Attribution do
  @moduledoc """
  WHO WROTE THIS, on every message that leaves the platform in somebody's name.

  Her rule, and the product argument behind it: the point of the manager is
  that the HOST does not have to be the nagger. If a reminder arrives looking
  like the host wrote it, the host is still the nagger and the feature bought
  nothing. So a guest is always told when the words are Mimi's, even though
  they are written in the host's voice and sent under the host's name.

  ATTRIBUTION FOLLOWS AUTHORSHIP, NOT WHO PRESSED SEND. A nudge Mimi drafted
  and the host tapped is still Mimi's words: the guest cannot tell whether
  anybody tapped, so tagging by who decided would leave the host wearing the
  nagger's role on nearly every message. A message the host typed themselves
  is theirs and carries nothing.

  WHY A PREFIX AND NOT A SIGN-OFF. `Notifications.dispatch(:push, ...)` uses
  the message as the push TITLE, and a title truncates — a sign-off is the
  first thing a device cuts, so the one line that says who is talking would be
  the one line nobody reads. The room is different and is left alone:
  `BuildMessages.post_as_mimi/3` already stamps a real signature on a real
  message row, which is better than any prefix.

  THE DEFAULT IS SILENCE. Anything that does not declare itself carries no
  tag, so a path nobody has taught reads exactly as it does today. The other
  direction would be worse than the gap it closes: tagging by default puts
  Mimi's name on sentences a person typed, which is a false statement to a
  guest rather than a missing one.
  """

  @doc """
  Whether a delivery's data says the words are Mimi's: `"written_by"` on a
  send she drafted (`MimiIntro.data/3`), `"sender"` on her post in the chat
  (`ChatDelivery.chat_push_data/2`). Read from the data a sender declared,
  never from the text – a host can type "Mimi:" and a guest can be called
  Mimi, and neither is her.
  """
  def from_mimi?(%{} = data), do: data["written_by"] == "mimi" or data["sender"] == "mimi"
  def from_mimi?(_), do: false

  @doc """
  THE MIMI STAR outside the app (owner, Sep 24 2026): the calm star in its
  disc, beside her words in an email and as the icon of her web push. Drawn by
  the app's `tool/mimi_star.py` and served from the web app's root, which
  every deploy keeps (`tool/build_web.py` ROOT_KEEP).
  """
  def mimi_star_url do
    Application.get_env(:autogenesis, :public_web_base_url, "http://localhost:3000") <> "/icons/mimi-star-192.png"
  end

  @doc """
  The line for a message Mimi wrote on this host's behalf, or nil.

  One writer for these words, so the four send paths cannot come to word it
  differently — the divergence this codebase has paid for more than once.
  """
  def line(build) do
    case host_name(build) do
      nil -> "Mimi"
      name -> "Mimi, for #{name}"
    end
  end

  @doc """
  Stamp a message with its authorship. `"mimi"` prefixes; anything else — a
  host's own words, or a path that has not declared itself — is returned
  untouched.
  """
  def stamp(message, written_by, build)

  # Nothing to attribute. The executor already refuses to send an empty
  # message, but a tag on its own would BE a message, so this refuses too
  # rather than relying on the one caller that happens to check.
  def stamp("", _written_by, _build), do: ""

  def stamp(message, "mimi", build) when is_binary(message) do
    tag = line(build)

    # Already carrying it (a re-send, or a caller that stamped) — never twice.
    if String.starts_with?(message, tag <> ":") do
      message
    else
      tag <> ": " <> message
    end
  end

  def stamp(message, _written_by, _build), do: message

  # Public for `Autogenesis.MimiIntro`, which names the same host in the
  # introduction line and must not come to name them differently.
  @doc false
  def host_name(build)

  # TEAMS-PLAN §2: the HOST – the team, on a team event.
  def host_name(%{owner_id: owner_id} = build) when is_integer(owner_id) do
    case Autogenesis.Repo.get(Autogenesis.Accounts.User, Autogenesis.Teams.host_id(build) || owner_id) do
      %Autogenesis.Accounts.User{} = u -> Autogenesis.Accounts.User.signature_name(u)
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def host_name(build_id) when is_integer(build_id) do
    case Autogenesis.Sandbox.get_build(build_id) do
      %{} = build -> host_name(build)
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def host_name(_), do: nil
end
