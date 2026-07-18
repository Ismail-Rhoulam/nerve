defmodule Nerve.SuppressionsTest do
  use Nerve.DataCase, async: true

  alias Nerve.Suppressions
  alias Nerve.Suppressions.Suppression

  test "mandatory opt-out, abuse, and legal language cannot be configured away" do
    assert {:suppress, "opt_out", _} = Suppressions.classify("Please stop contacting me")
    assert {:suppress, "abuse", _} = Suppressions.classify("This is spam")
    assert {:suppress, "legal", _} = Suppressions.classify("This is a legal notice")
    assert :continue = Suppressions.classify("Thanks, I will read this later")
  end

  test "a suppression record is immutable and idempotent" do
    tenant = tenant_fixture()
    prospect = prospect_fixture(tenant)

    assert {:ok, first} =
             Suppressions.suppress(tenant, prospect.id, %{
               reason: "opt_out",
               matched_phrase: "stop contacting"
             })

    assert {:ok, same} =
             Suppressions.suppress(tenant, prospect.id, %{
               reason: "legal",
               matched_phrase: "legal notice"
             })

    assert same.id == first.id
    assert Suppressions.suppressed?(tenant, prospect.id)

    assert_raise Postgrex.Error, fn ->
      Nerve.Tenancy.with_tenant(tenant, fn ->
        first |> Ecto.Changeset.change(reason: "changed") |> Nerve.Repo.update!()
      end)
    end

    assert %Suppression{reason: "opt_out"} =
             Nerve.Tenancy.with_tenant(tenant, fn -> Nerve.Repo.get!(Suppression, first.id) end)
  end
end
