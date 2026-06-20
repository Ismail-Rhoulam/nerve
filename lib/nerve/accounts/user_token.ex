defmodule Nerve.Accounts.UserToken do
  @moduledoc "Session tokens (Plane A, RLS-scoped). Session validity is 60 days."
  use Ecto.Schema
  import Ecto.Query

  @rand_size 32
  @session_validity_in_days 60

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "users_tokens" do
    field :tenant_id, :binary_id
    field :token, :binary
    field :context, :string
    field :sent_to, :string
    belongs_to :user, Nerve.Accounts.User

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  @doc "Builds a random session token + the row to persist (token stored raw, like phx.gen.auth)."
  def build_session_token(user) do
    token = :crypto.strong_rand_bytes(@rand_size)

    {token,
     %__MODULE__{
       token: token,
       context: "session",
       tenant_id: user.tenant_id,
       user_id: user.id
     }}
  end

  @doc "Query that fetches the (non-expired) user for a raw session token."
  def verify_session_token_query(token) do
    from t in __MODULE__,
      join: u in assoc(t, :user),
      where:
        t.token == ^token and t.context == "session" and
          t.inserted_at > ago(@session_validity_in_days, "day"),
      select: u
  end

  @doc "Query for a given token row in a context (used on logout)."
  def by_token_and_context_query(token, context) do
    from t in __MODULE__, where: t.token == ^token and t.context == ^context
  end
end
