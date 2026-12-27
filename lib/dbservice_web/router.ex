defmodule DbserviceWeb.Router do
  use DbserviceWeb, :router
  use PhoenixSwagger

  import Dotenvy
  import Phoenix.LiveView.Router

  pipeline :public_api do
    plug(:accepts, ["json"])
  end

  pipeline :api do
    plug(DbserviceWeb.AuthenticationMiddleware)
    plug(:accepts, ["json"])
  end

  pipeline :browser do
    plug(:accepts, ["html"])
    plug(:fetch_session)
    plug(:fetch_live_flash)
    plug(:put_root_layout, {DbserviceWeb.Layouts, :root})
    plug(:protect_from_forgery)
    plug(:put_secure_browser_headers)
  end

  pipeline :dashboard_auth do
    plug(DbserviceWeb.AdminAuth, :require_basic_auth)
  end

  # Protected admin UI, CSV templates, and import submission endpoints (basic auth)
  scope "/", DbserviceWeb do
    pipe_through([:browser, :dashboard_auth])

    live_session :admin_imports,
      on_mount: [{DbserviceWeb.AdminAuth, :ensure_admin_authenticated}] do
      live("/imports", ImportLive.Index)
      live("/imports/new", ImportLive.New)
      live("/imports/:id", ImportLive.Show)
    end

    # Add route for CSV template downloads
    get("/templates/:type/download", TemplateController, :download_csv_template)

    post("/imports/dropout", ImportController, :create_dropout_import)
    post("/imports/archive", ImportController, :create_archive_import)
    post("/imports/re_enrollment", ImportController, :create_re_enrollment_import)
    post("/imports/student_enrollment", ImportController, :create_student_enrollment_import)
    post("/imports/auth_group", ImportController, :create_auth_group_import)
    post("/imports/product", ImportController, :create_product_import)
    post("/imports/program", ImportController, :create_program_import)
    post("/imports/batch", ImportController, :create_batch_import)
    post("/imports/school", ImportController, :create_school_import)
    post("/imports/school_deletion", ImportController, :create_school_deletion_import)

    post(
      "/imports/batch_id_correction",
      ImportController,
      :create_batch_id_correction_import
    )

    post(
      "/imports/blended_mentor_assignment",
      ImportController,
      :create_blended_mentor_assignment_import
    )
  end

  # Public health probes exempt from bearer-token auth (ALB target group
  # health check and external DB-readiness monitors cannot inject a token).
  scope "/api", DbserviceWeb do
    pipe_through(:public_api)

    get("/health", HealthController, :index)
    get("/health/ready", HealthController, :ready)
  end

  scope "/api", DbserviceWeb do
    pipe_through(:api)

    post(
      "/holistic-mentorship/prompt-configurations",
      HolisticMentorshipPromptConfigurationController,
      :create,
      log: false
    )

    post(
      "/holistic-mentorship/prompt-configurations/:id/activate",
      HolisticMentorshipPromptConfigurationController,
      :activate,
      log: false
    )

    post(
      "/holistic-mentorship/profile-preflight",
      HolisticMentorshipProfilePreflightController,
      :create,
      log: false
    )

    post(
      "/holistic-mentorship/profile-generation-statuses",
      HolisticMentorshipProfileGenerationStatusController,
      :create,
      log: false
    )

    post(
      "/holistic-mentorship/profiles/publish",
      HolisticMentorshipProfilePublishController,
      :create,
      log: false
    )

    get(
      "/holistic-mentorship/regeneration-requests/:request_key",
      HolisticMentorshipRegenerationRequestController,
      :show,
      log: false
    )

    post(
      "/holistic-mentorship/regeneration-requests/:request_key/status",
      HolisticMentorshipRegenerationRequestController,
      :update_status,
      log: false
    )

    get(
      "/blended-learning/transcription-requests/:request_key",
      BlendedLearningTranscriptionRequestController,
      :show,
      log: false
    )

    post(
      "/blended-learning/transcription-requests/:request_key/status",
      BlendedLearningTranscriptionRequestController,
      :update_status,
      log: false
    )

    post(
      "/blended-learning/transcription-requests/:request_key/draft",
      BlendedLearningTranscriptionRequestController,
      :submit_draft,
      log: false
    )

    resources("/auth-group", AuthGroupController, except: [:new, :edit])
    post("/group/:id/update-users", GroupController, :update_users)
    post("/group/:id/update-sessions", GroupController, :update_sessions)

    resources("/user", UserController, only: [:index, :create, :update, :show, :delete])
    post("/user/:id/update-groups", UserController, :update_group)
    get("/student/get-schema", StudentController, :get_schema)
    resources("/student", StudentController, except: [:new, :edit])
    post("/student/generate-id", StudentController, :create_student_id)
    post("/student/verify-student", StudentController, :verify_student)
    resources("/teacher", TeacherController, except: [:new, :edit])
    patch("/teacher/batch/assign", TeacherController, :assign_batch)
    resources("/candidate", CandidateController, except: [:new, :edit])
    resources("/user-profile", UserProfileController, except: [:new, :edit])
    resources("/student-profile", StudentProfileController, except: [:new, :edit])
    resources("/teacher-profile", TeacherProfileController, except: [:new, :edit])
    resources("/school", SchoolController, except: [:new, :edit])
    resources("/language", LanguageController, except: [:new, :edit])
    resources("/skill", SkillController, except: [:new, :edit])
    resources("/enrollment-record", EnrollmentRecordController, except: [:new, :edit])
    resources("/session", SessionController, only: [:index, :create, :update, :show, :delete])
    post("/session/:id/update-groups", SessionController, :update_groups)
    post("/session/search", SessionController, :search)
    resources("/session-occurrence", SessionOccurrenceController, except: [:new, :edit])
    post("/session-occurrence/search", SessionOccurrenceController, :search)
    resources("/user-session", UserSessionController, except: [:new, :edit])
    get("/group-session/session-auth-group", GroupSessionController, :get_auth_group_from_session)
    resources("/group-session", GroupSessionController, except: [:new, :edit])
    resources("/product", ProductController)
    resources("/program", ProgramController, except: [:new, :edit])
    resources("/batch", BatchController, except: [:new, :edit])
    get("/gurukul-config", GurukulConfigController, :show)
    resources("/group", GroupController, except: [:new, :edit])
    resources("/form-schema", FormSchemaController)
    resources("/group-user", GroupUserController)
    resources("/tag", TagController, except: [:new, :edit])
    resources("/curriculum", CurriculumController, except: [:new, :edit])
    resources("/grade", GradeController, except: [:new, :edit])
    resources("/subject", SubjectController, except: [:new, :edit])
    resources("/chapter", ChapterController, except: [:new, :edit])
    resources("/topic", TopicController, except: [:new, :edit])
    resources("/concept", ConceptController, except: [:new, :edit])
    resources("/learning-objective", LearningObjectiveController, except: [:new, :edit])
    resources("/purpose", PurposeController, except: [:new, :edit])
    resources("/resource", ResourceController, except: [:new, :edit])

    # routes for college-predictors
    resources("/college", CollegeController, except: [:new, :edit])
    resources("/exam", ExamController)
    resources("/exam_occurrence", ExamOccurrenceController, except: [:new, :edit])
    resources("/demographic-profile", DemographicProfileController, except: [:new, :edit])
    resources("/branch", BranchController, except: [:new, :edit])
    resources("/cutoffs", CutoffController, except: [:new, :edit])

    resources("/student-exam-record", StudentExamRecordController)
    get("/user/:user_id/sessions", UserController, :get_user_sessions)
    patch("/dropout", StudentController, :dropout)
    patch("/lms/students/undo-program-dropout", StudentController, :undo_program_dropout)
    patch("/re-enroll", StudentController, :re_enroll)
    resources("/status", StatusController, except: [:new, :edit])
    patch("/enrolled", StudentController, :enrolled)
    resources("/school-batch", SchoolBatchController, except: [:new, :edit])
    post("/school-with-user", SchoolController, :create_school_with_user)
    patch("/update-group-user-by-type", GroupUserController, :update_by_type)
    patch("/update-user-enrollment-records", StudentController, :update_user_enrollment_records)
    post("/student/batch-process", StudentController, :batch_process)
    post("/group-user/batch-process", GroupUserController, :batch_process)
    get("/resources/curriculum", ResourceController, :curriculum_resources)
    post("/resources/move", ResourceController, :move_resources)
    post("/resources/tests-containing-problems", ResourceController, :tests_containing_problems)
    post("/resources/problems/batch", ResourceController, :create_problems_batch)
    patch("/resources/problems/batch", ResourceController, :update_problems_batch)
    get("/resource/subtypes/:type", ResourceController, :get_subtypes)
    get("/resources/test-sequences", ResourceController, :test_sequences)
    get("/problems/search", ResourceController, :search_problems)
    post("/problems/similar-search", ResourceController, :similar_search)

    # Some students were incorrectly marked as "dropouts" in our system. This endpoint was introduced to reverse this mistake by removing the dropout status from both the enrollment records and the student table
    patch("/student/remove-dropout-status/:student_id", StudentController, :remove_dropout_status)
    delete("/cleanup-student/:student_id", UserSessionController, :cleanup_student)
    delete("/cleanup-teacher/:teacher_id", UserSessionController, :cleanup_teacher)
    delete("/remove-batch/:student_id/:batch_id", UserSessionController, :remove_batch_mapping)
    post("/student/:student_id/status", StudentController, :update_student_status)
    resources("/chapter-curriculum", ChapterCurriculumController, except: [:new, :edit])
    resources("/topic-curriculum", TopicCurriculumController, except: [:new, :edit])
    resources("/resource-curriculum", ResourceCurriculumController, except: [:new, :edit])
    resources("/resource-chapter", ResourceChapterController, except: [:new, :edit])
    resources("/resource-topic", ResourceTopicController, except: [:new, :edit])
    resources("/resource-concept", ResourceConceptController, except: [:new, :edit])
    resources("/problem-language", ProblemLanguageController, except: [:new, :edit])
    resources("/paragraph", ParagraphController, except: [:new, :edit])
    get("/resource/test/:id/problems", ResourceController, :test_problems)
    get("/problems", ResourceController, :fetch_problems)
    resources("/test-rule", TestRuleController, except: [:new, :edit])
    resources("/alumni", AlumniController, except: [:new, :edit])
    post("/alumni/:alumni_id/journey", AlumniJourneyController, :create)

    resources("/lms-student-document", LmsStudentDocumentController,
      only: [:index, :create, :show, :delete]
    )

    get("/teacher-feedback-summary", TeacherFeedbackSummaryController, :index)
    put("/teacher-feedback-summary/:session_pk", TeacherFeedbackSummaryController, :update)

    get("/visit-concerns/pending-visits", VisitConcernController, :pending_visits)
    put("/visit-concerns/visit-summary/:visit_id", VisitConcernController, :update_summary)

    post(
      "/lms/students/bulk-create-with-enrollments",
      StudentController,
      :lms_bulk_create_with_enrollments
    )

    post("/student/create-with-enrollments", StudentController, :create_with_enrollments)

    patch(
      "/lms/students/:student_id/update-with-enrollments",
      StudentController,
      :lms_update_with_enrollments
    )

    get(
      "/resource/problem/:problem_id/:lang_code/:curriculum_id",
      ResourceController,
      :get_problem
    )

    # All-languages variant (no lang_code): returns the problem with every
    # language in lang_versions so the frontend can filter client-side.
    get(
      "/resource/problem/:problem_id/:curriculum_id",
      ResourceController,
      :get_problem_all_languages
    )

    # Same all-languages variant without the curriculum_id path segment. Each
    # problem belongs to a single curriculum, so it need not be specified
    # (issue #651); kept alongside the /:curriculum_id route for backward compat.
    get(
      "/resource/problem/:problem_id",
      ResourceController,
      :get_problem_all_languages
    )

    resources("/cms-status", CmsStatusController, except: [:new, :edit])

    def swagger_info do
      source(["config/.env", System.get_env()])

      host =
        if Application.get_env(:dbservice, :environment) == :dev do
          "localhost:4000"
        else
          env!("PHX_HOST", :string!)
        end

      %{
        info: %{
          version: "1.0",
          title: "DB Service application"
        },
        host: host
      }
    end
  end

  if Mix.env() in [:dev, :test] do
    scope "/docs/swagger" do
      forward("/", PhoenixSwagger.Plug.SwaggerUI,
        otp_app: :dbservice,
        swagger_file: "swagger.json",
        opts: [disable_validator: true]
      )
    end
  end

  if Mix.env() == :prod do
    scope "/docs/swagger" do
      pipe_through([:dashboard_auth])

      forward("/", PhoenixSwagger.Plug.SwaggerUI,
        otp_app: :dbservice,
        swagger_file: "swagger.json",
        opts: [disable_validator: true]
      )
    end
  end

  # Enables LiveDashboard only for development
  #
  # If you want to use the LiveDashboard in production, you should put
  # it behind authentication and allow only admins to access it.
  # If your application does not have an admins-only section yet,
  # you can use Plug.BasicAuth to set up some basic authentication
  # as long as you are also using SSL (which you should anyway).
  if Mix.env() in [:dev, :test] do
    import Phoenix.LiveDashboard.Router

    scope "/" do
      pipe_through([:fetch_session, :protect_from_forgery])

      live_dashboard("/dashboard", metrics: DbserviceWeb.Telemetry)
    end
  end

  if Mix.env() == :prod do
    import Phoenix.LiveDashboard.Router

    scope "/" do
      pipe_through([:fetch_session, :protect_from_forgery, :dashboard_auth])

      live_dashboard("/dashboard",
        metrics: DbserviceWeb.Telemetry,
        ecto_repos: [Dbservice.Repo],
        on_mount: [{DbserviceWeb.AdminAuth, :ensure_dashboard_authenticated}]
      )
    end
  end

  # Enables the Swoosh mailbox preview in development.
  #
  # Note that preview only shows emails that were sent by the same
  # node running the Phoenix server.
  if Mix.env() == :dev do
    scope "/dev" do
      pipe_through([:fetch_session, :protect_from_forgery])

      forward("/mailbox", Plug.Swoosh.MailboxPreview)
    end
  end
end
