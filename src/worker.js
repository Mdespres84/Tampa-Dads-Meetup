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
  camping: "1631635589499-afd87d52bf64", sports: "1563299796-b729d0af54a5", cars: "1588287960086-c4a332155b15", workout: "1693214099503-258f697f2b48", faith: "1651514644627-8a06b0559587",
  other: "1545427635-67b6df49ef47",
};
// Home-page share links, one per activity (/go/<activity>). Each shows its own
// preview image on Facebook; people who tap it get the normal home page.
// Order here is the order the /share/ page hands them out (cigar nights first).
const GO = {
  "cigar-nights": "Cigar nights", "climbing": "Climbing", "fishing": "Fishing trips", "poker": "Poker nights", "cookouts": "Cookouts",
  "kayaking": "Kayaking", "bonfires": "Bonfires", "game-days": "Game days", "game-nights": "Game nights",
  "campouts": "Campouts", "car-shows": "Car shows", "trail-rides": "Trail rides"
};
const img = (k) => `https://images.unsplash.com/photo-${Object.hasOwn(PHOTO, k) ? PHOTO[k] : PHOTO.other}?auto=format&fit=crop&w=1200&h=630&q=75`;


// Workout Buddies "Add to calendar": builds a calendar invite from the plan
// details in the link, with two alarms (8 PM ET the night before, 1 hour
// before). Nothing is stored or looked up; phones open it straight into Calendar.
const WB_TYPES = ["Lifting","Running","Cycling","HIIT / CrossFit","Climbing","BJJ / martial arts","Swimming","Walking / hiking","Pickleball / tennis","Mobility / yoga"];
const icsText = (s) => String(s).replace(/[\\,;]/g, (m) => "\\" + m).replace(/\r?\n/g, "\\n");
const icsTime = (d) => d.toISOString().replace(/[-:]/g, "").replace(/\.\d{3}/, "");
const fold = (line) => {
  const enc = new TextEncoder(); const out = []; let cur = "", n = 0;
  for (const ch of line) { const b = enc.encode(ch).length; if (n + b > 73) { out.push(cur); cur = " "; n = 1; } cur += ch; n += b; }
  out.push(cur); return out.join("\r\n");
};
const etOffsetMin = (d) => {
  const t = new Intl.DateTimeFormat("en-US", { timeZone: "America/New_York", timeZoneName: "shortOffset" }).formatToParts(d).find((x) => x.type === "timeZoneName").value;
  const m = t.match(/GMT([+-]\d+)(?::(\d+))?/); return m ? Number(m[1]) * 60 + Math.sign(Number(m[1])) * Number(m[2] || 0) : -300;
};
function calendar(url) {
  const q = url.searchParams;
  const clean = (s, n) => String(s || "").replace(/[\u0000-\u001f\u007f]/g, " ").trim().slice(0, n);
  const at = new Date(q.get("at") || "");
  const type = Number(q.get("t"));
  const place = clean(q.get("p"), 60), note = clean(q.get("n"), 140), who = clean(q.get("w"), 40) || "your buddy";
  const now = Date.now();
  if (isNaN(at) || at.getTime() < now - 86400000 || at.getTime() > now + 62 * 86400000 || !Number.isInteger(type) || type < 0 || type >= WB_TYPES.length || !place) {
    return secure(new Response("That calendar link isn't valid. Open Workout Buddies and tap Add to calendar again.", { status: 400, headers: { "Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store" } }));
  }
  const id = /^[0-9a-f-]{36}$/i.test(q.get("id") || "") ? q.get("id") : crypto.randomUUID();
  const what = WB_TYPES[type];
  const end = new Date(at.getTime() + 60 * 60000);
  // 8 PM Eastern on the evening before
  const ymd = new Intl.DateTimeFormat("en-CA", { timeZone: "America/New_York" }).format(at).split("-").map(Number);
  const eve0 = Date.UTC(ymd[0], ymd[1] - 1, ymd[2] - 1, 20, 0);
  const eve = new Date(eve0 - etOffsetMin(new Date(eve0)) * 60000);
  const alarms = [["-PT60M", `${what} in 1 hour at ${place}`]];
  const body = [
    "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Tampa Dads Meetup//Workout Buddies//EN", "CALSCALE:GREGORIAN", "METHOD:PUBLISH",
    "BEGIN:VEVENT", `UID:${id}@tampadads`, `DTSTAMP:${icsTime(new Date())}`, `DTSTART:${icsTime(at)}`, `DTEND:${icsTime(end)}`,
    `SUMMARY:${icsText(`${what} with ${who}`)}`, `LOCATION:${icsText(place)}`,
    `DESCRIPTION:${icsText((note ? note + "\n" : "") + "Tap I went on Workout Buddies after: " + url.origin + "/buddies/")}`,
    ...(eve.getTime() > now && eve.getTime() < at.getTime() - 2 * 3600000 ? ["BEGIN:VALARM", `TRIGGER;VALUE=DATE-TIME:${icsTime(eve)}`, "ACTION:DISPLAY", `DESCRIPTION:${icsText(`Tomorrow: ${what} with ${who}`)}`, "END:VALARM"] : []),
    ...alarms.flatMap(([t, d]) => ["BEGIN:VALARM", `TRIGGER:${t}`, "ACTION:DISPLAY", `DESCRIPTION:${icsText(d)}`, "END:VALARM"]),
    "END:VEVENT", "END:VCALENDAR",
  ].map(fold).join("\r\n") + "\r\n";
  return secure(new Response(body, { headers: { "Content-Type": "text/calendar; charset=utf-8", "Content-Disposition": 'inline; filename="workout.ics"', "Cache-Control": "no-store" } }));
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname === "/buddies/cal") return calendar(url);
    const page = await env.ASSETS.fetch(new Request(new URL("/", url), request));
    const g = url.pathname.match(/^\/go\/([a-z-]+)\/?$/);
    if (g && Object.hasOwn(GO, g[1])) {
      const set = (v) => ({ element(el) { el.setAttribute("content", v); } });
      const pic = `${url.origin}/img/share/${g[1]}-1215.jpg`;
      const alt = `${GO[g[1]]} with Tampa Dads Meetup, with the line Dads need friends too`;
      return secure(new HTMLRewriter()
        .on('meta[property="og:image"]', set(pic))
        .on('meta[name="twitter:image"]', set(pic))
        .on('meta[property="og:image:alt"]', set(alt))
        .on('meta[property="og:url"]', set(`${url.origin}/go/${g[1]}`))
        .on("head", { element(el) { el.prepend(`<script>history.replaceState(null,"","/"+location.search+location.hash)</script>`, { html: true }); el.append(`<link rel="canonical" href="${url.origin}/">`, { html: true }); } })
        .transform(page));
    }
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
