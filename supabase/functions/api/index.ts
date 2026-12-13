// api: the app's REST API (v1), one Supabase Edge Function.
//
// Deployed from the dashboard: Edge Functions → api → paste this file.
// URL: https://<project>.supabase.co/functions/v1/api/v1/...

import { Hono } from "npm:hono@4";
import { cors } from "npm:hono@4/cors";
import { HTTPException } from "npm:hono@4/http-exception";

// Supabase passes the function name as the first path segment (/api/...),
// so every route lives under /api.
const app = new Hono().basePath("/api");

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

// Public: lets anyone check that the API is up.
app.get("/v1/health", (c) =>
  c.json({ status: "ok", time: new Date().toISOString() }));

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
