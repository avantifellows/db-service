# db-service Domain Context

This file defines the canonical language used by db-service. It includes the
Holistic Mentorship persistence and machine-contract terms approved for v1.

## Student Status History and Dropout Timestamps

last_updated: 2026-09-16

- LMS Add Student and Bulk Upload create a current `enrolled` status enrollment
  atomically with the Student, memberships, and creation audit.
- Full dropout ends the current status period and memberships, then creates a
  dropout period. Undo restores the same membership rows, ends the dropout period,
  and creates a new period matching the audited prior Student status (normally
  `enrolled`). Earlier status periods remain ended. The new period starts on the
  undo date; audits record its ID and the old status IDs that remain ended.
- Program-only dropout/undo leaves overall status history unchanged while another
  active Batch remains. Repeated undo, an extra current status row, or a missing
  configured prior status causes rejection; changes and audits remain atomic.
- Dropout/undo uses one second-precision UTC timestamp, captured after the Student
  lock and validation, for changed enrollments and the operation audit. Existing
  `inserted_at` values stay unchanged.
- [Historical timestamp repair](utils/dropout_timestamps/README.md) uses exact audit
  evidence, preserves valid later timestamps, and leaves incomplete or conflicting
  history unresolved. It changes only `updated_at` after separate approval of a
  fresh bounded manifest. No production repair has run; old inventory counts are
  stale and must not be used for apply.
- Existing-Student status backfill and unrelated import/re-enrollment APIs remain
  out of scope. No LMS code, request contract, or database schema change is needed.

Validation at `c76c6090`: 826 service tests, 24 repair tests, and configured checks
passed. Local Brave QA covered Add/Bulk, full and Program-only dropout/undo;
staging Add/cancel/two full cycles preserved history and an untouched control.

## Revised NVS Student Writes

- LMS is the authorization boundary for private NVS student writes; DB Service treats submitted actor metadata as trusted audit context.
- NVS school scope is established by matching school code and UDISE, current Program 64, and the student's Program 64 enrollment where applicable. The deployed Program 64 Product code is `TP-Async`, so it is not an NVS discriminator. Centre and `school.program_ids` are not part of this scope.
- PEN and Grade 10 Roll Number are the NVS creation identifiers in Approved mode only; in Phone mode the parent's phone is the creation identifier. HQ approved Annual Family Income only for the phone-registered cohort (`af_lms#645`); PEN and Grade 10 Roll no are still not collected. APAAR remains historical and read-only.
- Any active `g10_boards.code` is stored as that code; `Others` is stored as null. NVS writes store gender `Other`, while legacy input `Others` is accepted.
- NVS batch selection is exact by program, grade, and normalized stream. Missing or ambiguous matches are errors; there is no fallback batch.
- NVS grade/stream edits and program dropout preserve enrollments and batch memberships belonging to other programs.

## Language

### Core identities

**User**:
The canonical LMS login identity referenced by staff and Student records.
_Avoid_: account record, email identity

**Student**:
The canonical learner record identified internally by `student.id` and linked
to exactly one User through `student.user_id`.
_Avoid_: using business `student.student_id` as a database join key

**Program**:
The canonical organizational scope that groups eligible Schools and Students.
Holistic Profile eligibility currently supports Program IDs `1`, `74`, `78`,
`88`, `94`, and `99`.
_Avoid_: hard-coded School allowlist

**Academic Year**:
The year boundary that scopes a Holistic Phase Plan and Mentor-Mentee Mapping.
_Avoid_: mentorship cycle

### Holistic Mentorship

**Holistic Mentorship**:
A mentorship domain independent of Academic Mentorship, with its own Phases,
Mappings, Notes, Follow-up Notes, Historical Notes, Profiles, and regeneration
records.
_Avoid_: extending or reusing Academic Mentorship records

**Phase Plan**:
The ordered Grade 11 and Grade 12 Holistic Phase definition for one Program and
Academic Year.
_Avoid_: phase template, static eight-phase list

**Phase**:
A stable item in a Phase Plan with a Grade, title, order, a stored state
(Locked, Open, Replacement Draft or Archived), Markdown Guidance, and one or
more ordered Post-Session Questions. Only Locked and Open Phases are in the
Plan's sequence.
_Avoid_: storing the displayed Phase number as identity

**Replacement Draft**:
A Phase an Admin is preparing to take the place of a Grade's Active Phase. It
points at that Phase through `replaces_phase_id` and is hidden from Mentors.
_Avoid_: Locked Phase, copy of a Phase

**Archived Phase**:
A Phase that was replaced. Its Notes are kept; LMS hides it from Mentors and
shows it read-only to Admins.
_Avoid_: Closed Phase, deleted Phase

**Active Phase**:
The latest ordered Open Phase for a Grade in a Phase Plan, derived at read time.
_Avoid_: persisted active flag, manual Make Active action

**Phase State Transition**:
An audit event recording a Phase's state change (open, lock, replace or undo
of a replace), human actor, and occurrence time. The timeline lets LMS derive which Phase was Active when a
Mentor-Mentee Mapping began.
The authenticated email is the required actor snapshot; `actor_user_id` is an
optional link because LMS access does not require a canonical `user` row.
_Avoid_: persisted Active Phase, progress snapshot

**Phase Mutation Audit**:
A content-free actor/time record for Phase creation, definition edits, reorder,
or deletion. It stores no Guidance or Question snapshot and survives deletion
of a never-opened Phase.
The authenticated email is required and `actor_user_id` is optional.
_Avoid_: definition history, content snapshot

**Mentor-Mentee Mapping**:
A time-bounded assignment of one Student to one Mentor User at a School for a
Program and Academic Year. Ended rows remain as history. Assignment and end
events retain the authenticated actor email snapshot and may optionally link to
the canonical actor User; machine `assignment_source`, `end_source`, and
`end_reason` remain separate from human-entered assignment/end audit reasons.
ID-only system and reconciliation writers remain valid without email or human
reason snapshots.
_Avoid_: Academic Mentorship mapping, overwriting assignment history

**Post-Session Notes**:
The current official ordered answer set for one Mentee and stable Phase, with
optimistic revision and content-free mutation audit metadata.
_Avoid_: meeting record, answer revision archive

**Post-Session Note Audit**:
An immutable content-free event for a Notes mutation. Every event retains at
least one usable actor identity: a canonical `actor_user_id`, a nonblank
`actor_email` snapshot, or both. Email-only permission actors are valid, while
ID-only system and legacy writers remain valid.
_Avoid_: editable audit row, content snapshot

**Challenge Category**:
One fixed, coded Academic or Non-academic classification a Mentor selects for a
Mentee in Post-Session Notes, identified by a stable code. LMS owns the code
list, labels and validation.
_Avoid_: tag, challenge tag, issue type, free-text category

**Follow-up Note**:
An immutable answer set for one Student and stable Phase, added by its author
after that Phase's Post-Session Notes are submitted, answering up to three fixed
questions with a system submission time.
_Avoid_: editable note, extra Post-Session Notes, draft

**Dictation Usage Record**:
A content-free record of one LMS Dictation attempt by a Mentor: School, Program,
note kind, audio seconds, characters returned, outcome, detected language code,
and translation result. It never holds the Student, Phase, Question, text, or audio.
_Avoid_: transcript log, audio log, Dictation history

**Historical Holistic Notes**:
A provenance-bearing legacy answer set imported for a safely matched Student,
without inventing a canonical Phase, Mapping, or completion.
_Avoid_: migrated Post-Session Notes

**Student Profile**:
A journey-level set of ordered Question Set summaries generated from an
approved Profile Form and stored by immutable prompt/model configuration.
_Avoid_: raw questionnaire response, per-grade Profile

**Prompt Configuration**:
An immutable Prompt Version, exact template and hash, and exact model ID. One
registered configuration is explicitly Active; newest is never active by default.
_Avoid_: mutable prompt row, automatically latest prompt

**Regeneration Request**:
An idempotent request recorded for a human Admin to replace one Profile output
through the existing ETL flow while retaining the previous success on failure.
_Avoid_: synchronous generation request

**Profile Preflight**:
A bounded machine check that resolves a source User ID to one canonical Student
and verifies approved Form, entry Grade, Program, School, and current eligibility.
_Avoid_: best-effort identity matching

### Blended Learning Mentoring

**Blended Learning Mentoring**:
A mentorship domain for STP Voucher and STP Dropper Students, independent of
Academic and Holistic Mentorship, in which Blended Learning Mentors log
Conversations and Attempts and raise Mentor Flags. db-service owns the schema;
`af_lms` reads and writes the records directly; `etl-next` only drafts
write-ups from Call Recordings.
_Avoid_: reusing Holistic Mentorship or Intervention Flag records

**Blended Learning Mentor-Mentee Mapping**:
An Academic Year assignment of one Student to one Blended Learning Mentor
(`mentor_user_id`) in one Program, loaded by the
`blended_learning_mentor_assignment` import. Active means `ended_at IS NULL`.
_Avoid_: Holistic Mentor-Mentee Mapping, is_active

**Conversation**:
An immutable saved record of one contact between a Blended Learning Mentor and
a Student, the parent or sibling, or both, by call or in person, with a
summary, Action Items and sanitised notes. Its kind is `conversation`.
_Avoid_: Session, Post-Session Notes, Follow-up Note

**Attempt**:
An immutable logged contact that did not connect: a date and an optional note.
Stored with the Conversations as kind `attempt`; it never counts as contact.
_Avoid_: missed call, failed Conversation

**Conversation Draft**:
A mutable, unsaved write-up for one Student, created when a Mentor uploads a
Call Recording and filled by `etl-next`. It becomes a Conversation only when the
Mentor saves it. A Student has at most one open Conversation Draft.
_Avoid_: pending Conversation

**Transcription Request**:
The queued, running, completed or failed record asking `etl-next` to transcribe
one Conversation Draft's Call Recording and draft its write-up. `etl-next`
binds its run id with its first status post; the run id is derived from the
request key.
_Avoid_: Regeneration Request, transcription job

**Call Recording**:
An audio file in the private documents bucket, referenced by S3 key, kept for
six months and playable only by Blended Learning Admins. Its raw transcript is
a separate S3 object with the same retention.
_Avoid_: storing audio or transcripts in Postgres

**Action Item**:
A follow-up agreed in a Conversation, pushed from a Common Action Item, or
loaded from the latest entry in the Student's Profile Doc, owned by the
Student, the Mentor or the Parent, with no due date. Its only permitted change
is open to done, recording the later Conversation that closed it; a pushed
Action Item's text and owner also follow its Common Action Item while open, and
a re-import of the Profile Doc may delete its still-open Profile Doc Action
Items that the doc no longer lists.
_Avoid_: Action (a School Visit term), task

**Common Action Item**:
An Action Item a Blended Learning Admin pushes to a target (every Student with
an active Mapping, one grade, one Mentor's Students, or specific Students listed
by `student.student_id`, stored so a later push can reach them again). Only
Students with an active Mapping receive it. It is materialised at
push time as one open Action Item per targeted Student, at most one per
Student; Students mapped later get it only when it is pushed again. Removing it
is a soft removal that deletes its still-open Action Items and keeps done ones.
_Avoid_: template, broadcast, recurring task

**Resource**:
A titled `https://` link on the Mentors' Resources tab, ordered by position and
managed by Blended Learning Admins.
_Avoid_: Mentor Toolkit (one Resource), Student Links

**Mentor Flag**:
A concern raised on one Conversation for one Flag Recipient
(`emotional_wellbeing`, `physics`, `chemistry` or `maths`) with an optional
comment; at most one per Recipient per Conversation, with no resolution status.
_Avoid_: Intervention Flag, escalation

**Screener Feedback**:
A Blended Learning Mentor's two 1-5 ratings of the Student's Screener form (did
it help them understand the Student, and did the Student seem more comfortable
talking), asked once per Student on the first Conversation where the Mentor
ticks "Was the screener form used?" (`screener_used`). It is never asked again
for that Student, even under a later Mentor. A Conversation's `screener_used`
is NULL when the Student had no Screener link; Attempts never carry it.
_Avoid_: Screener survey, per-Conversation feedback

**Student Links**:
A Student's Profile Doc URL and Screener Link URL, loaded from the Profile
Dashboard Sheet by an LMS script, and an exact legacy last-contact date from
the Profile Doc: its latest dated conversation, with that conversation's
summary. The summary shows in the conversation history at that date but is not
a Conversation.
_Avoid_: Student Profile, Holistic questionnaire links

## Relationships

- A Program has one Phase Plan per Academic Year; a Phase Plan has ordered Phases.
- A Student has at most one active Mentor-Mentee Mapping per Academic Year.
- Post-Session Notes belong to one Student, one stable Phase, and their author.
- Post-Session Notes have zero or more distinct Challenge Categories; Follow-up
  Notes and Historical Holistic Notes have none.
- Follow-up Notes belong to one Student, one stable Phase, and their author;
  a Student and Phase may have many.
- Dictation Usage Records belong to a Mentor, School, and Program only; they are
  not Student content, so privacy deletion does not touch them.
- Mapping and Post-Session Note audit events retain immutable actor snapshots;
  canonical User links are optional where authenticated access has no User row.
- Mapping machine source/reason fields are never repurposed for human audit
  reasons; email and reason snapshots are nullable for system-created/ended
  rows and reject blank/whitespace values at the database boundary.
- A Student Profile belongs to the canonical Student journey and one immutable
  Prompt Configuration; older configurations remain retained.
- A Regeneration Request points to its human actor, Student, requested
  configuration, and ETL run/status.
- Holistic records may reference canonical User, Student, School, Program, and
  Academic Year identities but never Academic Mentorship-owned records.
- `db-service` owns schema, constraints, Profile machine APIs, and Student-side
  Mapping cleanup. `af_lms` owns product reads/writes; `etl-next` owns generation.
- A Student has at most one active Blended Learning Mentor-Mentee Mapping per
  Academic Year; a Conversation, Attempt or Conversation Draft records the
  mapped Mentor at the time and, separately, the email of whoever logged it.
- A Conversation has many Action Items, Photos and Mentor Flags; a Conversation
  saved from a Conversation Draft keeps the Draft's Call Recording and transcript
  keys.
- An Action Item has exactly one source: a Conversation, a Common Action Item or
  the Student's Profile Doc (at most one Profile Doc Action Item per Student,
  text and owner).
- A Conversation Draft has many Transcription Requests over time but at most one
  queued or running.
- A Student has at most one Screener Feedback, saved in the same transaction as
  the Conversation it was given on (same Student, `screener_used` true).
- A Visit Concern or Visit Highlight belongs to one School code and has Mentions
  from many Visits; a Visit has at most one Visit Note Summary.
- An Insight Request belongs to one Student, School, Program, Academic Year and
  requesting User; a Student has many over time but at most one `queued` or
  `running`, and an AI Mentorship Guide Item backs at most one Insight Request.
- An Insight Session belongs to one Student, School, Program, Academic Year and
  author User, and may name one Insight Request of the same Student; an author has
  at most one draft per Student.
- A Session Note audit belongs to one Insight Session and one actor User; a session
  has at most one `submitted` audit and any number of `submitted_edited` audits,
  one per revision.

## Invariants

- Main Postgres is the sole durable Holistic Mentorship store.
- Displayed Phase number, Active Phase, Student Context, progress summaries, and
  Grade 12 placeholders are derived rather than stored.
- Open/Locked transition history is retained with actor/time so past Active Phase
  state can be reconstructed without storing an Active or progress snapshot.
- Phase definition mutations retain content-free actor/time audit without storing
  prior Guidance or Question versions.
- Post-Session Note audits are immutable, keep nullable canonical User references,
  require a canonical User ID or nonblank actor email, and allow 500-character
  human reasons for draft-erasure events.
- Follow-up Notes require submitted Post-Session Notes for the same Student and
  Phase, and inserts are blocked after privacy deletion. Their only permitted
  update is a complete privacy erasure: a matching Student tombstone must exist,
  every nonnull answer becomes `Content erased under approved privacy request`,
  and null answers and all metadata (including timestamps) stay unchanged.
  Deletion, other edits and no-op updates remain forbidden.
- Raw questionnaire answers and rendered per-Student prompts are not persisted.
- Profile Program eligibility comes from the Student's one current School and
  that School's canonical Program IDs; it does not require a Program enrollment.
- Profile publication is atomic per Student and revalidates identity and scope.
- Student eligibility mutations end affected active Mappings atomically.
- Database sync includes all Holistic data for local and staging targets, including privacy-deletion markers. Oban job data is excluded from both targets.
- Blended Learning Conversations and Attempts are append-only (trigger); af_lms
  only inserts Photos, Mentor Flags and Screener Feedback and only moves Action Items open to done,
  apart from a Common Action Item's edit or removal, which updates or deletes its
  still-open Action Items, and the Profile Doc import, which inserts Profile Doc
  Action Items and deletes still-open ones the doc no longer lists.
- `etl-next` reads Transcription Requests and writes Conversation Draft content
  only through the db-service API; it receives the Student's gender and the
  session details, never names or phone numbers.
- Call Recording audio and raw transcripts live only in S3; Postgres keeps their
  keys.
- Visit Concern events are append-only (trigger) and records with events are never
  deleted; `etl-next` reaches Visit Concerns only through the db-service API.
- An Insight Request's state and fields agree (database CHECK); an Item linked
  from an Insight Request belongs to the same Student and cannot be deleted. The
  LMS and AI Mentorship Guide reach Insight Requests only over SQL; db-service has
  no API for them.
- A submitted Insight Session has a date, a submit time and non-blank Areas of
  concern and Immediate actions (database CHECK); a request named by an Insight
  Session cannot be deleted. The LMS reaches Insight Sessions only over SQL.
- Session Note audits are content-free and append-only (trigger); an Insight
  Session with an audit row cannot be deleted, while a draft with none can. Draft
  saves write no audit row. Rolling back the AI Test Insights migration drops the
  trigger, its function, all three tables and the `am_items_id_student_unique`
  index.

### Follow-up privacy erasure (LMS #412)

last_updated: 2026-10-16

`20261016120000_allow_holistic_follow_up_privacy_erasure` owns the trigger exception
and `holistic_mentorship_follow_up_erasures` schema; LMS owns the erasure transaction.
The caller acquires the Student advisory lock before row locks, erases existing
Profile/Historical/Post-Session content before inserting the privacy tombstone,
then erases Follow-up answers. One immutable companion audit per tombstone records
the actual current actor, reason, time and positive number of answer fields changed.
The original tombstone remains immutable, so the same transaction can finish an
older tombstone's Follow-up erasure without rewriting its original audit facts.
Unchanged repeats and zero-content requests create no companion audit.

There is no data backfill, new API or enabled privacy endpoint. External erasure
owners must adopt the LMS transaction contract; this migration does not erase
existing data or complete that operational rollout. Deploy schema before LMS.
Production should use forward fixes: `down` restores unconditional Follow-up
immutability and drops the companion table, losing its audit history, and cannot
restore erased text. Exercise rollback only on disposable databases.

### Phase replacement (LMS #614)

last_updated: 2026-12-07

`20261211141912_allow_holistic_mentorship_phase_replacement` lets LMS replace a
Grade's Active Phase with a new one and keep the old one as an Archived Phase.
LMS owns the transactions; the database only refuses states that should never
exist.

- `holistic_mentorship_phases.state` is one of `locked`, `open`,
  `replacement_draft`, `archived`.
- Transition rows are limited to the six changes LMS makes: `locked` to `open`,
  `open` to `locked`, `open` to `archived` and `replacement_draft` to `open`
  (replace), `open` to `replacement_draft` and `archived` to `open` (undo).
- `replaces_phase_id` links a replacement to the Phase it replaces and stays set
  after the replacement goes live. At most one Phase may point at a given Phase,
  a Replacement Draft must have the link, a Locked Phase must not, and a Phase
  cannot replace itself.
- `hm_phases_replacement_scope_check` keeps a replacement and its target in the
  same Phase Plan and Grade, checked from both sides. Its errors carry that
  constraint name.
- Not enforced here: that a Replacement Draft sits at the position right after
  its target, and which Phase is Active. LMS keeps both.

Deploy schema before LMS. It is additive: nothing uses the new states or the
column until LMS writes them. `down` fails once a row uses a new state; use
forward fixes on any database that holds Holistic data.

### Post-Session Note Challenge Categories (LMS #457)

last_updated: 2026-10-26

Challenge Categories are `category_code` rows in
`holistic_mentorship_post_session_note_challenges`, unique per Notes and code,
nonblank and at most 100 characters. No CHECK restricts the code list: LMS owns
it. Writes are guarded like Post-Session answers (blocked after
privacy deletion; deletes stay allowed for draft and privacy erasure).

The privacy tombstone records `post_session_challenges_erased`, the number of
Challenge Category rows LMS deleted before inserting it, as it does for
Post-Session answers. Tombstones are immutable, so the count must be written with
the tombstone or it can never be recorded. The column is `NOT NULL DEFAULT 0`
with a separate `>= 0` CHECK; existing tombstones predate Challenge Categories
and keep 0. There is no backfill. Deploy schema before the LMS release.

### Visit Concerns (LMS #470)

last_updated: 2026-10-29

`20261028120000_create_lms_visit_concerns` owns `lms_visit_concerns`,
`lms_visit_concern_mentions`, `lms_visit_concern_events` and
`lms_visit_note_summaries`, with no Ecto schemas. db-service owns the schema and the
machine APIs; `etl-next` groups Visit free text with an LLM and only calls those
APIs, never Postgres; `af_lms` reads the tables directly and writes the human
events. Names, types, defaults and the trigger match the af_lms e2e mirror
`20261027140000_add_lms_visit_concerns.sql`, plus the two event guard CHECKs below.
Timestamps are `timestamp(0)` without time zone holding UTC.

- **Visit Concern**: a durable per-School record (`kind = 'concern'`) of a problem
  PMs raise in Visit free text; `open` or `resolved`.
- **Visit Highlight**: the same kind of record for something going well
  (`kind = 'highlight'`); it has no status.
- **Mention**: a link from a record to one Visit that raised it, with a short
  snippet; at most one per record and Visit.
- **Live mention**: a Mention whose Visit is completed and not soft-deleted.
  Soft-deleting a Visit makes its Mentions non-live without any write.
- **Hidden record**: a record with no live mention. It is kept, never deleted.
- **Visit Note Summary**: one row per Visit with the fingerprint and prompt version
  it was last summarised with, and `summarised_at`.

Events (`resolved`, `reopened`, `comment`, `auto_reopened`) are append-only: a trigger
rejects every UPDATE and DELETE with SQLSTATE 23514, and the non-cascading FK means a
record with events cannot be deleted. Only `auto_reopened` names a Visit and has no
author or body. The guard CHECKs `lms_visit_concern_events_body_check` and
`lms_visit_concern_events_author_check` require every other event to have a
non-blank body of at most 2000 characters after trimming, a non-blank author, and no
Visit.

**Item labels** on the free text sent to `etl-next` come from stable keys and
positions plus class context (grade and subject), never from a teacher's or a
Student's name (`teacher_name`, `teachers[].name` and Student names are never read):

- every `classroom_observation` item is `"Grade 11 Physics class observation: <key>"`,
  or `"Grade 11 class observation: <key>"` / `"Physics class observation: <key>"`
  when only one is valid, else just `<key>`. `grade` must be an integer or a digit
  string from 1 to 99; `subject_name` is trimmed, whitespace-collapsed and capped
  at 40 characters.
- an `individual_af_teacher_interaction` teacher is `"Teacher <n> (<Subject>)"`, else
  `"Teacher <n>"`. `teachers[].id` is an LMS `user_permission` id (not a `teacher`
  id); the subject is the English `subject.name` of the single `teacher` row on
  `user_permission.user_id`, looked up in one query per chunk of Visits. No
  `user_id`, several teacher rows or no subject means no subject.

Labels are part of the fingerprint, so changing them re-summarises the Visits they
touch: adding class context did so (intended; nothing had run in production), and so
does a teacher's subject or `user_permission.user_id` changing later.

**Auto-reopen**: when PUT visit-summary mentions a resolved Concern and the Visit's
`visit_date` is strictly after the IST date of the Concern's latest `resolved` event
(latest by `inserted_at`, then id), the same transaction sets it `open` and appends
one `auto_reopened` event naming that Visit. A same-day or older Visit never undoes
a resolution, and a resolved Concern with no `resolved` event stays resolved.
Re-summarising a Visit never changes a status or erases history; Highlights are
never touched.

**Lock order** (PUT visit-summary): the Visit row `FOR UPDATE`, then, in one
`ORDER BY id FOR UPDATE` statement, every Concern-kind record the PUT can mention:
the body's `existing_id`s plus the Concerns the Visit mentioned before (all of them,
not only resolved ones). Both locks come before any mention is deleted or inserted,
because a mention insert's FK check takes `FOR KEY SHARE` on its record. Two PUTs
for different Visits at one School that both held that on a Concern and then asked
for `FOR UPDATE` would deadlock. Highlights and records the PUT creates are not
locked. The operation timestamp is the DB's `clock_timestamp()` (UTC, rounded to
the second), read after the locks, so an `auto_reopened` event is never stamped
before a resolution committed while the PUT waited. af_lms must lock Concern rows
`FOR UPDATE` in ascending id order before writing their events, so it and
db-service cannot deadlock, and must stamp them with `clock_timestamp()` after that
lock, not `NOW()` (the transaction start) or an app clock, so the history (ordered
by `inserted_at`, then id) follows lock order on both sides.

PUT trims record `text`, `snippet` and `prompt_version` and caps them at 500, 300
and 50 Unicode code points (as `char_length` counts, not graphemes); the columns
are plain `text` with no length CHECK. A NUL in any of them is a 400 `{error}`,
since Postgres text cannot hold one.

Record `text` and `snippet` are filtered from the Phoenix request log
(`:filter_parameters`). A body that cannot be parsed gets a 400 `{error}` without
the body being logged.

There is no data migration: the flow's first run is the backfill. Rollback drops the
trigger, the function and the tables; the LMS treats missing rows as "not summarised
yet". Deploy schema before LMS.

### AI Test Insights (LMS #549)

last_updated: 2026-11-27

`20261209025236_create_ai_test_insight_tables` owns `ai_test_insight_requests`,
`ai_test_insight_sessions` and `ai_test_insight_session_note_audits`, created in
that order, then the audit trigger function and trigger, with no API, Ecto schema
or context: db-service owns only the DDL. It also adds one unique index,
`am_items_id_student_unique` on (`id`, `student_id`), to AI Mentorship Guide's
`acad_mentorship_inference_items`, as the target of the request's Item key. `af_lms` reads and writes all three
tables directly; AI Mentorship Guide reads `ai_test_insight_requests` and updates a
request's progress (state, Item link, times, outcome code) and touches no other LMS
table. Rolling the migration back drops the trigger, the function, the three
tables and that index.
Consumers: af_lms #549, #550 and #551, ai-mentorship-guide #135 (af_lms ADR 0015).
CHECK constraints, indexes, the trigger and its function use the `ati_` prefix;
foreign keys keep Ecto's default names. Strings are `text` with CHECKs, not
Postgres enums. Timestamps are `timestamp(0)` without time zone holding UTC: the
defaults are `now() AT TIME ZONE 'UTC'`, because a plain `now()` stores the
connection's local time.

- **Test Insight**: one AI-written document about one Student, generated from the
  tests a Teacher selected and the Student's earlier Session Notes.
  _Avoid_: Report, Student Profile
- **Insight Request**: one Teacher's ask for a Test Insight for one Student and one
  chosen set of tests; it carries the progress of that run until the Test Insight
  is ready or the run has failed. The row is the whole contract between the LMS and
  AI Mentorship Guide: it also holds `notes_snapshot`, the copy of Session Notes
  the generator reads, and `selected_test_ids`, the ticked tests newest first.
  _Avoid_: job, regeneration request
- **Insight Session**: one offline mentoring conversation between a Teacher and a
  Student about test performance, recorded as one submitted set of Session Notes.
  _Avoid_: Mentorship session, Conversation
- **Session Notes**: the draft-to-submitted record of one Insight Session, written
  by the Teacher who held it: Areas of concern, Immediate actions and optional
  Other notes.
  _Avoid_: Post-Session Notes, Follow-up Note
- **Session Note audit**: one content-free row recording who submitted or later
  edited an Insight Session's Session Notes, when, and the session revision after
  that action.
  _Avoid_: note history, note version

Request invariants, enforced by the database:

- One `queued` or `running` request per Student (`ati_requests_active_student_unique`);
  a `completed`, `no_data` or `failed` request does not block the next one, and
  earlier requests are kept, so "generate again" repeats are valid.
- What each state requires (`ati_requests_lifecycle_check`): `queued` has no start,
  finish, Item or outcome code; `running` has a start time, maybe an Item, no finish
  and no code; `completed` has start, finish and Item and no code; `no_data` and
  `failed` have a finish time and an outcome code. An unknown state matches no branch.
- A request can become `failed` with no Item and no start time, so the LMS can close
  a request the generator never finished. A stalled request still holds the
  Student's running slot: before a retry the LMS sets it `failed` (e.g. `timed_out`)
  in the same transaction as the new insert.
- One request per Item (`ati_requests_inference_item_unique`). The FK from this
  LMS-owned table to AI Mentorship Guide's `acad_mentorship_inference_items` is
  intended: the generator cannot delete an Item a Test Insight depends on. It is a
  composite key on (`inference_item_id`, `student_id`), so the Item belongs to the
  request's Student, and neither row can move to another Student while linked.
- `selected_test_ids` is a non-empty array of non-empty strings; `notes_snapshot` is
  an array (default `[]`); `outcome_code` is snake_case, at most 64 characters, from
  a list the database does not restrict; `request_key` is unique, 1 to 64 letters,
  digits, `_` or `-`; `academic_year` is `YYYY-YYYY` with consecutive years.

Left to the two writers: request immutability, state order, the notes copy's
element shape and 5-session cap, time order (both should stamp times in UTC, in
SQL with `now() AT TIME ZONE 'UTC'`, never a plain `now()`), and setting
`updated_at` (no trigger). A late generator result
may overwrite a request the LMS already marked `failed` unless its update says
`WHERE state IN ('queued', 'running')`; the database allows either.

Session invariants, enforced by the database:

- One draft per author per Student (`ati_sessions_author_student_draft_unique`); once
  it is submitted the author can start the next draft. Another author's draft for
  the same Student is independent.
- A draft may be empty. A submitted session needs `session_date`, `submitted_at`
  (the first submit time; later edits keep it) and Areas of concern and Immediate
  actions that are not null, empty or whitespace only; Other notes stays optional
  (`ati_sessions_lifecycle_check`, which also rejects a draft with a submit time and
  any unknown state). `revision` starts at 1 and stays above 0.
- `insight_request_id` is optional; when set, the request belongs to the same
  Student (composite FK on (`insight_request_id`, `student_id`)), and a request a
  session names cannot be deleted.
- Optimistic saves need no extra constraint: the LMS updates
  `WHERE id = $1 AND revision = $2` and sets `revision = revision + 1`, so a stale
  tab changes no row.

Left to the LMS for sessions: the "not in the future" date rule (checked in India
time, because the database clock is UTC and would wrongly reject a session entered
between midnight and 05:30 India time), note length limits, and setting
`updated_at` (no trigger).

Session Note audit invariants, enforced by the database:

- Audit rows are content-free: the session, the actor User, the action
  (`submitted` or `submitted_edited`, `ati_session_note_audits_action_check`), the
  session's revision after the action (above 0,
  `ati_session_note_audits_revision_check`), `occurred_at` and `inserted_at`. No
  note text, no reason, no before or after values and no `updated_at`.
- One row per session and revision (`ati_session_note_audits_session_revision_unique`)
  and at most one `submitted` row per session
  (`ati_session_note_audits_one_submit_unique`); later edits add `submitted_edited`
  rows.
- Audit rows are append-only by trigger: `ati_session_note_audits_immutable` calls
  `ati_protect_session_note_audits()`, which rejects every UPDATE and DELETE with
  SQLSTATE 23514. There is no privacy erasure exception.
- A session with an audit row cannot be deleted: the session FK does not cascade
  and the audit row cannot be removed. This is how the database backs "submitted
  notes are not deleted in v1". Draft saves write no audit row, so a draft with no
  audit row can be deleted.

Deploy order: this schema, then AI Mentorship Guide, then the LMS. There is no data
migration.

### Blended Learning Test Insights

last_updated: 2026-12-16

`20261217090000_add_blended_learning_test_insights` lets Blended Learning Mentors
generate a Test Insight while logging a Conversation and attach it to that
Conversation (purely additive, reversible; db-service owns only the DDL, `af_lms`
reads and writes both columns directly over SQL):

- `ai_test_insight_requests.source`: `text NOT NULL DEFAULT 'ai_test_insights'` with
  CHECK `ati_requests_source_check` (`'ai_test_insights'` or `'blended_learning'`),
  keeping physical-centre and Blended Learning requests isolated.
- `ai_test_insight_requests.school_id`: `NOT NULL` dropped so Blended Learning
  requests succeed even when a Mentee lacks a current school enrolment; physical-centre
  requests still require `school_id` via CHECK `ati_requests_school_required_check`
  (`source = 'blended_learning' OR school_id IS NOT NULL`). Rollback restores `NOT NULL`.
- `blended_learning_conversations.insight_request_id`: nullable `bigint` with
  composite FK `blended_learning_conversations_insight_request_id_fkey` on
  (`insight_request_id`, `student_id`) -> `ai_test_insight_requests(id, student_id)`,
  CHECK `bl_conversations_insight_request_check` (`insight_request_id IS NULL OR kind = 'conversation'`),
  and partial unique index `bl_conversations_insight_request_unique` on
  `insight_request_id WHERE insight_request_id IS NOT NULL` (at most one
  Conversation per Test Insight).

Deploy schema before the LMS changes that write these columns.

## Example Dialogue

> **ETL engineer:** "Can I publish this Profile using the business Student ID?"
> **db-service engineer:** "No. Profile Preflight must resolve and return canonical
> `student.id`, and publication must revalidate it."

> **LMS engineer:** "Which Phase row is Active?"
> **db-service engineer:** "Derive the latest ordered Open Phase for that Grade;
> there is no stored active flag."

> **Operator:** "A new generation failed. Should the prior Profile be removed?"
> **db-service engineer:** "No. Keep the last successful Profile until an atomic
> replacement succeeds."

## Flagged Ambiguities

- Exact table decomposition and API route names follow existing Ecto and Phoenix
  conventions and are settled during the PRD and slice steps; the ownership and
  invariants above are fixed.
- The live staging deployment path may change, so release work must verify the
  currently active path rather than encode one historical workflow name.
- "flag": a Blended Learning **Mentor Flag** is unrelated to Intervention
  Flags.
- "session" now has three meanings in Main Postgres: the core `session` table,
  `acad_mentorship_inference_sessions` (a generator run) and
  `ai_test_insight_sessions` (an **Insight Session**).

### Missing initial enrolled status utility (2026-09-17)

`utils/lms_enrolled_status/repair.py` is a separate, local-only rehearsal utility
based after the historical timestamp repair stack. It recounts the 2026–2027
LMS-created, currently enrolled cohort with no status ER history, then proposes
bounded insert-only repairs from creation audits and original Batch/Grade dates.
School mismatch is not a blocker; all existing memberships and audits stay
unchanged. Students with existing status history, including the 152 accidental
undo cases, are out of scope. Fresh local production snapshot: 36,817 eligible,
unchanged from the chart. No production data repair has been run. See
`utils/lms_enrolled_status/README.md` for the report/apply safeguards and commands.

Full-cohort local follow-up: all 36,817 repaired in 74 batches, then every batch
replayed without duplicates; zero remaining. Existing Student/enrollment/audit
rows match the untouched snapshot. Apply commands totaled 26.09s; full loop
297.25s plus full-table verification 63.88s. No utility changes or production
access were needed.

### Accidental dropout/undo correction (2026-09-17)

The next chart box has 152 currently enrolled LMS-created Students, each with
one ended dropout status row and one linked dropout/undo cycle. The cohort owner
confirmed these were mistakes and should be continuously enrolled. Separate
`utils/lms_enrolled_status/cancel_accidental_dropout.py` corrects that row in
place to current enrolled from the original enrollment date, preserves the row
ID/inserted_at and old audit logs, and records before/after fields in a new repair
audit. School and other membership information remain untouched. This remains
local-only; production repair and coordination with the older historical
mutation timestamp utility are deferred. Operator guide:
`utils/lms_enrolled_status/ACCIDENTAL_DROPOUT.md`.

### Missing enrolled history before one dropout (2026-09-17)

`utils/lms_enrolled_status/backfill_before_dropout.py` handles the284 third-box
Students with one audited dropout and no undo. It adds one non-current enrolled
period from original enrollment date to dropout date plus a linked repair audit.
Student.status, all memberships, current dropout and all existing timestamps
remain unchanged. Repeated cycles and missing-audit cases remain separate.
Local-only report/apply and verification instructions: `BEFORE_DROPOUT.md` in
the same directory. No production repair or timestamp cleanup is included.

### Remaining singleton status cases (2026-09-17)

`remaining_cases.py` adds two non-current enrolled periods for the one completely
audited dropout→undo→dropout case, preserving both dropout rows and all prior
records. The other Student has no matching dropout audit in the local snapshot;
creation/membership/current-dropout dates support a possible July22–July27
period, but DB-evidence fallback is not approved. This case is report-only and
cannot be auto-applied. See `utils/lms_enrolled_status/REMAINING_CASES.md`.

September17 follow-up: user explicitly approved DB evidence for the singleton
Student20272025066071. `approved_db_exception.py` is pinned to that exact identity,
source audit and enrollment IDs/dates; adds only the July22→July27 ended enrolled
period plus a repair audit declaring the fallback and null dropout_audit_id.
Local apply/rerun and all-table preservation checks passed. The remaining-cases
report recognizes the completed exception.41 utility tests pass; no production
access or generic missing-audit bypass. All five chart groups now have utilities
and have passed separate local rehearsals.

### Coordinated status cleanup and timestamp repair (2026-09-17)

All five chart utilities are included in PR737's historical-utilities layer.
The timestamp report/coverage now validate accidental-status correction audits:
matched corrected status rows are preserve_status_correction, while original
membership mutation timestamps can still be repaired. Invalid/duplicate/stale
corrections are unresolved_status_correction and block related targets. New
backfill rows are not old audit targets. Run status cleanup first, then generate
fresh timestamp manifests; never reuse manifests across state changes. New
status utilities remain local-only. See utils/lms_enrolled_status/WORKFLOW.md.
