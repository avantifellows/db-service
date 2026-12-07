defmodule DbserviceWeb.SwaggerSchema.Resource do
  @moduledoc false

  use PhoenixSwagger

  def resource do
    %{
      Resource:
        swagger_schema do
          title("Resource")
          description("A resource in the application")

          properties do
            name(
              Schema.array(:object),
              "Multilingual names for the resource, each with a language code and value",
              example: [
                %{lang: "en", value: "1. 9C01 Introduction - Matter in our Surroundings"},
                %{lang: "hi", value: "1. 9C01 परिचय - हमारे आस पास के पदार्थ"}
              ]
            )

            type(:string, "Resource type")
            subtype(:string, "Resource subtype")
            code(:string, "Resource code")
            type_params(:map, "Parameters of the resource type")
            subtype(:string, "Sub-type of a resource")
            source(:string, "Source of a resource")
            code(:string, "Code of a resource")
            purpose_ids(:array, "Purpose ids associated with the resource")
            learning_objective_ids(:array, "Learning objective ids associated with the resource")
            tag_ids(:array, "Tag ids associated with the resource")
            skill_ids(:array, "Skill ids associated with the resource")
            teacher_id(:integer, "Teacher id associated with the resource")
            exam_ids(:array, "Exam ids associated with the resource")

            topic_ids(
              Schema.array(:integer),
              "Every topic the resource is mapped to. A problem belongs to one chapter " <>
                "but may be mapped to zero or more topics, including topics from other " <>
                "chapters. On write this is the full desired set: topics not listed are " <>
                "unmapped, and `[]` clears them all. Omit the key to leave the mapping " <>
                "untouched (e.g. when moving a problem to another chapter).",
              example: [616, 712]
            )

            topic_id(
              :integer,
              "Deprecated single-topic form, kept for the currently deployed CMS. On write " <>
                "it sets the mapping to exactly this topic and must belong to the given " <>
                "chapter; on read it is the first entry of topic_ids. Use topic_ids instead."
            )

            cms_status(:string, "Status name from cms_status table. Also accepts cms_status_id.")
            cms_status_id(:integer, "cms_status.id value to set status directly")

            inserted_at(
              :string,
              "Created timestamp. Read only: set by the server and ignored on create/update.",
              format: "ISO-8601"
            )

            paragraph(
              :string,
              "Reading passage for comprehension problems (PATCH only). Upserts the shared paragraph linked to every `problem_lang` row of this resource via `paragraph_id`; ignored for non-comprehension subtypes."
            )

            lang_versions(
              Schema.array(:object),
              "Problem content per language, each entry with a lang_code and meta_data " <>
                "(problems only). Required with at least one entry when creating a problem. " <>
                "On PATCH the problem's languages are synced to exactly this list; a PATCH " <>
                "that sends a top-level meta_data without lang_versions is rejected with 422. " <>
                "The old flat lang_code + meta_data pair is no longer accepted.",
              example: [
                %{lang_code: "en", meta_data: %{text: "What is 2+2?"}},
                %{lang_code: "hi", meta_data: %{text: "2+2 क्या है?"}}
              ]
            )
          end

          example(%{
            name: [
              %{lang: "en", value: "1. 9C01 Introduction - Matter in our Surroundings"},
              %{lang: "hi", value: "1. 9C01 परिचय - हमारे आस पास के पदार्थ"}
            ],
            type: "video",
            subtype: "lecture",
            code: "RSC-001",
            type_params: %{"src_link" => "https://youtube.com/test_video"},
            source: "youtube",
            purpose_ids: [1, 2, 3],
            learning_objective_ids: [4, 5, 6],
            tag_ids: [5, 7, 9],
            skill_ids: [1, 3, 7],
            teacher_id: 1,
            exam_ids: [1, 2, 3],
            cms_status: "archived",
            inserted_at: "2026-10-28T09:30:00"
          })
        end
    }
  end

  def resources do
    %{
      Resources:
        swagger_schema do
          title("Resources")
          description("All resources in the application")
          type(:array)
          items(Schema.ref(:Resource))
        end
    }
  end

  def resource_curriculum do
    %{
      ResourceCurriculum:
        swagger_schema do
          title("ResourceCurriculum")
          description("A resource-curriculum in the application")

          properties do
            resource_id(:integer, "Resource id associated with the resource")
            curriculum_id(:integer, "Curriculum id associated with the resource")
            difficulty_level(:string, "Difficulty level of a resource")
            grade_id(:integer, "Grade id associated with the resource")
            subject_id(:integer, "Subject id associated with the resource")
          end

          example(%{
            resource_id: 1,
            curriculum_id: 1,
            difficulty_level: "medium"
          })
        end
    }
  end

  def resource_curriculums do
    %{
      ResourceCurriculums:
        swagger_schema do
          title("ResourceCurriculums")
          description("All resources-curriculums in the application")
          type(:array)
          items(Schema.ref(:ResourceCurriculum))
        end
    }
  end

  def resource_chapter do
    %{
      ResourceChapter:
        swagger_schema do
          title("ResourceChapter")
          description("A resource-chapter in the application")

          properties do
            resource_id(:integer, "Resource id associated with the resource")
            chapter_id(:integer, "Chapter id associated with the resource")
          end

          example(%{
            resource_id: 1,
            chapter_id: 1
          })
        end
    }
  end

  def resource_chapters do
    %{
      ResourceChapters:
        swagger_schema do
          title("ResourceChapters")
          description("All resources-chapters in the application")
          type(:array)
          items(Schema.ref(:ResourceCurriculum))
        end
    }
  end

  def resource_topic do
    %{
      ResourceTopic:
        swagger_schema do
          title("ResourceTopic")
          description("A resource-topic in the application")

          properties do
            resource_id(:integer, "Resource id associated with the resource")
            topic_id(:integer, "Topic id associated with the resource")
          end

          example(%{
            resource_id: 1,
            topic_id: 1
          })
        end
    }
  end

  def resource_topics do
    %{
      ResourceTopics:
        swagger_schema do
          title("ResourceTopics")
          description("All resources-topics in the application")
          type(:array)
          items(Schema.ref(:ResourceTopic))
        end
    }
  end

  def resource_concept do
    %{
      ResourceConcept:
        swagger_schema do
          title("ResourceConcept")
          description("A resource-concept in the application")

          properties do
            resource_id(:integer, "Resource id associated with the resource")
            concept_id(:integer, "Concept id associated with the resource")
          end

          example(%{
            resource_id: 1,
            concept_id: 1
          })
        end
    }
  end

  def resource_concepts do
    %{
      ResourceConcepts:
        swagger_schema do
          title("ResourceConcepts")
          description("All resources-topics in the application")
          type(:array)
          items(Schema.ref(:ResourceConcept))
        end
    }
  end

  def problem_language do
    %{
      ProblemLanguage:
        swagger_schema do
          title("ProblemLanguage")
          description("A problem-language in the application")

          properties do
            res_id(:integer, "Resource id associated with the resource")
            lang_id(:integer, "Language id associated with the resource")
            meta_data(:map, "Additional meta data for the session")
          end

          example(%{
            res_id: 1,
            lang_id: 1,
            meta_data: %{
              "difficulty" => "medium"
            }
          })
        end
    }
  end

  def problem_languages do
    %{
      ProblemLanguages:
        swagger_schema do
          title("ProblemLanguages")
          description("All problem-languages in the application")
          type(:array)
          items(Schema.ref(:ProblemLanguage))
        end
    }
  end

  def problem_resource do
    %{
      ProblemResource:
        swagger_schema do
          title("ProblemResource")
          description("A problem-resource in the application")

          properties do
            name(
              Schema.array(:object),
              "Multilingual names for the resource, each with a language code and value",
              example: [
                %{lang: "en", value: "1. 9C01 Introduction - Matter in our Surroundings"},
                %{lang: "hi", value: "1. 9C01 परिचय - हमारे आस पास के पदार्थ"}
              ]
            )

            type(:string, "Resource type")
            type_params(:map, "Parameters of the resource type")
            subtype(:string, "Sub-type of a resource")
            source(:string, "Source of a resource")
            code(:string, "Code of a resource")
            purpose_ids(:array, "Purpose ids associated with the resource")
            learning_objective_ids(:array, "Learning objective ids associated with the resource")
            tag_ids(:array, "Tag ids associated with the resource")
            skill_ids(:array, "Skill ids associated with the resource")
            teacher_id(:integer, "Teacher id associated with the resource")

            topic_ids(
              Schema.array(:integer),
              "Every topic the resource is mapped to. A problem belongs to one chapter " <>
                "but may be mapped to zero or more topics, including topics from other " <>
                "chapters. On write this is the full desired set: topics not listed are " <>
                "unmapped, and `[]` clears them all. Omit the key to leave the mapping " <>
                "untouched (e.g. when moving a problem to another chapter).",
              example: [616, 712]
            )

            topic_id(
              :integer,
              "Deprecated single-topic form, kept for the currently deployed CMS. On write " <>
                "it sets the mapping to exactly this topic and must belong to the given " <>
                "chapter; on read it is the first entry of topic_ids. Use topic_ids instead."
            )

            inserted_at(
              :string,
              "Created timestamp of the problem. Read only: set by the server and ignored " <>
                "on create/update.",
              format: "ISO-8601"
            )

            lang_versions(
              Schema.array(:object),
              "All language versions of the problem, each with a lang_code and meta_data. " <>
                "This is the only place problem content is returned; there is no top-level " <>
                "meta_data or lang_code.",
              example: [
                %{lang_code: "en", meta_data: %{text: "What is 2+2?"}},
                %{lang_code: "hi", meta_data: %{text: "2+2 क्या है?"}}
              ]
            )

            paragraph(
              :string,
              "Reading passage when `subtype` is `comprehension`; stored in `paragraph.body` and linked via `problem_lang.paragraph_id`."
            )

            curriculum_id(:integer, "Curriculum id associated with the resource")
            grade_id(:integer, "Grade id associated with the resource")
            subject_id(:integer, "Subject id associated with the resource")
            concepts(:array, "Concepts associated with the resource")

            tests(
              Schema.array(:object),
              "Tests this problem appears in, each with a test_id and test_code. " <>
                "Always present; an empty array when the problem is in no test.",
              example: [%{test_id: 12, test_code: "TEST_ABC"}]
            )
          end

          example(%{
            name: [
              %{lang: "en", value: "Coulomb's Law"},
              %{lang: "hi", value: "कूलॉम्ब का नियम"}
            ],
            type: "problem",
            type_params: %{
              "marks" => 60,
              "duration" => "60",
              "subjects" => [
                %{
                  "marks" => 12,
                  "sections" => [
                    %{
                      "name" => "section 1",
                      "marks" => 6,
                      "optional" => %{},
                      "compulsory" => %{
                        "problems" => [
                          %{"id" => 4, "neg_marks" => [-1], "pos_marks" => [1, 2]},
                          %{"id" => 5, "neg_marks" => [-1], "pos_marks" => [1, 2]}
                        ]
                      }
                    }
                  ],
                  "subject_id" => 1
                }
              ],
              "neg_marks" => [-0.5, -1],
              "pos_marks" => [0.5, 1, 1.5, 2],
              "grade_name" => 12,
              "curriculum_name" => "TNJEE"
            },
            subtype: "mcq",
            source: "internal",
            code: "PROB_COULOMB_001",
            purpose_ids: [1, 2, 3],
            learning_objective_ids: [4, 5, 6],
            tag_ids: [5, 7, 9],
            skill_ids: [1, 3, 7],
            teacher_id: 1,
            inserted_at: "2026-10-28T09:30:00",
            lang_versions: [
              %{lang_code: "en", meta_data: %{text: "What is 2+2?"}},
              %{lang_code: "hi", meta_data: %{text: "2+2 क्या है?"}}
            ],
            curriculum_id: 1,
            grade_id: 12,
            subject_id: 2,
            concepts: [
              %{
                name: [
                  %{lang: "en", value: "Coulomb's Law"},
                  %{lang: "hi", value: "कूलॉम्ब का नियम"}
                ],
                topic_id: 5
              }
            ],
            tests: [%{test_id: 12, test_code: "TEST_ABC"}]
          })
        end
    }
  end

  def move_resources do
    %{
      MoveResourcesRequest:
        swagger_schema do
          title("MoveResourcesRequest")

          description(
            "Request body for moving one or more problems to a new curriculum/grade/subject/chapter/topic"
          )

          properties do
            resource_ids(
              Schema.array(:integer),
              "List of resource (problem) IDs to move (required, non-empty)"
            )

            curriculum_grades(
              Schema.array(:object),
              "Target curriculum and grade(s); each item has curriculum_id and grade_id"
            )

            subject_id(:integer, "Target subject ID")
            chapter_id(:integer, "Target chapter ID")

            topic_ids(
              Schema.array(:integer),
              "Full desired set of topics for every moved resource; `[]` clears them. " <>
                "Topics need not belong to the target chapter. Omit the key (and topic_id) " <>
                "to move the resources to the new chapter while keeping their current topics.",
              example: [616, 712]
            )

            topic_id(
              :integer,
              "Deprecated single-topic form, kept for the currently deployed CMS. Must belong " <>
                "to the target chapter. Use topic_ids instead."
            )
          end

          example(%{
            resource_ids: [5014, 5015],
            curriculum_grades: [%{curriculum_id: 3, grade_id: 4}],
            subject_id: 4,
            topic_ids: [616, 712],
            chapter_id: 220
          })
        end,
      MoveResourcesResponse:
        swagger_schema do
          title("MoveResourcesResponse")
          description("List of updated resources after move")
          type(:array)
          items(Schema.ref(:Resource))
        end
    }
  end

  def tests_containing_problems do
    %{
      TestsContainingProblemsRequest:
        swagger_schema do
          title("TestsContainingProblemsRequest")
          description("Request body for listing which tests contain the given problem IDs")

          properties do
            problem_ids(
              Schema.array(:integer),
              "List of problem (resource) IDs to look up"
            )
          end

          example(%{problem_ids: [5014, 5015]})
        end,
      TestsContainingProblemsResponse:
        swagger_schema do
          title("TestsContainingProblemsResponse")

          description(
            "For each requested problem ID: problem_id, problem_code, and list of tests that contain it"
          )

          properties do
            problem_tests(
              Schema.array(:object),
              "One entry per requested problem: problem_id, problem_code, tests (array of test_id, test_code, name)"
            )
          end
        end
    }
  end

  def problems_batch do
    %{
      ProblemsBatchCreateRequest:
        swagger_schema do
          title("ProblemsBatchCreateRequest")

          description(
            "Batch create problems. Optional top-level `paragraph` is created once and shared by all " <>
              "comprehension problems in the same request. Each `problems[i]` matches POST /api/resource " <>
              "for type problem (type may be omitted)."
          )

          properties do
            paragraph(
              :string,
              "Optional reading-comprehension passage; created once and linked to every comprehension problem in this batch"
            )

            problems(
              Schema.array(:object),
              "Payloads for each problem to create (same shape as ProblemResource)"
            )
          end

          example(%{
            paragraph: "This is the shared reading passage for the comprehension set.",
            problems: [
              %{
                subtype: "comprehension",
                name: [%{lang_code: "en", resource: "Q1"}],
                lang_versions: [
                  %{
                    lang_code: "en",
                    meta_data: %{text: "q1", answer: ["2"], options: ["o1", "o2"]}
                  }
                ]
              },
              %{
                subtype: "comprehension",
                name: [%{lang_code: "en", resource: "Q2"}],
                lang_versions: [
                  %{
                    lang_code: "en",
                    meta_data: %{text: "q2", answer: ["1"], options: ["o1", "o2"]}
                  }
                ]
              }
            ]
          })
        end,
      ProblemsBatchResponse:
        swagger_schema do
          title("ProblemsBatchResponse")
          description("Created resources (same shape as GET resource) and per-index failures")

          properties do
            created(Schema.array(:object), "Successfully created problems (Resource shape)")
            failed(Schema.array(:object), "Entries with index and error or errors")
          end
        end,
      ProblemsBatchUpdateRequest:
        swagger_schema do
          title("ProblemsBatchUpdateRequest")

          description(
            "Batch update; each object includes id (resource id) and PATCH fields like PATCH /api/resource"
          )

          properties do
            paragraph(
              :string,
              "Optional reading-comprehension passage; updates the shared paragraph linked to every comprehension problem in this batch"
            )

            problems(Schema.array(:object), "Problem patches with id")
          end

          example(%{
            paragraph: "Updated shared reading passage for the comprehension set.",
            problems: [
              %{id: 5014, lang_versions: [%{lang_code: "en", meta_data: %{text: "updated"}}]},
              %{id: 5015, chapter_id: 100}
            ]
          })
        end,
      ProblemsBatchUpdateResponse:
        swagger_schema do
          title("ProblemsBatchUpdateResponse")

          properties do
            updated(Schema.array(:object), "Successfully updated resources (Resource shape)")
            failed(Schema.array(:object), "Entries with index and error or errors")
          end
        end
    }
  end

  def similar_search do
    %{
      SimilarSearchRequest:
        swagger_schema do
          title("SimilarSearchRequest")
          description("A problem's per-language question texts to check for near-duplicates")

          properties do
            languages(
              Schema.array(:object),
              "One entry per language: {lang_code, text, options}. text is raw " <>
                "meta_data.text (HTML/LaTeX). options is the optional list of raw " <>
                "meta_data.options strings, in their original order; supply it and the " <>
                "options are scored alongside the question, omit it and only the " <>
                "question is scored"
            )

            curriculum_id(
              :integer,
              "Optional. Restrict matches to problems in this curriculum. " <>
                "Omit to match across all curricula (deprecated fallback)",
              required: false
            )
          end

          example(%{
            curriculum_id: 9,
            languages: [
              %{
                lang_code: "en",
                text: "<div>What is the value of \\(2+2\\)?</div>",
                options: ["<div>3</div>", "<div>4</div>", "<div>5</div>", "<div>6</div>"]
              },
              %{
                lang_code: "hi",
                text: "<div>\\(2+2\\) का मान क्या है?</div>",
                options: ["<div>3</div>", "<div>4</div>", "<div>5</div>", "<div>6</div>"]
              }
            ]
          })
        end,
      SimilarSearchResponse:
        swagger_schema do
          title("SimilarSearchResponse")

          description(
            "Near-duplicate matches (> 0.75), per language, sorted by score desc. " <>
              "match_score is the question similarity, or the lower of the question " <>
              "and options similarity when the request supplied options. Scoped to " <>
              "curriculum_id when the request supplies it; archived problems are " <>
              "always excluded"
          )

          properties do
            problems(Schema.array(:object), "Matches: {id, code, lang_code, match_score}")
          end

          example(%{
            problems: [
              %{id: 8323, code: "P0008323", lang_code: "en", match_score: 0.83}
            ]
          })
        end
    }
  end
end
