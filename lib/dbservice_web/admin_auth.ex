defmodule DbserviceWeb.AdminAuth do
  @moduledoc """
  HTTP Basic Auth plug and LiveView `on_mount` hook for admin routes
  (`/imports*`, `/templates/:type/download`, `/dashboard`, and `/docs/swagger` in prod).

  Credentials are read at request/mount time from runtime application config
  (`:dbservice, :dashboard_user` / `:dashboard_pass`, with `System.get_env/1` fallback)
  so `:prod` compile-time plug initialization never embeds or misses secrets.
  Fails closed with `401 Unauthorized` if either credential is unset or empty.
  """

  import Plug.Conn

  alias Phoenix.LiveView

  @session_fingerprint_key "admin_basic_auth_fp"

  def init(opts), do: opts

  def call(conn, opts), do: require_basic_auth(conn, opts)

  def require_basic_auth(conn, _opts \\ []) do
    case configured_credentials() do
      {:ok, user, pass} ->
        conn = Plug.BasicAuth.basic_auth(conn, username: user, password: pass)

        if conn.halted do
          conn
        else
          maybe_put_session_fingerprint(conn, credential_fingerprint(user, pass))
        end

      :error ->
        conn
        |> send_resp(401, "Not Authorized")
        |> halt()
    end
  end

  def on_mount(:ensure_admin_authenticated, _params, session, socket) do
    with {:ok, user, pass} <- configured_credentials(),
         fp when is_binary(fp) and fp != "" <- Map.get(session, @session_fingerprint_key),
         true <- Plug.Crypto.secure_compare(fp, credential_fingerprint(user, pass)) do
      {:cont, socket}
    else
      _ ->
        {:halt, LiveView.redirect(socket, to: "/imports")}
    end
  end

  def credential_fingerprint(user, pass) when is_binary(user) and is_binary(pass) do
    :sha256
    |> :crypto.hash("#{user}:#{pass}")
    |> Base.encode64()
  end

  defp maybe_put_session_fingerprint(conn, fp) do
    if conn.private[:plug_session_fetch] == :done do
      put_session(conn, @session_fingerprint_key, fp)
    else
      conn
    end
  end

  defp configured_credentials do
    user = fetch_env(:dashboard_user, "DASHBOARD_USER")
    pass = fetch_env(:dashboard_pass, "DASHBOARD_PASS")

    if is_binary(user) and user != "" and is_binary(pass) and pass != "" do
      {:ok, user, pass}
    else
      :error
    end
  end

  defp fetch_env(app_key, env_var) do
    case Application.get_env(:dbservice, app_key) do
      nil -> System.get_env(env_var)
      value -> value
    end
  end
end
