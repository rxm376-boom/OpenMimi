defmodule Autogenesis.RowScopeCascadeTest do
  @moduledoc """
  A DERIVED KEY OVER A SCOPED LIST LEAKED THE LIST.

  `row_scope: "author"` filters a key's rows per viewer at egress, but a key
  DERIVED from it carried no rule of its own and shipped whole. The corpus's
  own `cleaning-quotes` is the live case: it scopes `requests` (hiding
  contact, address and notes from non-owners) and then derives five keys over
  it, one of them a `mine` list. Two things went wrong one hop away — every
  viewer received every request's private fields inside `my_requests`, and
  because a `mine` derivation is computed with the DISPATCHING caller's
  identity and then persisted into shared state, the rows they got were
  whoever happened to write last.

  `expand_seals/2` had solved the same problem for `sealed_until` and its own
  docs named this as the reason. `expand_row_scopes/2` is the twin.

  The SHAPE-DEPENDENT behaviour below is the point of doing it in the
  projection rather than case by case: the row filter and the field strip both
  match on a LIST, so a row-shaped derivation is scoped while a scalar
  aggregate passes through with the true number — a public count beside
  private names, which is what the coach-trip build wanted and could not
  express.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.StateProjection, as: SP

  @scopes %{
    "requests" => %{
      "row_scope" => "author",
      "author_field" => "customer_token",
      "hide_fields" => %{"contact" => %{"read_roles" => ["owner"]}}
    }
  }

  @ast %{
    "derived_keys" => %{
      "my_requests" => %{"from" => "mine", "source" => "requests", "field" => "customer_token"},
      "request_count" => %{"from" => "array_count", "source" => "requests"},
      "revenue_won" => %{"from" => "array_sum", "source" => "requests", "field" => "quote_amount"},
      # one hop further out, to pin that the walk is transitive
      "still_open" => %{"from" => "array_count", "source" => "my_requests"},
      "unrelated" => %{"from" => "array_count", "source" => "notes"}
    }
  }

  @rows [
    %{"id" => "r1", "customer_token" => "u1", "contact" => "ana@example.com", "quote_amount" => 100},
    %{"id" => "r2", "customer_token" => "u2", "contact" => "bo@example.com", "quote_amount" => 50}
  ]

  defp viewer(id, owner? \\ false), do: %{owner?: owner?, roles: [], caller_id: id}
  defp expanded, do: SP.expand_row_scopes(@scopes, @ast)

  describe "the cascade" do
    test "reaches every derivation over the scoped key, transitively" do
      e = expanded()

      for k <- ~w(my_requests request_count revenue_won still_open) do
        assert Map.has_key?(e, k), "#{k} inherited nothing, so it ships unscoped"
      end
    end

    test "and stops at keys that have nothing to do with it" do
      refute Map.has_key?(expanded(), "unrelated")
    end

    test "an explicit scope on the derived key still wins" do
      own = Map.put(@scopes, "my_requests", %{"row_scope" => "author", "author_field" => "other"})
      assert SP.expand_row_scopes(own, @ast)["my_requests"]["author_field"] == "other"
    end

    test "a scope with no row_scope expands nothing" do
      only_hidden = %{"requests" => %{"hide_fields" => %{"contact" => %{}}}}
      assert SP.expand_row_scopes(only_hidden, @ast) == only_hidden
    end
  end

  describe "what each shape gets" do
    setup do
      {:ok,
       state: %{
         "requests" => @rows,
         "my_requests" => @rows,
         "request_count" => 2,
         "revenue_won" => 150
       }}
    end

    test "a row-shaped derivation is filtered to the viewer's own rows", %{state: state} do
      out = SP.project(state, expanded(), viewer("u1"))
      assert Enum.map(out["my_requests"], & &1["id"]) == ["r1"]
    end

    test "and the hidden fields go with it", %{state: state} do
      out = SP.project(state, expanded(), viewer("u1"))
      refute Map.has_key?(hd(out["my_requests"]), "contact")
    end

    test "a scalar aggregate keeps the TRUE number", %{state: state} do
      # The count is the thing a page like this exists to show; scoping it to
      # the viewer would read 1 for everybody while the home rail, resolved
      # server-side against unprojected state, showed the real total.
      out = SP.project(state, expanded(), viewer("u1"))
      assert out["request_count"] == 2
      assert out["revenue_won"] == 150
    end

    test "the owner is still a superuser", %{state: state} do
      out = SP.project(state, expanded(), viewer("u9", true))
      assert length(out["my_requests"]) == 2
      assert Map.has_key?(hd(out["my_requests"]), "contact")
    end

    test "a viewer with no rows of their own gets none", %{state: state} do
      out = SP.project(state, expanded(), viewer("nobody"))
      assert out["my_requests"] == []
    end
  end
end
