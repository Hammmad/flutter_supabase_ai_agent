// api: the app's REST API (v1), one Supabase Edge Function.
//
// Deployed from the dashboard: Edge Functions → api → paste this file.
// URL: https://<project>.supabase.co/functions/v1/api/v1/...

import { Hono } from "npm:hono@4";
import { cors } from "npm:hono@4/cors";
import { createMiddleware } from "npm:hono@4/factory";
import { HTTPException } from "npm:hono@4/http-exception";
import { createClient } from "npm:@supabase/supabase-js@2";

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

// Who am I? For now straight from the token; Lesson 5 reads the profile row.
app.get("/v1/me", (c) => {
  const claims = c.get("claims");
  return c.json({ id: claims.sub, email: claims.email ?? null });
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
