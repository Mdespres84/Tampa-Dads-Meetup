/* Site service worker (Workout Buddies reminders and message alerts): shows pushes and opens the right page on tap. No caching. */
const OK_PATHS = ["/buddies/", "/messages/", "/admin/"];
const okUrl = u => typeof u === "string" && OK_PATHS.some(p => u.startsWith(p));
self.addEventListener("install", () => self.skipWaiting());
self.addEventListener("activate", e => e.waitUntil(self.clients.claim()));

self.addEventListener("push", e => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch (_) { d = { body: e.data ? e.data.text() : "" }; }
  const title = String(d.title || "Workout Buddies").slice(0, 60);
  const url = okUrl(d.url) ? d.url : "/buddies/";
  e.waitUntil(self.registration.showNotification(title, {
    body: String(d.body || "").slice(0, 180),
    icon: "/buddies/icon-192.png",
    badge: "/buddies/badge-96.png",
    tag: String(d.tag || (url.startsWith("/messages/") ? "dm" : "wb")),
    data: { url },
  }));
});

self.addEventListener("notificationclick", e => {
  e.notification.close();
  const url = new URL((e.notification.data && e.notification.data.url) || "/buddies/", self.location.origin).href;
  e.waitUntil((async () => {
    const all = await self.clients.matchAll({ type: "window", includeUncontrolled: true });
    const area = OK_PATHS.find(p => url.startsWith(self.location.origin + p)) || "/buddies/";
    for (const c of all) {
      if (c.url.startsWith(self.location.origin + area)) { await c.focus(); try { await c.navigate(url); } catch (_) {} return; }
    }
    await self.clients.openWindow(url);
  })());
});
