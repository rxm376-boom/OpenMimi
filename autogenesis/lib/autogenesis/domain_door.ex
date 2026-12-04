defmodule Autogenesis.DomainDoor do
  @moduledoc """
  "ANYONE AT LINCOLN.EDU" – the third way into an event (TEAMS-PLAN §1, owner
  Sep 29 2026).

  A teacher wants the whole school able to come without making the event
  official and without typing in six hundred addresses; a business wants every
  colleague in. Neither wants the forwarded link to open it for the world. So
  the door admits by WHO YOU ARE – a proven address at the event's domain –
  not by holding the link.

  ## Who may offer it

  A host whose own CONFIRMED address is at a domain that is not a free email
  service (`domains_for/1`). The domain is theirs to open because it is where
  they are; a host at gmail.com has no school to open the event to, and
  "anyone at gmail.com" is the link with extra steps. Separate from teams
  (owner): a team event may use it like any other, and nobody needs a team.

  ## Who it admits

  `at?/2` is the one test, and it counts subdomains: a student's
  `@students.lincoln.edu` is at `lincoln.edu`. An ACCOUNT is at the domain when
  one of the addresses it has PROVEN is (`account_at?/2`: its confirmed sign-in
  address or a verified other address – never a typed one). A GUEST is at it
  once a code mailed to that inbox came back (`Autogenesis.DoorCodes`), which
  makes them a participant with source `"domain"`.

  Everywhere "anyone with the link" means open to the world – the public page,
  search, the share card's title, the embeds – this door reads as closed:
  those readers ask `visibility == "link"`, and this rung is not it.
  """

  import Ecto.Query, warn: false

  alias Autogenesis.Repo
  alias Autogenesis.Accounts.{User, UserEmail}

  # Free and consumer mailbox services, where an address says nothing about
  # which school or workplace somebody is at. Matched on the exact domain and
  # on the families below. A host at one of these is offered no door.
  @free ~w(
    gmail.com googlemail.com
    yahoo.com ymail.com rocketmail.com
    icloud.com me.com mac.com
    outlook.com hotmail.com live.com msn.com passport.com
    aol.com aim.com
    proton.me protonmail.com protonmail.ch pm.me
    gmx.com gmx.net gmx.de mail.com email.com
    zoho.com zohomail.com yandex.com yandex.ru
    fastmail.com fastmail.fm hey.com tutanota.com tuta.io
    hushmail.com mailfence.com posteo.de
    qq.com 163.com 126.com sina.com naver.com daum.net hanmail.net
    comcast.net verizon.net att.net sbcglobal.net bellsouth.net cox.net
    charter.net earthlink.net optonline.net frontier.com juno.com
    btinternet.com sky.com virginmedia.com ntlworld.com talktalk.net
    orange.fr free.fr laposte.net sfr.fr wanadoo.fr web.de t-online.de
    libero.it alice.it virgilio.it
    rediffmail.com mail.ru inbox.ru list.ru bk.ru
    privaterelay.appleid.com
  )

  # Provider families that own a domain per country (yahoo.co.uk,
  # hotmail.fr, outlook.de, live.com.au …): any domain whose first label is
  # one of these and that is a public suffix away from the name is free mail.
  @free_families ~w(yahoo hotmail outlook live gmx yandex)

  @doc "The address's domain, lowercased (`nil` for something that is not one)."
  def domain_of(email) when is_binary(email) do
    case email |> String.trim() |> String.downcase() |> String.split("@") do
      [local, domain] when local != "" and domain != "" ->
        if String.contains?(domain, ".") and not String.starts_with?(domain, ".") and
             not String.ends_with?(domain, "."),
           do: domain

      _ ->
        nil
    end
  end

  def domain_of(_), do: nil

  @doc "Is this domain a free or consumer mail service?"
  def free?(domain) when is_binary(domain) do
    d = String.downcase(domain)

    d in @free or
      Enum.any?(@free, &String.ends_with?(d, "." <> &1)) or
      free_family?(d)
  end

  def free?(_), do: true

  defp free_family?(d) do
    # Only a country's own suffix after the name – `yahoo.fr`, `hotmail.co.uk`,
    # `outlook.com.au` – never somebody's subdomain (`live.lincoln.edu`).
    case String.split(d, ".") do
      [first, _tld] -> first in @free_families
      [first, second, _tld] when second in ~w(co com) -> first in @free_families
      _ -> false
    end
  end

  @doc """
  Is `email` at `domain` – the domain itself or any subdomain of it?
  `students.lincoln.edu` is at `lincoln.edu`; `notlincoln.edu` is not.
  """
  def at?(email, domain) when is_binary(email) and is_binary(domain) and domain != "" do
    case domain_of(email) do
      nil -> false
      d -> within?(d, String.downcase(domain))
    end
  end

  def at?(_, _), do: false

  defp within?(d, domain), do: d == domain or String.ends_with?(d, "." <> domain)

  @doc """
  The addresses this account has PROVEN, lowercased: its sign-in address once
  confirmed, and every verified other address. A typed address is never here.
  """
  def proven_emails(%User{} = user) do
    primary = if user.confirmed_at, do: [UserEmail.normalize(user.email)], else: []

    others =
      from(e in UserEmail, where: e.user_id == ^user.id and not is_nil(e.verified_at), select: e.email)
      |> Repo.all()
      |> Enum.map(&UserEmail.normalize/1)

    (primary ++ others) |> Enum.reject(&is_nil/1) |> Enum.uniq()
  end

  def proven_emails(user_id) when is_integer(user_id) do
    case Repo.get(User, user_id) do
      %User{} = u -> proven_emails(u)
      _ -> []
    end
  end

  def proven_emails(_), do: []

  @doc """
  The domains this person may open an event to: the domain of each proven
  address that is not free mail, in the order the addresses were proven.
  """
  def domains_for(user) do
    user
    |> proven_emails()
    |> Enum.map(&domain_of/1)
    |> Enum.reject(&(is_nil(&1) or free?(&1)))
    |> Enum.uniq()
  end

  @doc "May this person open an event to `domain`?"
  def may_offer?(user, domain) when is_binary(domain),
    do: String.downcase(String.trim(domain)) in domains_for(user)

  def may_offer?(_, _), do: false

  @doc "Has this account proven an address at `domain`?"
  def account_at?(user, domain) when is_binary(domain) and domain != "" do
    user |> proven_emails() |> Enum.any?(&at?(&1, domain))
  end

  def account_at?(_, _), do: false

  @doc "The door a build carries, or nil when it is on another rung."
  def of(%{visibility: "domain", door_domain: d}) when is_binary(d) and d != "", do: d
  def of(_), do: nil

  @doc "The words the rung is called by: \"Anyone at lincoln.edu\"."
  def label(domain) when is_binary(domain) and domain != "", do: "Anyone at " <> domain
  def label(_), do: "Anyone at your school or work"
end
