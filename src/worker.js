// Serves the static site. For shared meetup links (/e/<id>) it fills in the
// link-preview tags (Facebook, iMessage, etc.) with that meetup's details.
const SB = "https://kurlodkqnhvldqtnrjmw.supabase.co/rest/v1";
const KEY = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Imt1cmxvZGtxbmh2bGRxdG5yam13Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTY2NTQwNjksImV4cCI6MjExMjIzMDA2OX0.ZGhZJfR50p2gYZzLM_1Zcjo0nQ0Y0kj-LQVNXkImd5I";
// Security headers. Keep identical to public/_headers (that file covers every
// page served straight from assets; these cover responses made here).
const SEC = {
  "Strict-Transport-Security": "max-age=31536000; includeSubDomains",
  "X-Content-Type-Options": "nosniff",
  "Referrer-Policy": "strict-origin-when-cross-origin",
  "X-Frame-Options": "DENY",
  "Cross-Origin-Opener-Policy": "same-origin",
  "Permissions-Policy": "accelerometer=(), camera=(), geolocation=(), gyroscope=(), magnetometer=(), microphone=(), payment=(), usb=(), browsing-topics=(), clipboard-write=(self), web-share=(self)",
  "Content-Security-Policy": "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline' https://fonts.googleapis.com; font-src 'self' https://fonts.gstatic.com; img-src 'self' data: https://images.unsplash.com https://cdn.fourthwall.com; connect-src 'self' https://kurlodkqnhvldqtnrjmw.supabase.co wss://kurlodkqnhvldqtnrjmw.supabase.co; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'; upgrade-insecure-requests",
};
const secure = (res) => {
  const r = new Response(res.body, res);
  for (const [k, v] of Object.entries(SEC)) r.headers.set(k, v);
  return r;
};
const PHOTO = {
  poker: "1674645164141-00b6ef3047b2", fishing: "1541742425281-c1d3fc8aff96",
  kayaking: "1706724728271-a81750af4b8f", climbing: "1689775884478-9ed19b79d659",
  biking: "1627044185459-09e6dbc39444", gaming: "1493711662062-fa541adb3fc8",
  drinks: "1637248990333-e66e027538f4", cookout: "1534177616072-ef7dc120449d",
  camping: "1631635589499-afd87d52bf64", sports: "1563299796-b729d0af54a5", cars: "1588287960086-c4a332155b15", workout: "1693214099503-258f697f2b48",
  other: "1545427635-67b6df49ef47",
};
const img = (k) => `https://images.unsplash.com/photo-${Object.hasOwn(PHOTO, k) ? PHOTO[k] : PHOTO.other}?auto=format&fit=crop&w=1200&h=630&q=75`;

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const page = await env.ASSETS.fetch(new Request(new URL("/", url), request));
    const m = url.pathname.match(/^\/e\/([0-9a-f-]{36})\/?$/i);
    if (!m) return secure(page);

    let ev = null;
    try {
      const r = await fetch(`${SB}/events?id=eq.${m[1]}&select=title,kind,date,time,place`, {
        headers: { apikey: KEY, Authorization: "Bearer " + KEY },
        cf: { cacheTtl: 60 },
      });
      if (r.ok) ev = (await r.json())[0] || null;
    } catch (e) {}
    if (!ev || typeof ev.date !== "string") return secure(page);

    const [y, mo, d] = ev.date.split("-").map(Number);
    const when = new Date(Date.UTC(y, mo - 1, d)).toLocaleDateString("en-US", { weekday: "short", month: "short", day: "numeric", timeZone: "UTC" });
    const title = `${ev.title} · ${when}`;
    const desc = `${when}${ev.time ? " at " + ev.time : ""} · ${ev.place}. Tap "I'm in" on Tampa Dads Meetups.`;
    const set = (v) => ({ element(el) { el.setAttribute("content", v); } });

    return secure(new HTMLRewriter()
      .on("title", { element(el) { el.setInnerContent(`${title} | Tampa Dads`); } })
      .on('meta[property="og:title"]', set(title))
      .on('meta[property="og:description"]', set(desc))
      .on('meta[name="description"]', set(desc))
      .on('meta[property="og:image"]', set(img(ev.kind)))
      .on('meta[property="og:image:alt"]', set(ev.title))
      .on('meta[property="og:url"]', set(url.origin + url.pathname))
      .on('meta[name="twitter:title"]', set(title))
      .on('meta[name="twitter:description"]', set(desc))
      .on('meta[name="twitter:image"]', set(img(ev.kind)))
      .transform(page));
  },
};
