# Roadmap

The working plan for this project: what we're building, the database design,
and what's done or still to do. Update the checkboxes as steps are finished.

**Legend:** ✅ done · 🔄 in progress · ⬜ not started

---

## 1. What the app does

A user signs in, works inside a **workspace**, uploads `.txt` / `.md` notes,
and chats with an AI assistant that:

- answers from those notes (**RAG**: retrieval-augmented generation), and
- creates real rows in `tasks` when asked ("remind me to…") through
  **tool calling**.

Supabase is the whole backend. The Flutter app talks to **our own versioned
REST API** (`/v1/...`) and never sees a table. The API is described by an
**OpenAPI contract**, the only thing the frontend depends on.

```mermaid
flowchart LR
  app["Flutter app<br/>web + Android"] -->|"sign in / refresh"| auth["Supabase Auth<br/>JWT + refresh token"]
  app -->|"REST /v1 + JWT"| api["Edge Function: api<br/>Hono + zod + OpenAPI"]
  app -->|"signed upload URL"| storage["Storage<br/>private bucket"]
  api -->|"SQL as the user (RLS)"| db[("Postgres<br/>RLS + pgvector")]
  api -->|"signed URLs"| storage
  api --> claude["Claude API<br/>answers + tool calls"]
```

### How the API stays secure (defense in depth)

1. **Supabase Auth** issues the JWT and refresh token. `supabase_flutter`
   stores them and refreshes automatically.
2. **The `api` function** checks the JWT, validates every request body
   against its zod schema, and rejects anything outside the contract.
3. It then runs its SQL **as the user**, in a transaction with
   `set local role authenticated` and the user's JWT claims. This is the
   same thing the built-in table API does, so `auth.uid()`, grants and RLS
   still apply. A bug in a handler can't leak another user's rows.
4. **The built-in table API (Data API) is turned off**, so the tables are
   reachable only through our endpoints.

### The chat request, step by step

1. Flutter calls `POST /v1/workspaces/{id}/chat` with the user's JWT.
2. The API finds the closest `document_chunks` in the workspace. This is
   the RAG step, and RLS limits it to workspaces the user belongs to.
3. It sends Claude the question, those chunks, and a `create_task` tool.
4. If Claude calls the tool, the API inserts into `tasks` as the user.
5. The answer streams back. Flutter shows it, plus a "Task created" card.

---

## 2. Database design

### Entity diagram

```mermaid
erDiagram
  AUTH_USERS ||--|| PROFILES : "has"
  AUTH_USERS ||--o{ WORKSPACE_MEMBERS : "belongs to"
  WORKSPACES ||--o{ WORKSPACE_MEMBERS : "has"
  WORKSPACES ||--o{ DOCUMENTS : "contains"
  DOCUMENTS  ||--o{ DOCUMENT_CHUNKS : "split into"
  WORKSPACES ||--o{ MESSAGES : "chat history"
  WORKSPACES ||--o{ TASKS : "contains"
  MESSAGES   |o--o{ TASKS : "created from"
```

### Security rules that apply to every table

- **Lock 0, schema:** app tables live in `public`. Helper functions live in
  `private`, which the API can't reach.
- **Lock 1, grants:** nothing is granted automatically
  (`00_lock_down_defaults.sql`). Each script grants only the columns and
  actions the app needs, to `authenticated` only. `anon` gets nothing.
- **Lock 2, RLS:** each script runs `enable row level security`, because
  auto-RLS is off in this project. Every table from `documents` onward uses
  the same membership check: `private.is_member(workspace_id)`.
- Ownership columns (`owner_id`, `created_by`, …) default to `auth.uid()`
  and are **not** granted for insert, so a user can't claim to be someone else.
- After each script, check **Advisors → Security Advisor**.
- Grants and policies are written for the `authenticated` role, because the
  API runs every query as that role with the caller's JWT claims.

### Tables

#### ✅ `profiles` (`01_profiles.sql`)

| Column | Type | Rules |
|---|---|---|
| `id` | uuid | PK, → `auth.users` on delete cascade |
| `display_name` | text | not null, 1–80 chars |
| `created_at` | timestamptz | default `now()` |

- **Grants:** `select`, `update (display_name)`
- **Policies:** select and update only your own row
- **Trigger:** `private.handle_new_user()` creates the row on signup

#### ✅ `workspaces` (`02_workspaces.sql`)

| Column | Type | Rules |
|---|---|---|
| `id` | uuid | PK, default `gen_random_uuid()` |
| `name` | text | not null, 1–80 chars |
| `owner_id` | uuid | not null, default `auth.uid()`, → `auth.users` on delete cascade |
| `created_at` | timestamptz | default `now()` |

- **Grants:** `select`, `insert (name)`, `update (name)`, `delete`
- **Policies:**
  - select: `owner_id = me OR is_member(id)`. The owner check is needed
    because the membership row may not exist yet when an insert returns
    the new row.
  - insert: `owner_id = me`
  - update / delete: owner only
- **Trigger:** after insert, add the creator to `workspace_members` as `owner`

#### ✅ `workspace_members` (`02_workspaces.sql`)

| Column | Type | Rules |
|---|---|---|
| `workspace_id` | uuid | → `workspaces` on delete cascade |
| `user_id` | uuid | → `auth.users` on delete cascade |
| `role` | text | not null, `'owner'` or `'member'`, default `'member'` |
| `created_at` | timestamptz | default `now()` |
| | | **PK (`workspace_id`, `user_id`)** |

- **Grants:** `select` only. Rows are written by the trigger, and later by
  an invite function.
- **Policies:** select: `is_member(workspace_id)`
- **Helper:** `private.is_member(ws uuid) returns boolean`, with
  `security definer` and `stable`. It avoids infinite RLS recursion when a
  policy on this table reads this same table.

#### ✅ `documents` (`03_documents.sql`)

| Column | Type | Rules |
|---|---|---|
| `id` | uuid | PK, default `gen_random_uuid()` |
| `workspace_id` | uuid | not null, → `workspaces` on delete cascade |
| `uploaded_by` | uuid | default `auth.uid()`, → `auth.users` on delete set null |
| `title` | text | not null, 1–200 chars |
| `storage_path` | text | not null, unique, must equal `{workspace_id}/{id}.{ext}` (check) |
| `mime_type` | text | `'text/plain'` or `'text/markdown'` |
| `size_bytes` | int | > 0 and ≤ 1 MB |
| `status` | text | `pending` → `uploaded` → `processing` → `ready` / `failed` |
| `created_at` | timestamptz | default `now()` |

- **Grants:** `select`, `insert (id, workspace_id, title, storage_path, mime_type, size_bytes)`, `update (status)`, `delete`
- **Policies:** all actions need `is_member(workspace_id)`
- **Storage:** a private bucket `documents`. Policies on `storage.objects`
  check `is_member(first folder of the path)`.

#### ⬜ `document_chunks` (`04_document_chunks.sql`)

| Column | Type | Rules |
|---|---|---|
| `id` | bigint | PK, identity |
| `document_id` | uuid | → `documents` on delete cascade |
| `workspace_id` | uuid | → `workspaces` on delete cascade. Copied here so search and RLS need no join. |
| `chunk_index` | int | unique together with `document_id` |
| `content` | text | not null |
| `embedding` | vector(384) | `gte-small`, built into Supabase Edge Functions |

- **Extension:** `vector` (pgvector), with an HNSW index on `embedding`
- **Grants:** `select` only. Chunks are written by the Edge Function during
  ingestion.
- **Function:** `match_chunks(query_embedding, workspace_id, match_count)`
  with `security invoker`, so RLS still applies.

#### ⬜ `messages` (`05_messages.sql`)

| Column | Type | Rules |
|---|---|---|
| `id` | bigint | PK, identity |
| `workspace_id` | uuid | → `workspaces` on delete cascade |
| `user_id` | uuid | default `auth.uid()`. Null for assistant messages. |
| `role` | text | `'user'` or `'assistant'` |
| `content` | text | not null |
| `created_at` | timestamptz | default `now()` |

- **Grants:** `select`, `insert (workspace_id, content)`
- **Policies:** select needs `is_member`. Insert needs `is_member` and
  `role = 'user'`.
- **Open question (decide in M3):** how the Edge Function writes `assistant`
  rows without letting users fake them.

#### ⬜ `tasks` (`06_tasks.sql`)

| Column | Type | Rules |
|---|---|---|
| `id` | uuid | PK, default `gen_random_uuid()` |
| `workspace_id` | uuid | → `workspaces` on delete cascade |
| `title` | text | not null, 1–200 chars |
| `due_date` | date | nullable |
| `status` | text | `'todo'` or `'done'`, default `'todo'` |
| `source` | text | `'manual'` or `'ai'`, default `'manual'` |
| `source_message_id` | bigint | → `messages` on delete set null |
| `created_by` | uuid | default `auth.uid()` |
| `created_at` | timestamptz | default `now()` |

- **Grants:** `select`, `insert (workspace_id, title, due_date, source, source_message_id)`,
  `update (title, due_date, status)`, `delete`
- **Policies:** all actions need `is_member(workspace_id)`

---

## 3. API contract (v1)

One Edge Function, `api`, serves every route. Paths are relative to
`https://<project>.supabase.co/functions/v1/api`. The OpenAPI spec is
generated from the zod schemas, served at `GET /v1/openapi.json`, and a copy
is committed at `supabase/functions/api/openapi.json`.

| Method | Path | Does | Milestone |
|---|---|---|---|
| GET | `/v1/me` | My profile | M3a |
| GET | `/v1/workspaces` | Workspaces I belong to | M3a |
| POST | `/v1/workspaces` | Create a workspace `{ name }` | M3a |
| GET | `/v1/workspaces/{id}` | One workspace, or 404 | M3a |
| PATCH | `/v1/workspaces/{id}` | Rename (owner only) | M3a |
| DELETE | `/v1/workspaces/{id}` | Delete (owner only) | M3a |
| POST | `/v1/workspaces/{id}/documents` | Register a file, get a signed upload URL | M3b |
| GET | `/v1/workspaces/{id}/documents` | List documents and their status | M3b |
| POST | `/v1/documents/{id}/complete` | Confirm the upload finished (`pending` → `uploaded`) | M3b |
| DELETE | `/v1/documents/{id}` | Delete a document and its file | M3b |
| POST | `/v1/documents/{id}/ingest` | Chunk and embed an uploaded file | M3c |
| GET | `/v1/workspaces/{id}/messages` | Chat history | M3d |
| POST | `/v1/workspaces/{id}/chat` | Ask the assistant (streamed) | M3d |
| GET | `/v1/workspaces/{id}/tasks` | List tasks | M3d |
| POST | `/v1/workspaces/{id}/tasks` | Create a task manually | M3d |
| PATCH | `/v1/tasks/{id}` | Update title, due date or status | M3d |
| DELETE | `/v1/tasks/{id}` | Delete a task | M3d |

**Conventions**
- JSON in camelCase (`ownerId`, `createdAt`); the API maps from snake_case columns.
- Lists are wrapped: `{ "items": [...] }`, so pagination can be added later without a breaking change.
- `POST` that creates returns **201** with the new resource; `DELETE` returns **204** with no body.
- Errors are always `{ "error": { "code": "...", "message": "..." } }` with
  400 (validation), 401 (no or bad JWT), 403, 404, 409 (conflict), 500.
- A row hidden by RLS returns **404, not 403**, so the API never confirms
  that another user's workspace exists.
- The live contract is public at `GET /v1/openapi.json`. Swagger UI is public at
  https://hammmad.github.io/ai-workspace-api/ (GitHub Pages), and locally at
  `web/api-docs.html?url=<spec url>`. It can't be served by the Edge Function itself,
  because Supabase sandboxes HTML from Edge Functions and blocks its scripts.

**Changing the contract**

Within `/v1`, only non-breaking changes are allowed. A breaking change needs
`/v2`, with `/v1` kept running until old app versions are gone.

| Non-breaking (allowed in v1) | Breaking (needs v2) |
|---|---|
| Add a new endpoint | Remove or rename an endpoint or field |
| Add an optional request field | Make an optional request field required |
| Add a response field | Change a field's type or format |
| Loosen a rule (max 80 → 120) | Tighten a rule (max 80 → 40) |
| | Add a value to a response enum (old clients may fail to parse it) |
| | Change a status code or the error format |

After every contract change: bump `info.version` (minor for additions),
refresh the committed `openapi.json`, and say what changed in the commit message.

---

## 4. Milestones

### Milestone 0: project setup ✅
- [x] Flutter project for web and Android, Flutter version pinned with FVM
- [x] Emerald design system in `lib/custom_views`
- [x] `supabase_flutter` wired up, with keys in `env.json` (gitignored)
- [x] Supabase project created (Mumbai). Auto-grants turned off with `00_lock_down_defaults.sql`.

### Milestone 1: schema, trigger, RLS 🔄
- [x] SQL lessons 1–4 (select, create table, insert/update/delete, the locks)
- [x] `01_profiles.sql`: table, grants, RLS, signup trigger, backfill
- [x] Verified: trigger, cascade, a second user can't see the first user's row, Security Advisor clean
- [x] `02_workspaces.sql`: `workspaces`, `workspace_members`, `is_member()`, owner trigger
- [x] Verify 02 with two users: create, read, rename, delete, and confirm one can't see the other's workspace
- [ ] Write a short `docs/decisions.md` entry for each security decision

### Milestone 2: Flutter auth and workspaces ⬜
- [x] Sign in and sign up screens, AuthGate
- [x] Show the profile `display_name` on the home screen
- [x] Create a workspace, list my workspaces, open one
- [x] Repository layer that maps `PostgrestException` codes (23514, 23503, 42501) to friendly errors
- [x] Prove RLS from the app: Bob's list shows none of Hammad's workspaces
- [x] Prove RLS by id: `GET /v1/workspaces/{someone else's id}` returns 404 (tested in M3a)
- [ ] Run on Android, which needs `flutter doctor --android-licenses` first

### Milestone 3a: the API layer and Bloc ✅
Each step starts with its API lesson (section 5). Claude writes the code;
you decide, predict, review and trace it.

- [x] API lessons 1–3, then the `api` Edge Function skeleton: Hono router, JSON error format, `GET /v1/health`
- [x] API lesson 4 → auth middleware: check the JWT and read the user id (Verify JWT off: our middleware is the check, so public routes and our 401 format work)
- [x] API lesson 5 → DB helper: run SQL in a transaction as the user (`set local role` + claims), with `GET /v1/me`, `GET /v1/workspaces` and `GET /v1/workspaces/{id}`
- [x] API lesson 6 → workspace and `/v1/me` endpoints with zod schemas: `POST`, `PATCH`, `DELETE /v1/workspaces` with the 404-before-403 rule
  - Decision: unknown body fields are dropped, not rejected, so older app versions keep working when a field is removed
  - Decision: idempotent `POST` (client-generated id) is deferred until the app retries requests
- [x] API lesson 7 → generate `openapi.json`, browse it in Swagger UI (public on GitHub Pages), and write the versioning rules
- [ ] Test every endpoint with two users: 401, 400, 404, owner-only rules
- [x] API lesson 8 → Flutter `ApiClient` with typed models from the contract; the repositories call it instead of the table API
- [x] Bloc: add `flutter_bloc`, provide the repositories once at the top of the app (`RepositoryProvider`), and move the home screen to a `WorkspacesCubit`
- [x] Turn off the Data API in the dashboard, then confirm the table API is gone (`/rest/v1` answers 503, no data) and the app still works

### Milestone 3b: documents and Storage ✅
- [x] Lesson: why file bytes skip the API, private buckets, signed upload URLs, Storage RLS
- [x] `03_documents.sql` plus the private Storage bucket and its policies
- [x] Document endpoints: register + signed upload URL, complete, list, delete
- [x] Flutter: upload `.txt` / `.md`, list and delete documents (`DocumentsCubit`)

### Milestone 3c: RAG ingestion ⬜
- [ ] `04_document_chunks.sql`: pgvector, HNSW index
- [ ] `POST /v1/documents/{id}/ingest`: read file → split into chunks → embed → insert chunks → mark `ready`

### Milestone 3d: chat, tool calling, tasks ⬜
- [ ] `05_messages.sql` and `06_tasks.sql`
- [ ] Task endpoints
- [ ] `POST /v1/workspaces/{id}/chat`: retrieve chunks → Claude with the `create_task` tool → insert task → stream the reply
- [ ] Claude API key stored as an Edge Function secret, never in the app

### Milestone 4: polish and portfolio ⬜
- [ ] `ChatBloc` with streamed responses (events: send, token received, task created, error)
- [ ] `TasksCubit` and bloc tests (`bloc_test`) for each cubit or bloc
- [ ] Tasks screen: list, mark done, delete
- [ ] GitHub Actions: `flutter analyze` + `flutter test`
- [ ] GitHub Actions: deploy the `api` function with the Supabase CLI. The CLI runs in CI, so nothing is installed locally.
- [ ] Contract check in CI: fail if `openapi.json` changed without a version note
- [ ] README: architecture diagram, screenshots, "what I learned"

---

## 5. Learning tracks

The goal is to understand the product end to end, well enough to design,
extend and explain it. It is not to memorise syntax.

- **SQL track:** you wrote the SQL and I reviewed it.
- **API track:** Claude writes the code. You make the decisions (status
  codes, who may do what, edge cases), predict results before running,
  review code for bugs, trace requests end to end, and explain the design
  back as you would in an interview.

### SQL track
- [x] 1. `select`, `where`, `order by`, `count`
- [x] 2. `create table`, types, constraints
- [x] 3. `insert`, `update`, `delete`, `returning`, `join`
- [x] 4. The locks: schema usage, grants, RLS policies
- [x] 5. Triggers: learned in practice through the `profiles` and `workspaces` triggers
- [x] Wrote `workspaces` + `workspace_members` with review

### API track: building endpoints for a frontend team
| # | Lesson | You practise |
|---|---|---|
| ✅ 1 | **HTTP and REST:** resources, methods, status codes, idempotency, why 404 instead of 403 | Design the endpoints for a new resource; decide status codes |
| ✅ 2 | **Reading TypeScript as a Dart developer:** a translation table, and why types vanish at runtime | Read code, don't write it |
| ✅ 3 | **Your first Edge Function:** the request lifecycle, routing, the error format, CORS, deploying from the dashboard | Deploy it, predict responses, trace a request |
| ✅ 4 | **Auth middleware:** what's inside a JWT, verifying it, 401 | Decide which routes are public; find the bug |
| ✅ 5 | **Talking to Postgres as the user:** connection, transaction, `set local role`, claims | Prove RLS holds through the API with two users |
| ✅ 6 | **Validation with zod:** request and response schemas, 400 responses, never trusting the client | Decide the rules and status codes for `PATCH` and `DELETE`; review the handlers |
| ✅ 7 | **The contract:** OpenAPI generated from zod, Swagger UI, versioning, breaking vs non-breaking changes, sharing it with a frontend team | Classify 5 changes as breaking or not |
| ✅ 8 | **Consuming the contract in Flutter:** an `ApiClient`, typed models, error mapping, then Bloc on top | Trace one tap from the UI to the database and back |

Later lessons follow the features: signed upload URLs (M3b), background
work and idempotent ingestion (M3c), streaming responses and tool calling (M3d).

## 6. Screens (MVP)

| Screen | Calls | Milestone |
|---|---|---|
| Sign in | Supabase Auth | ✅ M2 |
| Workspaces | `/v1/me`, `/v1/workspaces` | ✅ M2 (table API), moves to the API in M3a |
| Documents | `/v1/workspaces/{id}/documents`, signed upload to Storage | M3b |
| Chat | `/v1/workspaces/{id}/messages`, `/chat` | M3d / M4 |
| Tasks | `/v1/workspaces/{id}/tasks`, `/v1/tasks/{id}` | M3d / M4 |
