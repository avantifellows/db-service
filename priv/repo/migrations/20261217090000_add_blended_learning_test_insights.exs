defmodule Dbservice.Repo.Migrations.AddBlendedLearningTestInsights do
  use Ecto.Migration

  # Blended Learning Test Insights (af_lms):
  #
  # - `ai_test_insight_requests.source`: distinguishes physical-centre requests
  #   (`ai_test_insights`, the default for existing and physical-centre rows) from
  #   Blended Learning requests (`blended_learning`), so Blended Learning never
  #   exposes or attaches physical-centre Test Insights.
  # - `ai_test_insight_requests.school_id`: nullable for Blended Learning requests
  #   (where a few Mentees lack a current school enrolment), while physical-centre
  #   requests still require `school_id` via `ati_requests_school_required_check`.
  # - `blended_learning_conversations.insight_request_id`: optional link to the
  #   Test Insight attached to a Conversation. Composite FK on (insight_request_id,
  #   student_id) -> ai_test_insight_requests(id, student_id) (target unique index
  #   ati_requests_id_student_unique already exists), restricted to kind =
  #   'conversation', and at most one Conversation per Insight Request.
  #
  # Ownership: db-service owns this DDL and exposes no API, Ecto schema or context.
  # af_lms reads and writes both columns directly over SQL.

  @requests :ai_test_insight_requests
  @conversations :blended_learning_conversations

  def up do
    execute("SET LOCAL lock_timeout = '5s'")

    alter table(@requests) do
      add :source, :text, null: false, default: "ai_test_insights"
      modify :school_id, :bigint, null: true
    end

    create constraint(@requests, :ati_requests_source_check,
             check: "source IN ('ai_test_insights', 'blended_learning')"
           )

    create constraint(@requests, :ati_requests_school_required_check,
             check: "source = 'blended_learning' OR school_id IS NOT NULL"
           )

    alter table(@conversations) do
      add :insight_request_id,
          references(@requests, with: [student_id: :student_id], on_delete: :nothing),
          comment:
            "The Test Insight attached to this Conversation, if any. NULL on an Attempt " <>
              "and on Conversations saved without one"
    end

    create constraint(@conversations, :bl_conversations_insight_request_check,
             check: "insight_request_id IS NULL OR kind = 'conversation'"
           )

    create unique_index(@conversations, [:insight_request_id],
             name: :bl_conversations_insight_request_unique,
             where: "insight_request_id IS NOT NULL"
           )
  end

  # Fails, changing nothing, once a Blended Learning request without a School
  # exists: those rows need a decision before school_id can be NOT NULL again.
  def down do
    execute("SET LOCAL lock_timeout = '5s'")

    drop unique_index(@conversations, [:insight_request_id],
           name: :bl_conversations_insight_request_unique
         )

    drop constraint(@conversations, :bl_conversations_insight_request_check)

    alter table(@conversations) do
      remove :insight_request_id
    end

    drop constraint(@requests, :ati_requests_school_required_check)
    drop constraint(@requests, :ati_requests_source_check)

    alter table(@requests) do
      modify :school_id, :bigint, null: false
      remove :source
    end
  end
end
