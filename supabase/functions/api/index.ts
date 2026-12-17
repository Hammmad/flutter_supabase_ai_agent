// api: the app's REST API (v1), one Supabase Edge Function.
//
// Deployed from the dashboard: Edge Functions → api → paste this file.
// URL: https://<project>.supabase.co/functions/v1/api/v1/...

import { Hono } from "npm:hono@4";
import { cors } from "npm:hono@4/cors";
import { createMiddleware } from "npm:hono@4/factory";
import { HTTPException } from "npm:hono@4/http-exception";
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

type Env = { Variables: { claims: Claims } };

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
  await next();
});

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
 * transaction ends, the connection goes back to the pool clean.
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

const uuidPattern =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** Reads a uuid path parameter, or answers 400. */
function uuidParam(value: string): string {
  if (!uuidPattern.test(value)) {
    throw new HTTPException(400, { message: "Invalid id" });
  }
  return value;
}

// --- App --------------------------------------------------------------------

// Supabase passes the function name as the first path segment (/api/...),
// so every route lives under /api.
const app = new Hono<Env>().basePath("/api");

// Browsers block calls from another origin unless the server allows it.
// Only Flutter web needs this; the Android app is not a browser.
app.use(
  "*",
  cors({
    origin: ["http://localhost:8085", "http://localhost:3000"],
    allowHeaders: ["authorization", "content-type", "apikey"],
    allowMethods: ["GET", "POST", "PATCH", "DELETE", "OPTIONS"],
  }),
);

// Public routes. They are registered BEFORE requireUser, so they answer
// without it. Anything registered after it needs a signed-in user.
app.get("/v1/health", (c) =>
  c.json({ status: "ok", time: new Date().toISOString() }));

app.use("/v1/*", requireUser);

// My profile. RLS would hide other profiles anyway; the filter states intent.
app.get("/v1/me", async (c) => {
  const claims = c.get("claims");
  const [profile] = await asUser(claims, (tx) => tx`
    select id, display_name, created_at
    from public.profiles
    where id = ${claims.sub}`);
  if (!profile) throw new HTTPException(404, { message: "Profile not found" });
  return c.json({ ...profile, email: claims.email ?? null });
});

// Workspaces I can see. No user filter: the select policy does it.
app.get("/v1/workspaces", async (c) => {
  const items = await asUser(c.get("claims"), (tx) => tx`
    select id, name, owner_id, created_at,
           case when owner_id = auth.uid() then 'owner' else 'member' end as role
    from public.workspaces
    order by created_at`);
  return c.json({ items });
});

// One workspace. If RLS hides it, the query finds nothing and we answer 404,
// so the API never confirms that someone else's workspace exists.
app.get("/v1/workspaces/:id", async (c) => {
  const id = uuidParam(c.req.param("id"));
  const [workspace] = await asUser(c.get("claims"), (tx) => tx`
    select id, name, owner_id, created_at,
           case when owner_id = auth.uid() then 'owner' else 'member' end as role
    from public.workspaces
    where id = ${id}`);
  if (!workspace) throw new HTTPException(404, { message: "Workspace not found" });
  return c.json(workspace);
});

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
