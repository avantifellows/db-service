defmodule DbserviceWeb.Security.AuthAndImportsSecurityTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Plug.Conn

  alias Dbservice.DataImport
  alias Dbservice.Users.{Student, User}
  alias DbserviceWeb.{AdminAuth, StudentController}

  @endpoint DbserviceWeb.Endpoint

  @test_bearer_token "test-bearer-token-secret-value"
  @test_dashboard_user "admin-test-user"
  @test_dashboard_pass "admin-test-pass"

  setup do
    orig_bearer = Application.get_env(:dbservice, :bearer_token)
    orig_user = Application.get_env(:dbservice, :dashboard_user)
    orig_pass = Application.get_env(:dbservice, :dashboard_pass)
    orig_env_bearer = System.get_env("BEARER_TOKEN")
    orig_env_user = System.get_env("DASHBOARD_USER")
    orig_env_pass = System.get_env("DASHBOARD_PASS")

    Application.put_env(:dbservice, :bearer_token, @test_bearer_token)
    Application.put_env(:dbservice, :dashboard_user, @test_dashboard_user)
    Application.put_env(:dbservice, :dashboard_pass, @test_dashboard_pass)

    on_exit(fn ->
      restore_app_env(:bearer_token, orig_bearer)
      restore_app_env(:dashboard_user, orig_user)
      restore_app_env(:dashboard_pass, orig_pass)
      restore_system_env("BEARER_TOKEN", orig_env_bearer)
      restore_system_env("DASHBOARD_USER", orig_env_user)
      restore_system_env("DASHBOARD_PASS", orig_env_pass)
    end)

    :ok
  end

  defp restore_app_env(key, nil), do: Application.delete_env(:dbservice, key)
  defp restore_app_env(key, val), do: Application.put_env(:dbservice, key, val)

  defp restore_system_env(key, nil), do: System.delete_env(key)
  defp restore_system_env(key, val), do: System.put_env(key, val)

  defp put_basic_auth(conn, user, pass) do
    encoded = Base.encode64("#{user}:#{pass}")
    put_req_header(conn, "authorization", "Basic #{encoded}")
  end

  defp json_conn do
    build_conn()
    |> put_req_header("accept", "application/json")
  end

  describe "F-01: API Bearer authentication and path-normalization bypasses" do
    test "rejects unauthenticated requests across canonical and non-canonical API paths" do
      # Use full URLs with host so URI.parse preserves leading `//` in request_path
      # rather than treating `//api` as a protocol-relative host (matching Cowboy).
      for path <- [
            "/api/student",
            "http://localhost//api/student",
            "http://localhost///api/student",
            "http://localhost/%61pi/student",
            "/api/student/get-schema",
            "http://localhost//api/student/get-schema"
          ] do
        conn = get(json_conn(), path)
        assert conn.status == 401, "expected 401 for GET #{path}, got #{conn.status}"
        assert conn.resp_body == "Not Authorized"
      end

      conn = patch(json_conn(), "http://localhost//api/dropout", %{})
      assert conn.status == 401

      conn = post(json_conn(), "http://localhost//api/student", %{})
      assert conn.status == 401

      conn = post(json_conn(), "http://localhost//api/student/verify-student", %{})
      assert conn.status == 401
    end

    test "rejects wrong, empty, and non-Bearer authorization headers" do
      for header <- [
            "Bearer wrong-token",
            "Bearer ",
            "Bearer",
            "Basic #{Base.encode64("user:pass")}",
            @test_bearer_token
          ] do
        conn =
          json_conn()
          |> put_req_header("authorization", header)
          |> get("/api/student/get-schema")

        assert conn.status == 401, "expected 401 for header #{inspect(header)}"
        assert conn.resp_body == "Not Authorized"
      end
    end

    test "fails closed when configured bearer token is empty or unset" do
      Application.put_env(:dbservice, :bearer_token, "")

      conn =
        json_conn()
        |> put_req_header("authorization", "Bearer ")
        |> get("/api/student/get-schema")

      assert conn.status == 401

      Application.delete_env(:dbservice, :bearer_token)
      System.delete_env("BEARER_TOKEN")

      conn =
        json_conn()
        |> put_req_header("authorization", "Bearer anything")
        |> get("/api/student/get-schema")

      assert conn.status == 401
    end

    test "authorizes requests with a valid Bearer token" do
      conn =
        json_conn()
        |> put_req_header("authorization", "Bearer #{@test_bearer_token}")
        |> get("/api/student/get-schema")

      assert %{"fields" => fields} = json_response(conn, 200)
      assert is_list(fields)
      assert "student_id" in fields
    end

    test "returns 401 instead of 406 for unauthenticated API requests with Accept: text/html" do
      conn =
        build_conn()
        |> put_req_header("accept", "text/html")
        |> get("/api/student/get-schema")

      assert conn.status == 401
      assert conn.resp_body == "Not Authorized"
    end

    test "allows public /api/health without Bearer auth and emits no wildcard CORS header" do
      conn =
        json_conn()
        |> put_req_header("origin", "https://evil.example")
        |> get("/api/health")

      assert %{"status" => "ok"} = json_response(conn, 200)
      assert get_resp_header(conn, "access-control-allow-origin") == []
    end
  end

  describe "F-02: Admin Basic Auth on /imports*, /templates, and LiveView on_mount" do
    test "rejects unauthenticated requests to /imports*, /templates/:type/download" do
      for path <- [
            "/imports",
            "/imports/new",
            "/imports/1",
            "/templates/student/download"
          ] do
        conn = get(build_conn(), path)
        assert conn.status == 401, "expected 401 for GET #{path}, got #{conn.status}"
      end
    end

    test "rejects wrong Basic Auth credentials on /imports and /templates" do
      for path <- ["/imports", "/imports/new", "/templates/student/download"] do
        conn =
          build_conn()
          |> put_basic_auth("wrong-user", "wrong-pass")
          |> get(path)

        assert conn.status == 401, "expected 401 for GET #{path} with wrong creds"
      end
    end

    test "fails closed when dashboard credentials are unset or empty" do
      Application.put_env(:dbservice, :dashboard_user, "")
      Application.put_env(:dbservice, :dashboard_pass, "")

      conn =
        build_conn()
        |> put_basic_auth("", "")
        |> get("/templates/student/download")

      assert conn.status == 401

      Application.delete_env(:dbservice, :dashboard_user)
      Application.delete_env(:dbservice, :dashboard_pass)
      System.delete_env("DASHBOARD_USER")
      System.delete_env("DASHBOARD_PASS")

      conn =
        build_conn()
        |> put_basic_auth(@test_dashboard_user, @test_dashboard_pass)
        |> get("/templates/student/download")

      assert conn.status == 401
    end

    test "authorizes /imports/new and /templates/student/download with valid Basic Auth and stores fingerprint in session" do
      expected_fp = AdminAuth.credential_fingerprint(@test_dashboard_user, @test_dashboard_pass)

      template_conn =
        build_conn()
        |> put_basic_auth(@test_dashboard_user, @test_dashboard_pass)
        |> get("/templates/student/download")

      assert template_conn.status == 200
      assert get_session(template_conn, "admin_basic_auth_fp") == expected_fp

      imports_new_conn =
        build_conn()
        |> put_basic_auth(@test_dashboard_user, @test_dashboard_pass)
        |> get("/imports/new")

      assert imports_new_conn.status == 200
      assert get_session(imports_new_conn, "admin_basic_auth_fp") == expected_fp
    end

    test "AdminAuth.on_mount/4 halts when fingerprint is missing, wrong, rotated, or credentials unset" do
      socket = %Phoenix.LiveView.Socket{}

      assert {:halt, redirected_socket} =
               AdminAuth.on_mount(:ensure_admin_authenticated, %{}, %{}, socket)

      assert {:redirect, %{to: "/imports"}} = redirected_socket.redirected

      assert {:halt, _} =
               AdminAuth.on_mount(
                 :ensure_admin_authenticated,
                 %{},
                 %{"admin_basic_auth_fp" => "forged-fingerprint"},
                 socket
               )

      valid_fp = AdminAuth.credential_fingerprint(@test_dashboard_user, @test_dashboard_pass)

      assert {:cont, ^socket} =
               AdminAuth.on_mount(
                 :ensure_admin_authenticated,
                 %{},
                 %{"admin_basic_auth_fp" => valid_fp},
                 socket
               )

      # Rotating the password immediately invalidates existing session fingerprints
      Application.put_env(:dbservice, :dashboard_pass, "rotated-password")

      assert {:halt, _} =
               AdminAuth.on_mount(
                 :ensure_admin_authenticated,
                 %{},
                 %{"admin_basic_auth_fp" => valid_fp},
                 socket
               )

      # Unset credentials fail closed
      Application.put_env(:dbservice, :dashboard_pass, "")

      assert {:halt, _} =
               AdminAuth.on_mount(
                 :ensure_admin_authenticated,
                 %{},
                 %{"admin_basic_auth_fp" => valid_fp},
                 socket
               )
    end

    test "AdminAuth.on_mount(:ensure_dashboard_authenticated) redirects to /dashboard on failure and allows valid session" do
      socket = %Phoenix.LiveView.Socket{}

      assert {:halt, redirected_socket} =
               AdminAuth.on_mount(:ensure_dashboard_authenticated, %{}, %{}, socket)

      assert {:redirect, %{to: "/dashboard"}} = redirected_socket.redirected

      valid_fp = AdminAuth.credential_fingerprint(@test_dashboard_user, @test_dashboard_pass)

      assert {:cont, ^socket} =
               AdminAuth.on_mount(
                 :ensure_dashboard_authenticated,
                 %{},
                 %{"admin_basic_auth_fp" => valid_fp},
                 socket
               )

      assert {:halt, _} =
               AdminAuth.on_mount(
                 :ensure_dashboard_authenticated,
                 %{},
                 %{"admin_basic_auth_fp" => "wrong-fp"},
                 socket
               )
    end

    test "AdminAuth.credential_fingerprint/2 uses keyed HMAC-SHA256 with length-prefixed username" do
      fp = AdminAuth.credential_fingerprint(@test_dashboard_user, @test_dashboard_pass)

      raw_unsalted =
        :sha256
        |> :crypto.hash("#{@test_dashboard_user}:#{@test_dashboard_pass}")
        |> Base.encode64()

      refute fp == raw_unsalted

      refute AdminAuth.credential_fingerprint("a:b", "c") ==
               AdminAuth.credential_fingerprint("a", "b:c")
    end

    test "stale unrouted ImportController.admin_auth/2 is removed" do
      Code.ensure_loaded!(DbserviceWeb.ImportController)
      refute function_exported?(DbserviceWeb.ImportController, :admin_auth, 2)
    end
  end

  describe "F-02: DataImport redirect allowlist and Authorization header stripping" do
    test "allows HTTPS redirects only to docs.google.com and *.googleusercontent.com" do
      base = "https://docs.google.com/spreadsheets/d/abc123/export?format=csv&id=abc123"

      assert {:ok, "https://doc-0k-2s-sheets.googleusercontent.com/export/csv?token=xyz"} =
               DataImport.resolve_allowed_redirect_url(
                 base,
                 "https://doc-0k-2s-sheets.googleusercontent.com/export/csv?token=xyz"
               )

      assert {:ok, "https://docs.google.com/spreadsheets/d/abc123/export?format=csv"} =
               DataImport.resolve_allowed_redirect_url(
                 base,
                 "/spreadsheets/d/abc123/export?format=csv"
               )

      for disallowed <- [
            "http://docs.google.com/spreadsheets/d/abc123/export",
            "https://evil.example/steal",
            "https://evilgoogleusercontent.com/export",
            "https://docs.google.com.evil.example/export",
            "https://.googleusercontent.com/export"
          ] do
        assert {:error, msg} = DataImport.resolve_allowed_redirect_url(base, disallowed),
               "expected error for redirect #{inspect(disallowed)}"

        assert msg =~ "Disallowed redirect host"
      end
    end

    test "strips Google SA Authorization header on non-docs.google.com targets" do
      token = "ya29.test-google-sa-token"

      docs_headers =
        DataImport.google_sheet_headers(
          "https://docs.google.com/spreadsheets/d/abc123/export?format=csv",
          token
        )

      assert {"Authorization", "Bearer #{token}"} in docs_headers

      for other_url <- [
            "https://doc-0k-2s-sheets.googleusercontent.com/export/csv?signed=1",
            "http://docs.google.com/spreadsheets/d/abc123/export",
            "https://evil.example/steal"
          ] do
        headers = DataImport.google_sheet_headers(other_url, token)

        refute Enum.any?(headers, fn {k, _v} -> String.downcase(k) == "authorization" end),
               "expected Authorization header to be stripped for #{other_url}"
      end
    end
  end

  describe "F-02: DataImport.extract_sheet_info/1 strict validation" do
    test "rejects path traversal, query/fragment injection, empty strings, and non-binaries" do
      for invalid <- [
            "../../etc/passwd",
            "abc?x=1",
            "abc#frag",
            "",
            "   ",
            "https://docs.google.com/spreadsheets/d/../../etc/passwd",
            "https://docs.google.com/open?id=../../etc/passwd",
            "https://docs.google.com/spreadsheets/d/bad..id/edit",
            nil
          ] do
        assert {:error, msg} = DataImport.extract_sheet_info(invalid),
               "expected error for #{inspect(invalid)}"

        assert msg =~ "Invalid sheet ID"
      end
    end

    test "accepts valid Google Sheets URLs (including multi-match URLs) and raw sheet IDs" do
      assert {:ok, "1BxiMVs0XRA5nFMdKvBdBZjgmUUqptlbs74OgvE2upms", "0"} =
               DataImport.extract_sheet_info(
                 "https://docs.google.com/spreadsheets/d/1BxiMVs0XRA5nFMdKvBdBZjgmUUqptlbs74OgvE2upms/edit#gid=0"
               )

      assert {:ok, "1BxiMVs0XRA5nFMdKvBdBZjgmUUqptlbs74OgvE2upms", "42"} =
               DataImport.extract_sheet_info(
                 "https://docs.google.com/spreadsheets/d/1BxiMVs0XRA5nFMdKvBdBZjgmUUqptlbs74OgvE2upms/edit?gid=42#gid=99"
               )

      assert {:ok, "first_Sheet-123", "7"} =
               DataImport.extract_sheet_info(
                 "https://docs.google.com/spreadsheets/d/first_Sheet-123/edit?next=spreadsheets/d/second_456&gid=7"
               )

      assert {:ok, "open_id-789", nil} =
               DataImport.extract_sheet_info("https://docs.google.com/open?id=open_id-789")

      assert {:ok, "1BxiMVs0XRA5nFMdKvBdBZjgmUUqptlbs74OgvE2upms", nil} =
               DataImport.extract_sheet_info("  1BxiMVs0XRA5nFMdKvBdBZjgmUUqptlbs74OgvE2upms  ")
    end
  end

  describe "F-03: verify_student parameter hardening" do
    test "rejects empty or non-map verification_params" do
      student = %Student{student_id: "STU-1", father_name: "Raj"}
      user = %User{first_name: "Asha", date_of_birth: ~D[2007-01-09]}

      refute StudentController.verify_student_and_user_data(student, user, %{})
      refute StudentController.verify_student_and_user_data(student, user, nil)
      refute StudentController.verify_student_and_user_data(student, user, ["first_name"])
    end

    test "rejects unknown, internal, and non-existing-atom keys without raising" do
      student = %Student{student_id: "STU-1", father_name: "Raj"}
      user = %User{first_name: "Asha", date_of_birth: ~D[2007-01-09]}

      refute StudentController.verify_student_and_user_data(student, user, %{
               "__struct__" => Student
             })

      refute StudentController.verify_student_and_user_data(student, user, %{
               "nonexistent_atom_12345" => "anything"
             })

      refute StudentController.verify_student_and_user_data(student, user, %{
               "first_name" => "Asha",
               "__meta__" => student.__meta__
             })

      # Tautological student_id and non-scalar / nonexistent fields are rejected
      refute StudentController.verify_student_and_user_data(student, user, %{
               "student_id" => "STU-1"
             })

      refute StudentController.verify_student_and_user_data(student, user, %{
               "board_medium" => nil
             })

      refute StudentController.verify_student_and_user_data(student, user, %{
               "grade" => 11
             })
    end

    test "rejects nil field values even when the stored student/user field is nil" do
      student = %Student{student_id: "STU-1", father_name: nil}
      user = %User{first_name: "Asha", email: nil}

      refute StudentController.verify_student_and_user_data(student, user, %{"email" => nil})

      refute StudentController.verify_student_and_user_data(student, user, %{
               "father_name" => nil
             })

      refute StudentController.verify_student_and_user_data(student, user, %{
               "first_name" => "Asha",
               "email" => nil
             })
    end

    test "rejects malformed, nil, or empty auth_group_id and invalid request shapes without raising 500" do
      student = %Student{student_id: "STU-1"}
      user = %User{id: 1, first_name: "Asha"}

      for bad_auth_group_id <- [nil, "", "not_an_int", "12abc", 1.5, [], %{}] do
        refute StudentController.verify_student_and_user_data(student, user, %{
                 "auth_group_id" => bad_auth_group_id
               })
      end

      # HTTP endpoint returns 200 is_verified: false for malformed auth_group_id without hitting Ecto
      conn =
        json_conn()
        |> put_req_header("authorization", "Bearer #{@test_bearer_token}")
        |> post("/api/student/verify-student", %{
          "student_id" => "STU-1",
          "verification_params" => %{"auth_group_id" => "not_an_int"}
        })

      assert %{"is_verified" => false} = json_response(conn, 200)

      # HTTP endpoint returns 400 for non-binary student_id or non-map verification_params
      for invalid_body <- [
            %{"student_id" => 12_345, "verification_params" => %{"first_name" => "Asha"}},
            %{"student_id" => "STU-1", "verification_params" => ["first_name"]},
            %{"student_id" => "STU-1"}
          ] do
        bad_conn =
          json_conn()
          |> put_req_header("authorization", "Bearer #{@test_bearer_token}")
          |> post("/api/student/verify-student", invalid_body)

        assert %{"error" => "Invalid verification request"} = json_response(bad_conn, 400)
      end
    end

    test "handles malformed or nil date_of_birth safely without raising" do
      student = %Student{student_id: "STU-1"}
      user_with_dob = %User{first_name: "Asha", date_of_birth: ~D[2007-01-09]}
      user_without_dob = %User{first_name: "Asha", date_of_birth: nil}

      assert StudentController.verify_student_and_user_data(student, user_with_dob, %{
               "date_of_birth" => "2007-01-09"
             })

      refute StudentController.verify_student_and_user_data(student, user_with_dob, %{
               "date_of_birth" => "2007-01-10"
             })

      refute StudentController.verify_student_and_user_data(student, user_with_dob, %{
               "date_of_birth" => "not-a-date"
             })

      refute StudentController.verify_student_and_user_data(student, user_with_dob, %{
               "date_of_birth" => nil
             })

      refute StudentController.verify_student_and_user_data(student, user_without_dob, %{
               "date_of_birth" => "2007-01-09"
             })
    end

    test "verifies valid allowlisted student and user fields" do
      student = %Student{
        student_id: "STU-1",
        father_name: "Raj",
        category: "Gen",
        stream: "pcm"
      }

      user = %User{
        first_name: "Asha",
        last_name: "Verma",
        date_of_birth: ~D[2007-01-09]
      }

      assert StudentController.verify_student_and_user_data(student, user, %{
               "first_name" => "Asha",
               "last_name" => "Verma",
               "father_name" => "Raj",
               "date_of_birth" => "2007-01-09"
             })

      refute StudentController.verify_student_and_user_data(student, user, %{
               "first_name" => "Asha",
               "father_name" => "Wrong"
             })
    end
  end
end
