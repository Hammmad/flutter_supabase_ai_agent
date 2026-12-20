// api: the app's REST API (v1), one Supabase Edge Function.
//
// Deployed from the dashboard: Edge Functions → api → paste this file.
// URL: https://<project>.supabase.co/functions/v1/api/v1/...
//
// Every route is declared with zod schemas. The same schemas validate the
// requests at runtime and (Lesson 7) generate the OpenAPI contract.

import { Hono } from "npm:hono@4";
import { cors } from "npm:hono@4/cors";
import { createMiddleware } from "npm:hono@4/factory";
import { HTTPException } from "npm:hono@4/http-exception";
import { createRoute, OpenAPIHono, z } from "npm:@hono/zod-openapi@1";
import { createClient } from "npm:@supabase/supabase-js@2";
import postgres from "npm:postgres@3";

// --- Auth -------------------------------------------------------------------

/** The verified contents of the caller's JWT. */
type Claims = {
  sub: string; // the user id, what auth.uid() returns in SQL
  role: string; // "authenticated" for a signed-in user
  email?: string;
  [key: string]: unknown;
};

type Env = { Variables: { claims: Claims; token: string } };

// Supabase provides these to every Edge Function. The publishable key is
// enough here: we only use the client to verify tokens, never to read data.
const publishableKey =
  JSON.parse(Deno.env.get("SUPABASE_PUBLISHABLE_KEYS") ?? "{}").default ??
    Deno.env.get("SUPABASE_ANON_KEY");
const authClient = createClient(Deno.env.get("SUPABASE_URL")!, publishableKey, {
  auth: { persistSession: false, autoRefreshToken: false },
});

/** Rejects the request with 401 unless it carries a valid user JWT. */
const requireUser = createMiddleware<Env>(async (c, next) => {
  const token = c.req.header("authorization")?.match(/^Bearer (.+)$/i)?.[1];
  if (!token) throw new HTTPException(401, { message: "Sign in required" });

  // Checks the signature and expiry against the project's signing keys.
  const { data, error } = await authClient.auth.getClaims(token);
  const claims = data?.claims as Claims | undefined;

  // A valid signature is not enough: the legacy anon key is also a signed
  // JWT, but with role "anon" and no user id.
  if (error || !claims || claims.role !== "authenticated" || !claims.sub) {
    throw new HTTPException(401, { message: "Invalid or expired session" });
  }

  c.set("claims", claims);
  c.set("token", token);
  await next();
});

/**
 * The `documents` bucket, called AS THE USER (their JWT), so Storage checks
 * the storage.objects policies from 03_documents.sql on every call.
 */
function documentsBucket(token: string) {
  return createClient(Deno.env.get("SUPABASE_URL")!, publishableKey, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: `Bearer ${token}` } },
  }).storage.from("documents");
}

// --- Database ---------------------------------------------------------------

// A direct Postgres connection. It logs in as the admin role, so every query
// MUST go through asUser() below, never through `sql` directly.
const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, {
  prepare: false, // required by Supabase's connection pooler
  max: 3, // connections per function instance
  transform: postgres.camel, // owner_id → ownerId in results
});

/**
 * Runs [work] in a transaction as the signed-in user, the same way the
 * built-in table API does: switch to the `authenticated` role and hand
 * Postgres the JWT claims. auth.uid(), grants and RLS then apply as usual.
 *
 * The `true` in set_config means "for this transaction only". When the
 * transaction ends, the connection goes back to the pool clean. Throwing
 * inside [work] rolls the whole transaction back.
 */
function asUser<T>(
  claims: Claims,
  work: (tx: postgres.TransactionSql) => Promise<T>,
): Promise<T> {
  return sql.begin(async (tx) => {
    await tx`
      select set_config('role', 'authenticated', true),
             set_config('request.jwt.claims', ${JSON.stringify(claims)}, true)`;
    return work(tx);
  }) as Promise<T>;
}

// --- Schemas (the contract) -------------------------------------------------

const ErrorSchema = z
  .object({ error: z.object({ code: z.string(), message: z.string() }) })
  .openapi("Error");

const MeSchema = z
  .object({
    id: z.uuid(),
    displayName: z.string(),
    email: z.string().nullable(),
    createdAt: z.iso.datetime(),
  })
  .openapi("Me");

const WorkspaceSchema = z
  .object({
    id: z.uuid(),
    name: z.string(),
    ownerId: z.uuid(),
    role: z.enum(["owner", "member"]),
    createdAt: z.iso.datetime(),
  })
  .openapi("Workspace");

// Same rule as the database check on workspaces.name: 1–80 characters.
// trim() first, so a name of only spaces is rejected.
const WorkspaceInputSchema = z
  .object({ name: z.string().trim().min(1).max(80).openapi({ example: "Thesis notes" }) })
  .openapi("WorkspaceInput");

const mimeTypes = ["text/plain", "text/markdown"] as const;
const extensionFor = { "text/plain": "txt", "text/markdown": "md" } as const;

const DocumentSchema = z
  .object({
    id: z.uuid(),
    workspaceId: z.uuid(),
    title: z.string(),
    mimeType: z.enum(mimeTypes),
    sizeBytes: z.int(),
    status: z.enum(["pending", "uploaded", "processing", "ready", "failed"]),
    uploadedBy: z.uuid().nullable(),
    createdAt: z.iso.datetime(),
  })
  .openapi("Document");

// Same limits as the documents table and the bucket: 1–200 chars, 1 MB.
const DocumentInputSchema = z
  .object({
    title: z.string().trim().min(1).max(200).openapi({ example: "Meeting notes" }),
    mimeType: z.enum(mimeTypes),
    sizeBytes: z.int().min(1).max(1048576),
  })
  .openapi("DocumentInput");

const CreatedDocumentSchema = z
  .object({
    document: DocumentSchema,
    upload: z.object({
      path: z.string(),
      token: z.string().openapi({ description: "Single-use token for Storage's signed upload" }),
    }),
  })
  .openapi("CreatedDocument");

const IdParams = z.object({
  id: z.uuid().openapi({ param: { name: "id", in: "path" } }),
});

// Small helpers to keep route declarations short.
const json = <T extends z.ZodType>(schema: T, description: string) => ({
  content: { "application/json": { schema } },
  description,
});
const jsonBody = <T extends z.ZodType>(schema: T) => ({
  body: { content: { "application/json": { schema } }, required: true },
});
const error = (description: string) => json(ErrorSchema, description);
const bearer = [{ Bearer: [] }];

// --- Rows → API objects -----------------------------------------------------

type WorkspaceRow = {
  id: string;
  name: string;
  ownerId: string;
  role: "owner" | "member";
  createdAt: Date;
};

const toWorkspace = (row: WorkspaceRow) => ({
  ...row,
  createdAt: row.createdAt.toISOString(),
});

type DocumentRow = {
  id: string;
  workspaceId: string;
  title: string;
  mimeType: (typeof mimeTypes)[number];
  sizeBytes: number;
  status: "pending" | "uploaded" | "processing" | "ready" | "failed";
  uploadedBy: string | null;
  createdAt: Date;
  storagePath: string;
};

// storagePath stays internal: clients never need to know the file layout.
const toDocument = ({ storagePath: _, ...row }: DocumentRow) => ({
  ...row,
  createdAt: row.createdAt.toISOString(),
});

// --- Routes: public ---------------------------------------------------------

// Validation failures use our error format, not zod's default.
const v1 = new OpenAPIHono<Env>({
  defaultHook: (result, c) => {
    if (!result.success) {
      const issue = result.error.issues[0];
      const field = issue?.path.join(".") || "request";
      return c.json(
        { error: { code: "bad_request", message: `${field}: ${issue?.message}` } },
        400,
      );
    }
  },
});

v1.openAPIRegistry.registerComponent("securitySchemes", "Bearer", {
  type: "http",
  scheme: "bearer",
  bearerFormat: "JWT",
});

v1.openapi(
  createRoute({
    method: "get",
    path: "/health",
    tags: ["System"],
    summary: "Check that the API is up",
    responses: {
      200: json(z.object({ status: z.literal("ok"), time: z.iso.datetime() }), "Up"),
    },
  }),
  (c) => c.json({ status: "ok" as const, time: new Date().toISOString() }, 200),
);

// The contract, generated from the route declarations in this file.
// A copy is committed at supabase/functions/api/openapi.json.
v1.doc31("/openapi.json", {
  openapi: "3.1.0",
  info: {
    title: "AI Workspace API",
    version: "1.1.0", // 1.1.0: document endpoints added (non-breaking)
    description:
      "REST API for the AI Workspace app. Send `Authorization: Bearer <Supabase access token>`. " +
      "Errors are always `{ error: { code, message } }`. A resource you may not see returns 404, never 403.",
  },
  servers: [{ url: `${Deno.env.get("SUPABASE_URL")}/functions/v1/api/v1` }],
});

// Interactive docs are NOT served from here: Supabase serves HTML from Edge
// Functions in a sandbox with scripts blocked. Swagger UI is hosted on
// GitHub Pages (https://hammmad.github.io/ai-workspace-api/), and locally
// at web/api-docs.html.

// Everything registered after this line needs a signed-in user.
v1.use("*", requireUser);

// --- Routes: me -------------------------------------------------------------

v1.openapi(
  createRoute({
    method: "get",
    path: "/me",
    tags: ["Me"],
    summary: "My profile",
    security: bearer,
    responses: {
      200: json(MeSchema, "My profile"),
      401: error("Missing or invalid session"),
      404: error("Profile not found"),
    },
  }),
  async (c) => {
    const claims = c.get("claims");
    const [profile] = await asUser(claims, (tx) =>
      tx<{ id: string; displayName: string; createdAt: Date }[]>`
        select id, display_name, created_at
        from public.profiles
        where id = ${claims.sub}`);
    if (!profile) throw new HTTPException(404, { message: "Profile not found" });
    return c.json({
      ...profile,
      email: claims.email ?? null,
      createdAt: profile.createdAt.toISOString(),
    }, 200);
  },
);

// --- Routes: workspaces -----------------------------------------------------

// List. No user filter: the select policy returns only my workspaces.
v1.openapi(
  createRoute({
    method: "get",
    path: "/workspaces",
    tags: ["Workspaces"],
    summary: "Workspaces I belong to",
    security: bearer,
    responses: {
      200: json(z.object({ items: z.array(WorkspaceSchema) }), "My workspaces"),
      401: error("Missing or invalid session"),
    },
  }),
  async (c) => {
    const rows = await asUser(c.get("claims"), (tx) => tx<WorkspaceRow[]>`
      select id, name, owner_id, created_at,
             case when owner_id = auth.uid() then 'owner' else 'member' end as role
      from public.workspaces
      order by created_at`);
    return c.json({ items: rows.map(toWorkspace) }, 200);
  },
);

// Create. Only the name is sent: owner_id defaults to auth.uid() and the
// trigger adds the owner membership.
v1.openapi(
  createRoute({
    method: "post",
    path: "/workspaces",
    tags: ["Workspaces"],
    summary: "Create a workspace",
    security: bearer,
    request: jsonBody(WorkspaceInputSchema),
    responses: {
      201: json(WorkspaceSchema, "Created"),
      400: error("Invalid name"),
      401: error("Missing or invalid session"),
    },
  }),
  async (c) => {
    const { name } = c.req.valid("json");
    const [row] = await asUser(c.get("claims"), (tx) => tx<WorkspaceRow[]>`
      insert into public.workspaces (name)
      values (${name})
      returning id, name, owner_id, created_at, 'owner' as role`);
    return c.json(toWorkspace(row), 201);
  },
);

// One workspace. Hidden by RLS → 0 rows → 404.
v1.openapi(
  createRoute({
    method: "get",
    path: "/workspaces/{id}",
    tags: ["Workspaces"],
    summary: "One workspace",
    security: bearer,
    request: { params: IdParams },
    responses: {
      200: json(WorkspaceSchema, "The workspace"),
      400: error("Invalid id"),
      401: error("Missing or invalid session"),
      404: error("Not found, or not visible to you"),
    },
  }),
  async (c) => {
    const { id } = c.req.valid("param");
    const [row] = await asUser(c.get("claims"), (tx) => tx<WorkspaceRow[]>`
      select id, name, owner_id, created_at,
             case when owner_id = auth.uid() then 'owner' else 'member' end as role
      from public.workspaces
      where id = ${id}`);
    if (!row) throw new HTTPException(404, { message: "Workspace not found" });
    return c.json(toWorkspace(row), 200);
  },
);

/**
 * The 404-before-403 rule from Lesson 1, used by rename and delete:
 * first "can you see it?" (else 404, so its existence stays secret),
 * then "are you the owner?" (else 403).
 */
async function requireOwner(tx: postgres.TransactionSql, id: string, claims: Claims) {
  const [current] = await tx<{ ownerId: string }[]>`
    select owner_id from public.workspaces where id = ${id}`;
  if (!current) throw new HTTPException(404, { message: "Workspace not found" });
  if (current.ownerId !== claims.sub) {
    throw new HTTPException(403, { message: "Only the owner can do this" });
  }
}

// Rename (owner only).
v1.openapi(
  createRoute({
    method: "patch",
    path: "/workspaces/{id}",
    tags: ["Workspaces"],
    summary: "Rename a workspace (owner only)",
    security: bearer,
    request: { params: IdParams, ...jsonBody(WorkspaceInputSchema) },
    responses: {
      200: json(WorkspaceSchema, "Renamed"),
      400: error("Invalid id or name"),
      401: error("Missing or invalid session"),
      403: error("Visible to you, but you are not the owner"),
      404: error("Not found, or not visible to you"),
    },
  }),
  async (c) => {
    const { id } = c.req.valid("param");
    const { name } = c.req.valid("json");
    const claims = c.get("claims");
    const row = await asUser(claims, async (tx) => {
      await requireOwner(tx, id, claims);
      const [updated] = await tx<WorkspaceRow[]>`
        update public.workspaces set name = ${name}
        where id = ${id}
        returning id, name, owner_id, created_at, 'owner' as role`;
      return updated;
    });
    return c.json(toWorkspace(row), 200);
  },
);

// Delete (owner only). Members and documents go with it (on delete cascade).
v1.openapi(
  createRoute({
    method: "delete",
    path: "/workspaces/{id}",
    tags: ["Workspaces"],
    summary: "Delete a workspace (owner only)",
    security: bearer,
    request: { params: IdParams },
    responses: {
      204: { description: "Deleted" },
      400: error("Invalid id"),
      401: error("Missing or invalid session"),
      403: error("Visible to you, but you are not the owner"),
      404: error("Not found, or not visible to you"),
    },
  }),
  async (c) => {
    const { id } = c.req.valid("param");
    const claims = c.get("claims");
    await asUser(claims, async (tx) => {
      await requireOwner(tx, id, claims);
      await tx`delete from public.workspaces where id = ${id}`;
      // The cascade removes the document rows, but not the files: Storage
      // is a separate service. Remove the workspace's folder too.
      const bucket = documentsBucket(c.get("token"));
      const { data: files, error: listError } = await bucket.list(id, { limit: 1000 });
      if (listError) throw listError;
      if (files.length > 0) {
        const { error } = await bucket.remove(files.map((f) => `${id}/${f.name}`));
        if (error) throw error;
      }
    });
    return c.body(null, 204);
  },
);

// --- Routes: documents ------------------------------------------------------
//
// Upload flow: the file bytes never pass through this API.
//   1. POST /workspaces/{id}/documents   → row 'pending' + signed upload token
//   2. The app uploads straight to Storage with the token
//   3. POST /documents/{id}/complete     → file checked → 'uploaded'

/** 404 unless the workspace is visible to the caller. */
async function requireVisibleWorkspace(tx: postgres.TransactionSql, id: string) {
  const [workspace] = await tx`select 1 from public.workspaces where id = ${id}`;
  if (!workspace) throw new HTTPException(404, { message: "Workspace not found" });
}

v1.openapi(
  createRoute({
    method: "post",
    path: "/workspaces/{id}/documents",
    tags: ["Documents"],
    summary: "Register a file and get a signed upload token",
    security: bearer,
    request: { params: IdParams, ...jsonBody(DocumentInputSchema) },
    responses: {
      201: json(CreatedDocumentSchema, "Registered; upload the file with the token"),
      400: error("Invalid title, type or size"),
      401: error("Missing or invalid session"),
      404: error("Workspace not found, or not visible to you"),
    },
  }),
  async (c) => {
    const { id: workspaceId } = c.req.valid("param");
    const input = c.req.valid("json");
    const documentId = crypto.randomUUID();
    const path = `${workspaceId}/${documentId}.${extensionFor[input.mimeType]}`;

    // One transaction: if Storage refuses to sign, the row is rolled back.
    const result = await asUser(c.get("claims"), async (tx) => {
      await requireVisibleWorkspace(tx, workspaceId);
      const [row] = await tx<DocumentRow[]>`
        insert into public.documents (id, workspace_id, title, storage_path, mime_type, size_bytes)
        values (${documentId}, ${workspaceId}, ${input.title}, ${path}, ${input.mimeType}, ${input.sizeBytes})
        returning id, workspace_id, title, mime_type, size_bytes, status, uploaded_by, created_at, storage_path`;
      const { data, error } = await documentsBucket(c.get("token")).createSignedUploadUrl(path);
      if (error) throw error;
      return { row, token: data.token };
    });

    return c.json(
      { document: toDocument(result.row), upload: { path, token: result.token } },
      201,
    );
  },
);

v1.openapi(
  createRoute({
    method: "get",
    path: "/workspaces/{id}/documents",
    tags: ["Documents"],
    summary: "Documents in a workspace, newest first",
    security: bearer,
    request: { params: IdParams },
    responses: {
      200: json(z.object({ items: z.array(DocumentSchema) }), "The documents"),
      400: error("Invalid id"),
      401: error("Missing or invalid session"),
      404: error("Workspace not found, or not visible to you"),
    },
  }),
  async (c) => {
    const { id } = c.req.valid("param");
    const rows = await asUser(c.get("claims"), async (tx) => {
      await requireVisibleWorkspace(tx, id);
      return tx<DocumentRow[]>`
        select id, workspace_id, title, mime_type, size_bytes, status, uploaded_by, created_at, storage_path
        from public.documents
        where workspace_id = ${id}
        order by created_at desc`;
    });
    return c.json({ items: rows.map(toDocument) }, 200);
  },
);

v1.openapi(
  createRoute({
    method: "post",
    path: "/documents/{id}/complete",
    tags: ["Documents"],
    summary: "Confirm the upload finished",
    description: "Checks that the file is in Storage with the registered size. Safe to repeat.",
    security: bearer,
    request: { params: IdParams },
    responses: {
      200: json(DocumentSchema, "Confirmed (status 'uploaded' or later)"),
      400: error("Invalid id"),
      401: error("Missing or invalid session"),
      404: error("Document not found, or not visible to you"),
      409: error("The file is missing or doesn't match the registered size"),
    },
  }),
  async (c) => {
    const { id } = c.req.valid("param");
    const row = await asUser(c.get("claims"), async (tx) => {
      const [doc] = await tx<DocumentRow[]>`
        select id, workspace_id, title, mime_type, size_bytes, status, uploaded_by, created_at, storage_path
        from public.documents where id = ${id}`;
      if (!doc) throw new HTTPException(404, { message: "Document not found" });
      if (doc.status !== "pending") return doc; // already confirmed: idempotent

      const [folder, fileName] = doc.storagePath.split("/");
      const { data, error } = await documentsBucket(c.get("token")).list(folder, {
        search: fileName,
      });
      if (error) throw error;
      const file = data.find((f) => f.name === fileName);
      if (!file) {
        throw new HTTPException(409, { message: "The file has not been uploaded yet" });
      }
      if (file.metadata?.size !== doc.sizeBytes) {
        throw new HTTPException(409, { message: "The uploaded file doesn't match the registered size" });
      }

      const [updated] = await tx<DocumentRow[]>`
        update public.documents set status = 'uploaded' where id = ${id}
        returning id, workspace_id, title, mime_type, size_bytes, status, uploaded_by, created_at, storage_path`;
      return updated;
    });
    return c.json(toDocument(row), 200);
  },
);

v1.openapi(
  createRoute({
    method: "delete",
    path: "/documents/{id}",
    tags: ["Documents"],
    summary: "Delete a document and its file",
    security: bearer,
    request: { params: IdParams },
    responses: {
      204: { description: "Deleted" },
      400: error("Invalid id"),
      401: error("Missing or invalid session"),
      404: error("Document not found, or not visible to you"),
    },
  }),
  async (c) => {
    const { id } = c.req.valid("param");
    await asUser(c.get("claims"), async (tx) => {
      const [doc] = await tx<{ storagePath: string }[]>`
        select storage_path from public.documents where id = ${id}`;
      if (!doc) throw new HTTPException(404, { message: "Document not found" });
      // Delete the row, then the file, then commit. If Storage fails, the
      // transaction rolls back and the row comes back: nothing half-deleted.
      await tx`delete from public.documents where id = ${id}`;
      const { error } = await documentsBucket(c.get("token")).remove([doc.storagePath]);
      if (error) throw error;
    });
    return c.body(null, 204);
  },
);

// --- App --------------------------------------------------------------------

// Supabase passes the function name as the first path segment (/api/...).
const app = new Hono<Env>().basePath("/api");

// Browsers block calls from another origin unless the server allows it.
// Only Flutter web needs this; the Android app is not a browser.
app.use(
  "*",
  cors({
    origin: [
      "http://localhost:8085",
      "http://localhost:3000",
      "https://hammmad.github.io", // public Swagger UI
    ],
    allowHeaders: ["authorization", "content-type", "apikey"],
    allowMethods: ["GET", "POST", "PATCH", "DELETE", "OPTIONS"],
  }),
);

app.route("/v1", v1);

// --- Errors -----------------------------------------------------------------

// One error format for every failure: { error: { code, message } }.
app.notFound((c) =>
  c.json({ error: { code: "not_found", message: "Route not found" } }, 404));

app.onError((err, c) => {
  if (err instanceof HTTPException) {
    return c.json(
      { error: { code: codeFor(err.status), message: err.message } },
      err.status,
    );
  }
  // A database rule caught something the schemas let through.
  const pgCode = (err as { code?: string }).code;
  if (pgCode === "23514") {
    return c.json({ error: { code: "bad_request", message: "Value not allowed" } }, 400);
  }
  if (pgCode === "42501") {
    // A grant or RLS policy refused the write.
    return c.json({ error: { code: "forbidden", message: "Not allowed" } }, 403);
  }
  if (pgCode === "23505") {
    return c.json({ error: { code: "conflict", message: "Already exists" } }, 409);
  }
  // Unexpected: log the details for us, show nothing internal to the client.
  console.error(err);
  return c.json(
    { error: { code: "internal", message: "Something went wrong" } },
    500,
  );
});

function codeFor(status: number): string {
  switch (status) {
    case 400: return "bad_request";
    case 401: return "unauthorized";
    case 403: return "forbidden";
    case 404: return "not_found";
    case 409: return "conflict";
    default: return "error";
  }
}

Deno.serve(app.fetch);
