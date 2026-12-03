defmodule Dbservice.Repo.Migrations.AddUserWhatsappPhoneIndex do
  use Ecto.Migration

  # CREATE INDEX CONCURRENTLY cannot run inside a transaction, and the migration
  # advisory lock can conflict with the concurrent build, so both are disabled.
  @disable_ddl_transaction true
  @disable_migration_lock true

  # The alumni flow looks users up by `whatsapp_phone`, which had no index, so
  # every lookup scanned the whole `user` table. Built concurrently so writes to
  # `user` are not blocked while it builds.
  def change do
    create_if_not_exists index(:user, [:whatsapp_phone], concurrently: true)
  end
end
