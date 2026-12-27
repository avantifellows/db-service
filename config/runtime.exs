import Config
import Dotenvy

source(["config/.env", "config/.env.#{config_env()}", System.get_env()])

config :dbservice,
  bearer_token: env!("BEARER_TOKEN", :string, nil),
  dashboard_user: env!("DASHBOARD_USER", :string, nil),
  dashboard_pass: env!("DASHBOARD_PASS", :string, nil)

# ExAws' built-in default is region: "us-east-1" and it does not consult
# AWS_REGION on its own, so leaving this unset addresses the CSV import bucket
# (ap-south-1) through the us-east-1 endpoint. S3 answers a cross-region request
# with 301 PermanentRedirect, which reaches the user as
# {:http_error, 301, "redirected"} on every import.
config :ex_aws, region: env!("AWS_REGION", :string, "ap-south-1")

if config_env() == :prod do
  config :dbservice, Dbservice.Repo,
    url: env!("DATABASE_URL", :string!),
    ssl: true,
    # Postgrex 0.18+ made `ssl: true` verify the server cert against the OS CA
    # store by default. The RDS cert chains to the Amazon RDS root CA, which
    # isn't in the default bundle, so verification fails with "Unknown CA" and
    # migrations/connections can't be established. We keep the connection
    # encrypted but skip CA verification to restore the pre-0.18 behaviour.
    ssl_opts: [verify: :verify_none],
    pool_size: env!("POOL_SIZE", :integer, 10)

  secret_key_base = env!("SECRET_KEY_BASE", :string!)
  port = env!("PORT", :integer, 4000)
  host = env!("PHX_HOST", :string!)

  config :dbservice, DbserviceWeb.Endpoint,
    load_from_system_env: false,
    url: [host: host, port: 443],
    http: [
      # Bind on IPv4 all-interfaces. The ECS/Fargate ALB target group connects
      # to the task's IPv4 ENI address, so an IPv6-only bind ({0,0,0,0,0,0,0,0})
      # makes the ALB health check time out even though the app is up.
      ip: {0, 0, 0, 0},
      port: port
    ],
    secret_key_base: secret_key_base,
    debug_errors: false,
    check_origin: ["//#{host}"]

  # `mix phx.server` (the EC2 deploy) turns serving on by itself, so leave
  # :server unset on that path. OTP releases (ECS) don't, so flip it on when
  # PHX_SERVER is set — rel/env.sh.eex exports it for `bin/dbservice start`.
  # Setting `server: false` explicitly (the previous behaviour) overrode
  # mix phx.server and stopped the EC2 deploy from ever listening.
  if System.get_env("PHX_SERVER") in ~w(1 true) do
    config :dbservice, DbserviceWeb.Endpoint, server: true
  end
end
