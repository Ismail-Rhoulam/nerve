# Seeds — idempotent. Creates the pilot workspace + a first operator so the
# operator surface (.docs/07) is reachable immediately. Safe to run repeatedly.
alias Nerve.{Tenancy, Accounts}

tenant =
  case Tenancy.get_by_slug("pilot") do
    nil ->
      {:ok, t} =
        Tenancy.create_tenant(%{
          name: "Pilot Workspace",
          slug: "pilot",
          timezone: System.get_env("PILOT_TZ", "Europe/Madrid"),
          data_sharing_tier: "full_optimization",
          warmup_started_on: Date.utc_today()
        })

      IO.puts("Created pilot tenant #{t.id}")
      t

    t ->
      t
  end

operator_email = System.get_env("PILOT_OPERATOR_EMAIL", "operator@pilot.test")
operator_password = System.get_env("PILOT_OPERATOR_PASSWORD", "change-me-pilot-pass")

case Accounts.register_user(tenant, %{
       email: operator_email,
       password: operator_password,
       role: "admin"
     }) do
  {:ok, user} ->
    IO.puts("Created operator #{user.email} in workspace 'pilot'")

  {:error, %Ecto.Changeset{errors: errors}} ->
    if Keyword.has_key?(errors, :email) do
      IO.puts("Operator #{operator_email} already exists — skipping")
    else
      raise "Failed to seed operator: #{inspect(errors)}"
    end
end
