-- 03_documents.sql
-- Uploaded notes: a row per file in public.documents, and the file itself in
-- a private Storage bucket at {workspace_id}/{document_id}.{ext}.
--
-- Upload flow (no file bytes go through our API):
--   1. POST /v1/workspaces/{id}/documents  → row with status 'pending'
--                                            + a signed upload URL
--   2. The app uploads the file straight to Storage with that URL
--   3. POST /v1/documents/{id}/complete    → API checks the file → 'uploaded'
--   4. (M3c) ingest                        → 'processing' → 'ready' / 'failed'

-- 1. Table ------------------------------------------------------------------
create table public.documents (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces (id) on delete cascade,
  uploaded_by  uuid default auth.uid() references auth.users (id) on delete set null,
  title        text not null check (char_length(title) between 1 and 200),
  storage_path text not null unique,
  mime_type    text not null check (mime_type in ('text/plain', 'text/markdown')),
  size_bytes   int  not null check (size_bytes between 1 and 1048576), -- 1 MB
  status       text not null default 'pending'
               check (status in ('pending', 'uploaded', 'processing', 'ready', 'failed')),
  created_at   timestamptz not null default now(),

  -- The file must live in this document's own workspace folder, named after
  -- the document id. A buggy or malicious request can't point a document at
  -- another workspace's file.
  check (storage_path like workspace_id::text || '/' || id::text || '.%')
);

create index documents_workspace_id_idx on public.documents (workspace_id);

-- 2. Table access (lock 1) ----------------------------------------------------
-- The API picks the id itself (it needs it for the storage path), so id is
-- insertable. uploaded_by and status keep their defaults on insert.
grant select, delete on public.documents to authenticated;
grant insert (id, workspace_id, title, storage_path, mime_type, size_bytes)
  on public.documents to authenticated;
grant update (status) on public.documents to authenticated;

-- 3. Row-level security (lock 2) ----------------------------------------------
alter table public.documents enable row level security;

create policy "Members can read documents"
  on public.documents for select
  to authenticated
  using (private.is_member(workspace_id));

create policy "Members can add documents"
  on public.documents for insert
  to authenticated
  with check (private.is_member(workspace_id));

create policy "Members can update document status"
  on public.documents for update
  to authenticated
  using (private.is_member(workspace_id))
  with check (private.is_member(workspace_id));

create policy "Members can delete documents"
  on public.documents for delete
  to authenticated
  using (private.is_member(workspace_id));

-- 4. Private bucket -----------------------------------------------------------
-- public = false: no file is downloadable without a permission check.
-- Storage itself also enforces the size and type limits.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('documents', 'documents', false, 1048576, array['text/plain', 'text/markdown']);

-- 5. Storage RLS: who may touch which files -----------------------------------
-- Files are named {workspace_id}/{document_id}.{ext}, so the first folder of
-- the path says which workspace a file belongs to.
create policy "Members can read workspace files"
  on storage.objects for select
  to authenticated
  using (
    bucket_id = 'documents'
    and private.is_member(((storage.foldername(name))[1])::uuid)
  );

create policy "Members can upload workspace files"
  on storage.objects for insert
  to authenticated
  with check (
    bucket_id = 'documents'
    and private.is_member(((storage.foldername(name))[1])::uuid)
  );

create policy "Members can delete workspace files"
  on storage.objects for delete
  to authenticated
  using (
    bucket_id = 'documents'
    and private.is_member(((storage.foldername(name))[1])::uuid)
  );
