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

Supabase is the whole backend. The Flutter app never calls the AI directly.

```mermaid
flowchart LR
  app["Flutter app<br/>web + Android"] -->|"user JWT"| auth["Supabase Auth"]
  app -->|"queries (RLS)"| db[("Postgres<br/>RLS + pgvector")]
  app -->|"upload / download"| storage["Storage<br/>private bucket"]
  app -->|"chat request"| fn["Edge Function<br/>agent loop"]
  fn -->|"as the user"| db
  fn --> claude["Claude API<br/>answers + tool calls"]
```

### The chat request, step by step

1. Flutter sends the question to the Edge Function, with the user's JWT.
2. The function finds the closest `document_chunks` in the workspace. This
   is the RAG step, and RLS limits it to workspaces the user belongs to.
3. It sends Claude the question, those chunks, and a `create_task` tool.
4. If Claude calls the tool, the function inserts into `tasks` **as the
   user**, so RLS still applies.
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

#### ⬜ `documents` (`03_documents.sql`)

| Column | Type | Rules |
|---|---|---|
| `id` | uuid | PK, default `gen_random_uuid()` |
| `workspace_id` | uuid | not null, → `workspaces` on delete cascade |
| `uploaded_by` | uuid | default `auth.uid()`, → `auth.users` on delete set null |
| `title` | text | not null, 1–200 chars |
| `storage_path` | text | not null, unique: `{workspace_id}/{id}.{ext}` |
| `mime_type` | text | `'text/plain'` or `'text/markdown'` |
| `size_bytes` | int | > 0 and ≤ 1 MB |
| `status` | text | `uploaded` → `processing` → `ready` / `failed` |
| `created_at` | timestamptz | default `now()` |

- **Grants:** `select`, `insert (workspace_id, title, storage_path, mime_type, size_bytes)`, `delete`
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

## 3. Milestones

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
- [ ] Prove RLS by id: opening another user's workspace by URL shows "not found" (needs routing, M4)
- [ ] Run on Android, which needs `flutter doctor --android-licenses` first

### Milestone 3: documents, RAG and the AI agent ⬜
- [ ] `03_documents.sql` plus the private Storage bucket and its policies
- [ ] Upload `.txt` / `.md` from Flutter, then list and delete documents
- [ ] `04_document_chunks.sql`: pgvector, `match_chunks()`
- [ ] Edge Function `ingest`: read file → split into chunks → embed → insert chunks → mark `ready`
- [ ] `05_messages.sql` and `06_tasks.sql`
- [ ] Edge Function `chat`: retrieve chunks → Claude with the `create_task` tool → insert task → reply
- [ ] Claude API key stored as an Edge Function secret, never in the app

### Milestone 4: polish and portfolio ⬜
- [ ] Bloc state management for Documents, Chat and Tasks
- [ ] Streamed chat responses
- [ ] Tasks screen: list, mark done, delete
- [ ] GitHub Actions: `flutter analyze` + `flutter test`
- [ ] README: architecture diagram, screenshots, "what I learned"

---

## 4. Screens (MVP)

| Screen | Reads | Writes | Milestone |
|---|---|---|---|
| Sign in | — | Auth | ✅ M2 |
| Documents | `documents` | Storage + `documents` | M3 |
| Chat | `messages` | Edge Function `chat` | M3 / M4 |
| Tasks | `tasks` | `tasks` (status) | M4 |
