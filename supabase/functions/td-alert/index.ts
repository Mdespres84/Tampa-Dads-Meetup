// Site email alerts (new members, Mentor Dads requests/applications/reports).
// Woken by td_alert_tick (pg_cron, every 5 minutes) only when an alert is waiting.
// Auth: x-td-secret header must match the vault secret td_alert_secret. No user can call it.
// Sends through Resend's free tier. RESEND_API_KEY is an Edge Function secret the owner sets himself.
// Without a verified domain, Resend only delivers from onboarding@resend.dev to the Resend account's own
// email. So td_settings.alert_to should be that same email.

const URL_ = Deno.env.get("SUPABASE_URL")!;
const KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const RESEND = Deno.env.get("RESEND_API_KEY") ?? "";
const FROM = Deno.env.get("TD_ALERT_FROM") ?? "Tampa Dads Meetup <onboarding@resend.dev>";

async function rpc(fn: string, body: unknown) {
  const r = await fetch(`${URL_}/rest/v1/rpc/${fn}`, {
    method: "POST",
    headers: { apikey: KEY, Authorization: `Bearer ${KEY}`, "Content-Type": "application/json" },
    body: JSON.stringify(body ?? {}),
  });
  if (!r.ok) throw new Error(`${fn} ${r.status}`);
  const t = await r.text();
  return t ? JSON.parse(t) : null;
}

function same(a: string, b: string) {
  if (!a || !b || a.length !== b.length) return false;
  let x = 0;
  for (let i = 0; i < a.length; i++) x |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return x === 0;
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("no", { status: 405 });
  const cfg = await rpc("td_alert_config", {});
  if (!same(req.headers.get("x-td-secret") ?? "", cfg?.secret ?? "")) return new Response("no", { status: 401 });
  if (!RESEND) return new Response("no key", { status: 503 });

  const job = await rpc("td_alert_take", { p_n: 10 });
  const to: string[] = job?.to ?? [];
  const sent: number[] = [];
  if (!to.length) return Response.json({ sent: 0, reason: "no recipient" });

  for (const a of job.alerts ?? []) {
    const r = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { Authorization: `Bearer ${RESEND}`, "Content-Type": "application/json" },
      body: JSON.stringify({ from: FROM, to, subject: a.subject, text: a.body }),
    });
    if (r.ok) sent.push(a.id);
  }
  if (sent.length) await rpc("td_alert_done", { p_ids: sent });
  return Response.json({ sent: sent.length });
});
