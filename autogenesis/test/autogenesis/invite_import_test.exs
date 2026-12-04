defmodule Autogenesis.InviteImportTest do
  @moduledoc """
  INVITE-IMPORT — a guest list the host already keeps somewhere else.

  The upload half was built long ago for a different feature: the picker
  already accepts CSV/TSV, `Uploads` already allows the kind, and `ingest_csv`
  already proves upload -> presign -> fetch -> parse. What was missing was
  where it TERMINATES.

  Two things are worth pinning here. The first is that a guest list is NOT
  the dataset `parse/1` reads: it very often has no header at all, and
  consuming row 1 there drops the first person on the list — the one failure
  nobody notices, because the file still imports and still reports a number.
  The second is the CAP, which is the point of the bulk door rather than a
  detail: the single-invite door had no cap and no rate limit at all, so a
  parsed file of a thousand rows against an unthrottled mail provider was the
  real risk in building this.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.CsvIngest
  alias Autogenesis.Invites

  defp read!(csv) do
    {:ok, r} = CsvIngest.contacts(csv)
    r
  end

  @channel Path.join(~w(lib autogenesis_web channels build_channel.ex))

  defp channel_source, do: Autogenesis.SourceText.read!(@channel)

  describe "a list with no header" do
    test "the first row is a guest, not a header" do
      r = read!("ana@example.com\nbo@example.com\ncy@example.com\n")
      assert length(r.contacts) == 3
      assert hd(r.contacts).email == "ana@example.com"
    end

    test "no name is invented from an address" do
      r = read!("ana@example.com\n")
      assert hd(r.contacts).name == nil
    end

    test "a phone beside an address does not become somebody's name" do
      # A wrong name on somebody's invitation is worse than none.
      r = read!("ana@example.com,07700900123\n")
      assert hd(r.contacts).name == nil
    end
  end

  describe "a list with a header" do
    test "the header is consumed and the named columns are read" do
      r = read!("Name,Email\nAna Vale,ana@example.com\nBo Reed,bo@example.com\n")
      assert Enum.map(r.contacts, & &1.email) == ["ana@example.com", "bo@example.com"]
      assert Enum.map(r.contacts, & &1.name) == ["Ana Vale", "Bo Reed"]
    end

    test "a header this does not recognise still imports, because every cell is scanned" do
      r = read!("person,electronic mail\nAna,ana@example.com\n")
      assert hd(r.contacts).email == "ana@example.com"
    end

    test "the address may be in any column" do
      r = read!("Ana Vale,07700 900123,ana@example.com,Table 4\n")
      assert hd(r.contacts).email == "ana@example.com"
    end
  end

  describe "the shapes a real export arrives in" do
    test "semicolons, tabs and quoted fields" do
      assert hd(read!("Email;Name\nana@example.com;Ana\n").contacts).email == "ana@example.com"
      assert hd(read!("email\tname\nana@example.com\tAna\n").contacts).email == "ana@example.com"
      assert hd(read!("name,email\n\"Vale, Ana\",ana@example.com\n").contacts).name == "Vale, Ana"
    end

    test "case and whitespace are normalised" do
      assert hd(read!("  ANA@Example.COM  \n").contacts).email == "ana@example.com"
    end

    test "what could not be read is named back, never silently dropped" do
      r = read!("Ana,ana@example.com\n,\nnot an address\nBo,bo@example.com\n")
      assert length(r.contacts) == 2
      assert r.invalid == ["not an address"]
    end

    test "a file with nothing in it says so" do
      assert CsvIngest.contacts("") == {:error, "the file is empty"}
      assert CsvIngest.contacts("a,b\n1,2\n") == {:error, "no email addresses in that file"}
      assert CsvIngest.contacts(nil) == {:error, "that file could not be read"}
    end
  end

  describe "the address check is one shape, shared by the parser and the door" do
    test "accepts what the participant changeset will accept" do
      assert CsvIngest.email?("a.b+c@example.co.uk")
    end

    test "and refuses what it would then reject" do
      # An address the parser accepts and the changeset rejects would import
      # as a silent skip, which is why there is only one predicate.
      refute CsvIngest.email?("ana")
      refute CsvIngest.email?("ana@example")
      refute CsvIngest.email?("a@b.com,c@d.com")
    end
  end

  describe "the cap" do
    test "an import is bounded, and the number is readable" do
      # UX-AUDIT M7 (owner, Sep 18 2026): twenty was a list cut into eight
      # uploads. A whole customer list per file; the RATE protects the mail.
      assert Invites.import_cap() == 500
      assert Invites.send_rate() == 25
    end

    test "the door itself is rate limited, which the single invite never was" do
      src = Autogenesis.SourceText.read!("lib/autogenesis_web/channels/build_channel.ex")
      assert src =~ "invite_import"
      assert src =~ "{:invite, build_id, user_id}"
    end
  end

  describe "the dataset door is untouched" do
    test "parse/1 still reads a header row, because a dataset really has one" do
      assert {:ok, %{headers: ["name", "email"]}} =
               CsvIngest.parse("Name,Email\nAna,ana@example.com\n")
    end
  end

  describe "the contacts door — the same import, different rows" do
    test "it terminates where the file door terminates" do
      # One implementation of the cap, the de-duplication, the already-invited
      # skip and the tally. A second path that sent invitations its own way is
      # how two doors come to disagree about what went out.
      body =
        channel_source()
        |> String.split(~s|def handle_in("invite_contacts"|)
        |> Enum.at(1)

      assert body =~ "Autogenesis.Invites.send_many(build, user_id, rows)"
      assert body =~ "Autogenesis.Invites.may_invite?(build, user_id)"
    end

    test "both doors spend ONE spam budget" do
      # Keyed on :invite_import for the file AND for the address book. A key
      # of its own would be a way to spend the same budget twice, and one
      # import is up to `import_cap/0` pieces of mail whichever door it came
      # through.
      src = channel_source()

      assert length(String.split(src, "{:invite_import, build_id, user_id}")) == 3,
             "the two import doors no longer share one spam key"
    end

    test "what the server will READ is bounded, not only what it sends" do
      # `send_many/3` caps what goes out. Without a cap on the way in, a
      # client could make the server normalize an entire address book to have
      # twenty invitations sent.
      src = channel_source()

      assert src =~ "@contact_import_max"
      assert src =~ "|> Enum.take(@contact_import_max)"
    end

    test "an address is still the only thing that can be invited" do
      # There is no SMS anywhere in this platform. The client shows the rows
      # it cannot invite and disables them; the server is never handed a
      # number and asked to do something with it.
      body =
        channel_source()
        |> String.split("defp contact_row(")
        |> Enum.at(1)

      assert body =~ ~s|%{"email" => email}|
      refute body =~ "phone"
    end
  end
end
