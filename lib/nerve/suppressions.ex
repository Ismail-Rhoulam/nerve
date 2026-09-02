defmodule Nerve.Suppressions do
  @moduledoc "Permanent, non-configurable consent and abuse suppression catalog."
  use Boundary,
    deps: [Nerve, Nerve.Repo, Nerve.Tenancy, Nerve.Prospects],
    exports: [Suppression]

  import Ecto.Query

  alias Nerve.{Repo, Tenancy}
  alias Nerve.Suppressions.Suppression
  alias Nerve.Tenancy.Tenant
  alias Nerve.Prospects.Prospect

  @mandatory_catalog [
    {:legal, ~r/\b(cease and desist|legal notice|my lawyer|gdpr|rgpd)\b/iu},
    {:abuse, ~r/\b(spam|harassment|abusive|scam)\b/iu},
    {:opt_out,
     ~r/\b(unsubscribe|remove me|stop contacting|do not contact|don't contact|no more messages|ne me contactez plus|no me contactes)\b/iu}
  ]

  @catalog [
    {:legal,
     ~r/\b(cease and desist|legal notice|my lawyer|mon avocat|mise en demeure|gdpr|rgpd)\b/iu},
    {:abuse, ~r/\b(spam|harassment|harc[eè]lement|abusif|scam)\b/iu},
    {:opt_out,
     ~r/\b(unsubscribe|remove me|stop contacting|do not contact|don't contact|no more messages|ne me contactez plus|d[eé]sinscri(?:re|vez)|no me contactes|baja)\b/iu}
  ]

  def classify(body) when is_binary(body) do
    Enum.find_value(@mandatory_catalog ++ @catalog, :continue, fn {reason, pattern} ->
      case Regex.run(pattern, body) do
        [phrase | _] -> {:suppress, Atom.to_string(reason), phrase}
        _ -> nil
      end
    end)
  end

  def suppress(%Tenant{} = tenant, prospect_id, attrs) do
    attrs =
      attrs
      |> Map.new()
      |> Map.put(:tenant_id, tenant.id)
      |> Map.put(:prospect_id, prospect_id)
      |> Map.put_new(:scope, "all_automation")

    Tenancy.with_tenant(tenant, fn ->
      Repo.one!(
        from prospect in Prospect,
          where: prospect.id == ^prospect_id,
          lock: "FOR UPDATE"
      )

      case Repo.one(
             from suppression in Suppression,
               where:
                 suppression.prospect_id == ^prospect_id and
                   suppression.scope == "all_automation"
           ) do
        nil -> %Suppression{} |> Suppression.changeset(attrs) |> Repo.insert()
        suppression -> {:ok, suppression}
      end
    end)
  end

  def suppressed?(%Tenant{} = tenant, prospect_id) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.exists?(
        from suppression in Suppression, where: suppression.prospect_id == ^prospect_id
      )
    end)
  end
end
