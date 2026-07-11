defmodule Nerve.Accounts.User do
  @moduledoc "Operator account (Plane A, RLS-scoped to a tenant)."
  use Ecto.Schema
  import Ecto.Changeset

  @roles ~w(admin operator reviewer viewer)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "users" do
    field :tenant_id, :binary_id
    field :email, :string
    field :role, :string, default: "operator"
    field :password, :string, virtual: true, redact: true
    field :hashed_password, :string, redact: true
    field :confirmed_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @doc "Registration changeset — hashes the password, scopes to a tenant."
  def registration_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:tenant_id, :email, :password, :role])
    |> validate_required([:tenant_id])
    |> validate_email()
    |> validate_password(opts)
    |> validate_inclusion(:role, @roles)
  end

  defp validate_email(changeset) do
    changeset
    |> validate_required([:email])
    |> update_change(:email, &String.downcase/1)
    |> validate_format(:email, ~r/^[^\s]+@[^\s]+$/, message: "must have the @ sign and no spaces")
    |> validate_length(:email, max: 160)
    |> unique_constraint(:email, name: :users_tenant_id_email_index)
  end

  defp validate_password(changeset, opts) do
    changeset
    |> validate_required([:password])
    |> validate_length(:password, min: 12, max: 72)
    |> maybe_hash_password(opts)
  end

  defp maybe_hash_password(changeset, opts) do
    hash? = Keyword.get(opts, :hash_password, true)
    password = get_change(changeset, :password)

    if hash? && password && changeset.valid? do
      changeset
      |> put_change(:hashed_password, Bcrypt.hash_pwd_salt(password))
      |> delete_change(:password)
    else
      changeset
    end
  end

  @doc "Verifies a password against the stored hash (constant-time)."
  def valid_password?(%__MODULE__{hashed_password: hashed}, password)
      when is_binary(hashed) and byte_size(password) > 0 do
    Bcrypt.verify_pass(password, hashed)
  end

  def valid_password?(_, _) do
    Bcrypt.no_user_verify()
    false
  end

  def roles, do: @roles
end
