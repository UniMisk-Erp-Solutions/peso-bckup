// Lightweight health check for the Edge Functions runtime (DOC-167 / F13).
Deno.serve(() =>
  new Response(JSON.stringify({ ok: true, service: "pesowise-backup-edge" }), {
    headers: { "Content-Type": "application/json" },
  }),
);
