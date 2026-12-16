defmodule DbserviceWeb.ExamOccurrenceControllerTest do
  use DbserviceWeb.ConnCase

  alias Dbservice.Exams

  setup %{conn: conn} do
    {:ok, exam} = Exams.create_exam(%{name: "JEE Mains #{System.unique_integer()}"})

    attrs = %{
      exam_id: exam.id,
      year: 2027,
      exam_session: 1,
      registration_start_date: "2026-11-01",
      registration_end_date: "2026-11-28",
      session_date: "2027-01-22"
    }

    {:ok, conn: put_req_header(conn, "accept", "application/json"), exam: exam, attrs: attrs}
  end

  defp create(conn, attrs) do
    conn |> post(~p"/api/exam_occurrence", attrs) |> json_response(201)
  end

  describe "create" do
    test "stores and renders the registration window as dates", %{
      conn: conn,
      exam: exam,
      attrs: attrs
    } do
      created = create(conn, attrs)

      assert %{
               "id" => id,
               "exam_id" => exam_id,
               "year" => 2027,
               "exam_session" => 1,
               "registration_start_date" => "2026-11-01",
               "registration_end_date" => "2026-11-28",
               "session_date" => "2027-01-22"
             } = created

      assert exam_id == exam.id
      assert conn |> get(~p"/api/exam_occurrence/#{id}") |> json_response(200) == created
    end

    test "takes the fields nested under exam_occurrence as well", %{conn: conn, attrs: attrs} do
      assert %{"registration_start_date" => "2026-11-01"} =
               create(conn, %{exam_occurrence: attrs})
    end

    test "creates an occurrence whose dates are not announced", %{conn: conn, exam: exam} do
      assert %{
               "exam_session" => nil,
               "registration_start_date" => nil,
               "registration_end_date" => nil
             } = create(conn, %{exam_id: exam.id, year: 2027})
    end

    test "answers 422 when registration closes before it opens", %{conn: conn, attrs: attrs} do
      resp =
        conn
        |> post(~p"/api/exam_occurrence", %{attrs | registration_end_date: "2026-10-31"})
        |> json_response(422)

      assert %{"errors" => %{"registration_end_date" => [msg]}} = resp
      assert msg == "cannot be earlier than registration_start_date"
    end

    test "answers 422 for a date that is not YYYY-MM-DD", %{conn: conn, attrs: attrs} do
      for bad <- ["28-11-2026", "28 Nov", "2026-11-31"] do
        resp =
          conn
          |> post(~p"/api/exam_occurrence", %{attrs | registration_end_date: bad})
          |> json_response(422)

        assert %{"errors" => %{"registration_end_date" => ["is invalid"]}} = resp
      end
    end

    test "answers 422 for a second occurrence of the same exam, year and session", %{
      conn: conn,
      exam: exam,
      attrs: attrs
    } do
      first = create(conn, attrs)

      resp = conn |> post(~p"/api/exam_occurrence", attrs) |> json_response(422)

      assert %{"errors" => %{"exam_id" => [msg]}} = resp
      assert msg == "already has an occurrence for this year and session"

      # The same for an exam that runs once a year and so has no session.
      once = %{exam_id: exam.id, year: 2028}
      create(conn, once)

      assert %{"errors" => %{"exam_id" => [^msg]}} =
               conn |> post(~p"/api/exam_occurrence", once) |> json_response(422)

      ids =
        conn
        |> get(~p"/api/exam_occurrence?#{[exam_id: exam.id, year: 2027]}")
        |> json_response(200)
        |> Enum.map(& &1["id"])

      assert ids == [first["id"]]
    end

    test "answers 422 without the exam or the year", %{conn: conn} do
      resp = conn |> post(~p"/api/exam_occurrence", %{exam_session: 1}) |> json_response(422)
      assert %{"errors" => %{"exam_id" => [_], "year" => [_]}} = resp
    end
  end

  describe "index" do
    test "filters by exam, year and session", %{conn: conn, exam: exam, attrs: attrs} do
      s1 = create(conn, attrs)
      s2 = create(conn, %{attrs | exam_session: 2})
      next_year = create(conn, %{attrs | year: 2028})

      ids = fn query ->
        conn
        |> get(~p"/api/exam_occurrence?#{query}")
        |> json_response(200)
        |> Enum.map(& &1["id"])
      end

      assert ids.(exam_id: exam.id) == [s1["id"], s2["id"], next_year["id"]]
      assert ids.(exam_id: exam.id, year: 2027) == [s1["id"], s2["id"]]
      assert ids.(exam_id: exam.id, year: 2027, exam_session: 2) == [s2["id"]]
    end

    test "is rendered with its window inside the exam", %{conn: conn, exam: exam, attrs: attrs} do
      created = create(conn, attrs)

      assert %{"exam_occurrences" => [occurrence]} =
               conn |> get(~p"/api/exam/#{exam.id}") |> json_response(200)

      assert occurrence == created
    end
  end

  describe "update" do
    setup %{conn: conn, attrs: attrs} do
      %{occurrence: create(conn, attrs)}
    end

    test "PUT and PATCH both change the window", %{conn: conn, occurrence: occurrence} do
      assert %{"registration_end_date" => "2026-12-05", "registration_start_date" => "2026-11-01"} =
               conn
               |> put(~p"/api/exam_occurrence/#{occurrence["id"]}", %{
                 registration_end_date: "2026-12-05"
               })
               |> json_response(200)

      assert %{"registration_start_date" => "2026-11-10", "registration_end_date" => "2026-12-05"} =
               conn
               |> patch(~p"/api/exam_occurrence/#{occurrence["id"]}", %{
                 registration_start_date: "2026-11-10"
               })
               |> json_response(200)
    end

    test "takes the fields nested under exam_occurrence as well", %{
      conn: conn,
      occurrence: occurrence
    } do
      assert %{"registration_end_date" => "2026-12-05"} =
               conn
               |> patch(~p"/api/exam_occurrence/#{occurrence["id"]}", %{
                 exam_occurrence: %{registration_end_date: "2026-12-05"}
               })
               |> json_response(200)
    end

    test "clears the dates with null", %{conn: conn, occurrence: occurrence} do
      assert %{"registration_start_date" => nil, "registration_end_date" => nil} =
               conn
               |> patch(~p"/api/exam_occurrence/#{occurrence["id"]}", %{
                 registration_start_date: nil,
                 registration_end_date: nil
               })
               |> json_response(200)
    end

    test "answers 422 when the new date puts the close before the open", %{
      conn: conn,
      occurrence: occurrence
    } do
      for payload <- [
            %{registration_end_date: "2026-10-31"},
            %{registration_start_date: "2026-11-29"}
          ] do
        resp =
          conn
          |> patch(~p"/api/exam_occurrence/#{occurrence["id"]}", payload)
          |> json_response(422)

        assert %{"errors" => %{"registration_end_date" => [_]}} = resp
      end

      assert %{"registration_start_date" => "2026-11-01", "registration_end_date" => "2026-11-28"} =
               conn |> get(~p"/api/exam_occurrence/#{occurrence["id"]}") |> json_response(200)
    end

    test "answers 422 when the update would duplicate another occurrence", %{
      conn: conn,
      attrs: attrs,
      occurrence: occurrence
    } do
      create(conn, %{attrs | exam_session: 2})

      resp =
        conn
        |> patch(~p"/api/exam_occurrence/#{occurrence["id"]}", %{exam_session: 2})
        |> json_response(422)

      assert %{"errors" => %{"exam_id" => [_]}} = resp
    end
  end

  describe "delete" do
    test "removes the occurrence, freeing its exam, year and session", %{
      conn: conn,
      attrs: attrs
    } do
      created = create(conn, attrs)

      assert conn |> delete(~p"/api/exam_occurrence/#{created["id"]}") |> response(204)

      assert conn
             |> get(~p"/api/exam_occurrence?#{[exam_id: attrs.exam_id]}")
             |> json_response(200) == []

      assert %{"id" => _} = create(conn, attrs)
    end
  end
end
