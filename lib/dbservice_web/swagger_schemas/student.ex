defmodule DbserviceWeb.SwaggerSchema.Student do
  @moduledoc false

  use PhoenixSwagger

  def student do
    %{
      Student:
        swagger_schema do
          title("Student")
          description("A student in the application")

          properties do
            student_id(:string, "Id for the student")
            father_name(:string, "Father's name")
            father_phone(:string, "Father's phone number")
            mother_name(:string, "Mother's name")
            mother_phone(:string, "Mother's phone number")
            category(:string, "Category")
            stream(:string, "Stream")
            user_id(:integer, "User ID for the student")
            physically_handicapped(:boolean, "Physically hadicapped")
            family_income(:string, "Annual income of family")
            father_profession(:string, "Father's profession")
            mother_profession(:String, "Mother's profession")
            mother_education_level(:string, "Mother's education level")
            time_of_device_availability(:string, "Time of device availability for a student")
            has_internet_access(:string, "If the family has internet access")
            primary_smartphone_owner(:string, "Primary smartphone owner")
            primary_smartphone_owner_profession(:string, "Profession of primary smartphone owner")

            board_stream(
              :string,
              "Stream or subjects chosen for the board (e.g., PCB, PCM, Commerce, Arts)"
            )

            school_medium(:string, "Medium of student's school")
            g12_graduating_year(:integer, "Expected Grade 12 graduating year")
            apaar_id(:string, "APAAR ID of a student")
            pen_number(:string, "PEN of a student")
            g10_board(:string, "Grade 10 board")
            g10_roll_no(:string, "Grade 10 roll number")
            tshirt_size(:string, "T-shirt size (XXS to XXXL)")
            track_pant_size(:string, "Track pant size (XXS to XXXL)")
            g10_school_state(:string, "State of the school where the student passed Grade 10")

            g10_school_name(
              :string,
              "Grade 10 school name, as printed on the Grade 10 marksheet"
            )

            g10_school_udise_code(:string, "11-digit UDISE code of the Grade 10 school")

            mode_of_coaching(
              :string,
              "Mode of the external coaching a Blended Learning student attends, e.g. Online, Offline, No Coaching"
            )

            coaching_name(:string, "Name of the external coaching institute")
          end

          example(%{
            student_id: "120180101057",
            father_name: "Narayan Pandey",
            father_phone: "8989898989",
            mother_name: "Lakshmi Pandey",
            mother_phone: "9998887777",
            category: "general",
            stream: "PCB",
            user_id: 1,
            physically_handicapped: false,
            family_income: "3LPA-6LPA",
            father_profession: "Unemployed",
            father_education_level: "UG",
            mother_profession: "Housewife",
            mother_education_level: "UG",
            time_of_device_availability: "2022-10-07",
            has_internet_access: "Yes",
            primary_smartphone_owner: "Father",
            primary_smartphone_owner_profession: "Employed",
            board_stream: "PCM",
            school_medium: "Hindi",
            g12_graduating_year: 2027,
            apaar_id: "123456789101",
            g10_board: "CENTRAL BOARD OF SECONDARY EDUCATION",
            g10_roll_no: "12345678",
            tshirt_size: "M",
            track_pant_size: "L",
            g10_school_state: "Madhya Pradesh",
            g10_school_name: "Govt Higher Secondary School Barwani",
            g10_school_udise_code: "23120100101",
            mode_of_coaching: "Offline",
            coaching_name: "Allen Career Institute"
          })
        end
    }
  end

  def students do
    %{
      Students:
        swagger_schema do
          title("Students")
          description("All students in the application")
          type(:array)
          items(Schema.ref(:Student))
        end
    }
  end

  def student_with_user do
    %{
      StudentWithUser:
        swagger_schema do
          title("Student with User")
          description("A student in the application along with user info")

          properties do
            student_id(:string, "Id for the student")
            father_name(:string, "Father's name")
            father_phone(:string, "Father's phone number")
            mother_name(:string, "Mother's name")
            mother_phone(:string, "Mother's phone number")
            category(:string, "Category")
            stream(:string, "Stream")
            user(:map, "User details associated with the student")
            apaar_id(:string, "APAAR ID of a student")
            pen_number(:string, "PEN of a student")
            g10_board(:string, "Grade 10 board")
            g10_roll_no(:string, "Grade 10 roll number")
          end

          example(%{
            student_id: "120180101057",
            father_name: "Narayan Pandey",
            father_phone: "8989898989",
            mother_name: "Lakshmi Pandey",
            mother_phone: "9998887777",
            category: "general",
            stream: "PCB",
            user: %{
              first_name: "Rahul",
              last_name: "Sharma",
              email: "rahul.sharma@example.com",
              phone: "9998887777",
              gender: "Male",
              address: "Bandra Complex, Kurla Road",
              city: "Mumbai",
              district: "Mumbai",
              state: "Maharashtra",
              pincode: "400011",
              role: "student"
            },
            apaar_id: "123456789101",
            g10_board: "CENTRAL BOARD OF SECONDARY EDUCATION",
            g10_roll_no: "12345678"
          })
        end
    }
  end

  def student_id_generation do
    %{
      StudentIdGeneration:
        swagger_schema do
          title("Student ID Generation")
          description("Details required to generate a student ID")

          properties do
            first_name(:string, "First name", required: true)
            date_of_birth(:string, "Date of birth", format: "date", required: true)
            gender(:string, "Gender", required: true)
            category(:string, "Category", required: true)
            grade(:integer, "Grade", required: true)
            region(:string, "Region", required: true)
            school_name(:string, "School name", required: true)
          end

          example(%{
            first_name: "Rahul",
            date_of_birth: "2003-04-17",
            gender: "Male",
            category: "OBC",
            grade: 12,
            region: "Bhopal",
            school_name: "JNV Durg"
          })
        end
    }
  end

  def student_id_generation_response do
    %{
      StudentIdGenerationResponse:
        swagger_schema do
          title("Student ID Generation Response")
          description("Response after generating a student ID")

          properties do
            student_id(:string, "Generated student ID", required: true)
          end

          example(%{
            student_id: "2410505647"
          })
        end
    }
  end

  def verification_params do
    %{
      VerificationParams:
        swagger_schema do
          title("Verification Parameters")
          description("Parameters to verify against")
          type(:object)

          properties do
            auth_group_id(:integer, "Auth Group ID")
            date_of_birth(:string, "Date of Birth", format: "date")
          end

          required([:auth_group_id])

          example(%{
            auth_group_id: 2,
            date_of_birth: "2003-04-17"
          })
        end
    }
  end

  def verification_result do
    %{
      VerificationResult:
        swagger_schema do
          title("Verification Result")
          description("Result of the student verification")
          type(:object)

          properties do
            is_verified(:boolean, "Verification status")
          end

          required([:is_verified])

          example(%{
            is_verified: true
          })
        end
    }
  end

  def verify_student_request do
    %{
      VerifyStudentRequest:
        swagger_schema do
          title("Verify Student Request")
          description("Request body for verifying a student")
          type(:object)

          properties do
            student_id(:string, "Student ID")
            verification_params(Schema.ref(:VerificationParams))
          end

          required([:student_id, :verification_params])

          example(%{
            student_id: "20190240808",
            verification_params: %{
              auth_group_id: 2,
              date_of_birth: "2007-01-09"
            }
          })
        end
    }
  end

  def student_with_enrollments do
    %{
      StudentWithEnrollments:
        swagger_schema do
          title("Student with Enrollments")
          description("Student data including user information and enrollment fields")

          properties do
            # Student fields
            student_id(:string, "Unique student identifier", required: false)
            apaar_id(:string, "APAAR ID for the student", required: false)
            pen_number(:string, "PEN for the student", required: false)
            g10_board(:string, "Grade 10 board", required: false)
            g10_roll_no(:string, "Grade 10 roll number", required: false)
            category(:string, "Student category (e.g., General, OBC, SC, ST)", required: false)
            status(:string, "Student status", required: false)

            # User fields
            first_name(:string, "First name", required: true)
            middle_name(:string, "Middle name", required: false)
            last_name(:string, "Last name", required: false)
            phone(:string, "Phone number", required: false)
            email(:string, "Email address", required: false)
            date_of_birth(:string, "Date of birth (YYYY-MM-DD)", format: :date, required: false)
            gender(:string, "Gender", required: false)
            father_name(:string, "Father's name", required: false)
            mother_name(:string, "Mother's name", required: false)

            # Enrollment fields
            g12_graduating_year(:integer, "Expected Grade 12 graduating year", required: false)
            auth_group(:string, "Auth group name", required: false)
            school_code(:string, "School code", required: false)
            batch_id(:string, "Batch ID", required: false)
            grade(:integer, "Grade number", required: false)
            grade_id(:integer, "Grade ID (alternative to grade number)", required: false)
            academic_year(:string, "Academic year (e.g., 2024-2025)", required: true)

            start_date(:string, "Enrollment start date (YYYY-MM-DD)",
              format: :date,
              required: true
            )
          end

          example(%{
            first_name: "John",
            last_name: "Doe",
            date_of_birth: "2005-05-15",
            gender: "Male",
            student_id: "STU12345",
            g12_graduating_year: 2027,
            category: "Gen",
            auth_group: "EnableStudents",
            school_code: "19062",
            batch_id: "EN-11-Photon-Eng-24",
            grade: 11,
            academic_year: "2025-2026",
            start_date: "2025-04-01"
          })
        end
    }
  end

  def lms_student_bulk_create_request do
    %{
      LmsStudentBulkCreateRequest:
        swagger_schema do
          title("LMS student bulk-create request")
          description("Bulk NVS student writes, including the registration-mode handshake")

          properties do
            registration_mode(
              :string,
              "Active registration mode. Must be exactly phone in this release.",
              required: true
            )

            registration_mode_version(
              :string,
              "Registration contract version. Must be exactly 1.",
              required: true
            )

            actor(:object, "Trusted LMS audit actor metadata")
            school(:object, "School code and UDISE code")
            program_id(:integer, "Program ID")
            upload(:object, "Upload metadata")
            academic_year(:string, "Academic year")
            start_date(:string, "Enrollment start date", format: :date)
            rows(Schema.array(:object), "Rows to classify and write", required: true)
          end

          example(%{
            registration_mode: "phone",
            registration_mode_version: "1",
            program_id: 64,
            academic_year: "2026-2027",
            start_date: "2026-07-01",
            rows: [%{row_number: 2, student_name: "Asha Kumar"}]
          })
        end
    }
  end

  def lms_student_update_request do
    %{
      LmsStudentUpdateRequest:
        swagger_schema do
          title("LMS student update request")

          description(
            "LMS student update fields, including the registration-mode handshake. " <>
              "The contact and household details (email through monthly_family_income) " <>
              "are collected for physical-centre programs only: sending one for a JNV " <>
              "NVS edit (program 64) answers 422. A string field sent blank is stored " <>
              "as NULL."
          )

          properties do
            registration_mode(
              :string,
              "Active registration mode. Must be exactly phone in this release.",
              required: true
            )

            registration_mode_version(
              :string,
              "Registration contract version. Must be exactly 1.",
              required: true
            )

            actor(:object, "Trusted LMS audit actor metadata")
            school(:object, "School code and UDISE code")
            program_id(:integer, "Program ID")
            academic_year(:string, "Academic year")
            start_date(:string, "Enrollment start date", format: :date)
            first_name(:string, "Student first name")
            last_name(:string, "Student last name")
            phone(:string, "Student phone")
            date_of_birth(:string, "Date of birth", format: :date)
            gender(:string, "Gender")
            category(:string, "Student category")
            physically_handicapped(:boolean, "CWSN status")
            board_stream(:string, "Board stream")
            stream(:string, "Canonical stream")
            father_name(:string, "Father's name")
            annual_family_income(:string, "Annual family income")

            g10_board(
              :string,
              "Grade 10 board code (active code from g10_boards, or Others stored as NULL)"
            )

            percentage_in_grade_10_math(
              :string,
              "Grade 10 Maths percentage (whole number from 0 to 100); accepted for JNV NVS (program 64) only; cannot be cleared (blank or null gets a 422)"
            )

            percentage_in_grade_10_science(
              :string,
              "Grade 10 Science percentage (whole number from 0 to 100); accepted for JNV NVS (program 64) only; cannot be cleared (blank or null gets a 422)"
            )

            tshirt_size(:string, "T-shirt size (XXS to XXXL); blank clears it")
            track_pant_size(:string, "Track pant size (XXS to XXXL); blank clears it")
            grade(:integer, "Grade number")

            email(:string, "Email address; blank clears it")

            whatsapp_phone(
              :string,
              "WhatsApp number, 10 digits with no leading zero; blank clears it"
            )

            address(:string, "Street address; blank clears it")
            city(:string, "City; blank clears it")
            district(:string, "District; blank clears it")
            state(:string, "State; blank clears it")
            pincode(:string, "Pincode, 6 digits with no leading zero; blank clears it")

            father_phone(
              :string,
              "Father's phone, 10 digits with no leading zero; blank clears it"
            )

            father_profession(:string, "Father's profession; blank clears it")
            father_education_level(:string, "Father's education level; blank clears it")
            mother_name(:string, "Mother's name; blank clears it")

            mother_phone(
              :string,
              "Mother's phone, 10 digits with no leading zero; blank clears it"
            )

            mother_profession(:string, "Mother's profession; blank clears it")
            mother_education_level(:string, "Mother's education level; blank clears it")
            guardian_name(:string, "Guardian's name; blank clears it")
            guardian_relation(:string, "Guardian's relation to the Student; blank clears it")

            guardian_phone(
              :string,
              "Guardian's phone, 10 digits with no leading zero; blank clears it"
            )

            guardian_profession(:string, "Guardian's profession; blank clears it")
            guardian_education_level(:string, "Guardian's education level; blank clears it")
            monthly_family_income(:string, "Monthly family income band; blank clears it")
          end

          example(%{
            registration_mode: "phone",
            registration_mode_version: "1",
            school: %{code: "JNV001", udise_code: "12345678901"},
            program_id: 64,
            first_name: "Asha"
          })
        end
    }
  end

  def registration_mode_mismatch_response do
    %{
      RegistrationModeMismatchResponse:
        swagger_schema do
          title("Registration-mode mismatch response")
          description("Returned before any LMS write processing when the handshake mismatches")

          properties do
            error(Schema.ref(:RegistrationModeMismatch), "Registration-mode mismatch details",
              required: true
            )
          end

          example(%{
            error: %{
              code: "registration_mode_mismatch",
              message: "Registration mode does not match the active LMS contract"
            }
          })
        end,
      RegistrationModeMismatch:
        swagger_schema do
          title("Registration-mode mismatch details")

          properties do
            code(:string, "Stable machine-readable error code", required: true)
            message(:string, "Human-readable mismatch explanation", required: true)
          end
        end,
      LmsStudentUpdateErrorResponse:
        swagger_schema do
          title("LMS student update error response")
          description("An update error, including phone Student ID conflicts")

          properties do
            error(Schema.ref(:LmsStudentUpdateError), "Update error details", required: true)
          end

          example(%{
            error: %{
              code: "phone_student_id_conflict",
              message: "Phone is already registered to another EnableStudents Student",
              fields: ["phone"],
              existing_match: %{
                school_code: "JNV002",
                school_name: "JNV Other",
                udise_code: "22345678901",
                district: "Hyderabad",
                state: "Telangana",
                grade: 11,
                program: "JNV NVS",
                stream: "engineering"
              }
            }
          })
        end,
      LmsStudentUpdateError:
        swagger_schema do
          title("LMS student update error details")

          properties do
            code(:string, "Stable machine-readable error code", required: true)
            message(:string, "Human-readable error explanation", required: true)
            fields(:array, "Input fields associated with the error", items: %{type: :string})
            existing_match(:map, "Redacted existing Student match for phone conflicts")
          end
        end
    }
  end
end
