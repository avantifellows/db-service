defmodule DbserviceWeb.AuthenticationMiddleware do
  @moduledoc """
  Plug middleware enforcing Bearer-token authentication on the `:api` router pipeline.

  Reads the expected token from runtime application config (`:dbservice, :bearer_token`,
  falling back to the `BEARER_TOKEN` environment variable) on every request so `:prod`
  compile-time plug initialization never captures a missing or stale secret.

  Fails closed with `401 Unauthorized` when the configured token is unset/empty, the
  `Authorization` header is missing or malformed, or the constant-time comparison fails.
  """
  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts) do
    with expected when is_binary(expected) and expected != "" <- expected_token(),
         ["Bearer " <> provided] when provided != "" <- get_req_header(conn, "authorization"),
         true <- Plug.Crypto.secure_compare(provided, expected) do
      conn
    else
      _ ->
        conn
        |> send_resp(401, "Not Authorized")
        |> halt()
    end
  end

  defp expected_token do
    case Application.get_env(:dbservice, :bearer_token) do
      nil -> System.get_env("BEARER_TOKEN")
      token -> token
    end
  end
end
