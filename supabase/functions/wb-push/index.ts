// Workout Buddies push sender. Called by the wb_tick pg_cron job when reminders are due.
// Auth: x-wb-secret header must match the vault secret wb_push_secret. No user can call it.
import webpush from "npm:web-push@3.6.7";

const URL_ = Deno.env.get("SUPABASE_URL")!;
const KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const SITE = "https://tampa-dads-meetup.tampadads.workers.dev";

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

const b64u = (b: ArrayBuffer) =>
  btoa(String.fromCharCode(...new Uint8Array(b))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

function same(a: string, b: string) {
  if (!a || !b || a.length !== b.length) return false;
  let x = 0;
  for (let i = 0; i < a.length; i++) x |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return x === 0;
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("no", { status: 405 });
  let cfg = await rpc("wb_push_config", {});
  if (!same(req.headers.get("x-wb-secret") ?? "", cfg?.secret ?? "")) return new Response("no", { status: 401 });

  if (!cfg.pub || !cfg.priv) {
    const kp = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
    const pub = b64u(await crypto.subtle.exportKey("raw", kp.publicKey));
    const jwk = await crypto.subtle.exportKey("jwk", kp.privateKey);
    await rpc("wb_set_vapid", { p_pub: pub, p_priv: jwk.d });
    cfg = await rpc("wb_push_config", {});
  }
  webpush.setVapidDetails(SITE, cfg.pub, cfg.priv);

  const items = await rpc("wb_take_outbox", { p_limit: 60 });
  const sent: number[] = [], ok: number[] = [], gone: number[] = [], failed: number[] = [];
  await Promise.all((items ?? []).map(async (it: any) => {
    const payload = JSON.stringify({ title: it.title, body: it.body, url: it.url, tag: `wb-${it.id}` });
    let any = false;
    await Promise.all((it.subs ?? []).map(async (s: any) => {
      try {
        await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: 3600, urgency: "normal" });
        ok.push(s.id); any = true;
      } catch (e: any) {
        if (e?.statusCode === 404 || e?.statusCode === 410) gone.push(s.id); else failed.push(s.id);
      }
    }));
    if (any || !(it.subs ?? []).length) sent.push(it.id);
  }));
  await rpc("wb_push_done", { p: { sent, ok, gone, failed } });
  return new Response(JSON.stringify({ items: (items ?? []).length, sent: sent.length, ok: ok.length, gone: gone.length, failed: failed.length }), {
    headers: { "Content-Type": "application/json" },
  });
});
