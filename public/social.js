/* Tampa Dads Meetup: social accounts and sharing, used by every page.
   To show an icon in the header and footer, put the handle (or a full link) below.
   Leave it "" to keep that icon hidden. Discord takes an invite code or link. */
window.TD_SOCIAL = {
  facebook: "",
  instagram: "",
  tiktok: "",
  discord: "",
};

(function () {
  const S = window.TD_SOCIAL;
  const NETS = {
    facebook: { n: "Facebook", u: (h) => "https://www.facebook.com/" + h,
      p: "M14 8h3V4h-3c-2.8 0-5 2.2-5 5v2H7v4h2v9h4v-9h3l1-4h-4V9c0-.6.4-1 1-1z" },
    instagram: { n: "Instagram", u: (h) => "https://www.instagram.com/" + h.replace(/^@/, "") + "/",
      p: "M12 7.8A4.2 4.2 0 1 0 12 16.2 4.2 4.2 0 0 0 12 7.8zm0 6.9a2.7 2.7 0 1 1 0-5.4 2.7 2.7 0 0 1 0 5.4zM17.3 5.7a1 1 0 1 0 0 2 1 1 0 0 0 0-2zM16.5 3h-9A4.5 4.5 0 0 0 3 7.5v9A4.5 4.5 0 0 0 7.5 21h9a4.5 4.5 0 0 0 4.5-4.5v-9A4.5 4.5 0 0 0 16.5 3zm3 13.5a3 3 0 0 1-3 3h-9a3 3 0 0 1-3-3v-9a3 3 0 0 1 3-3h9a3 3 0 0 1 3 3z" },
    tiktok: { n: "TikTok", u: (h) => "https://www.tiktok.com/@" + h.replace(/^@/, ""),
      p: "M16.6 3h-3.3v12.4a2.7 2.7 0 1 1-2.7-2.7c.3 0 .5 0 .8.1V9.4a6 6 0 1 0 5.2 6V9a7.6 7.6 0 0 0 4.4 1.4V7.1A4.4 4.4 0 0 1 16.6 3z" },
    discord: { n: "Discord", u: (h) => "https://discord.gg/" + h,
      p: "M19.5 5.3A16 16 0 0 0 15.6 4l-.5 1a15 15 0 0 0-6.2 0l-.5-1a16 16 0 0 0-3.9 1.3C2 9 1.4 12.6 1.7 16.2a16 16 0 0 0 4.8 2.4l1-1.6c-.6-.2-1.1-.5-1.6-.8l.4-.3a11.4 11.4 0 0 0 11.4 0l.4.3-1.6.8 1 1.6a16 16 0 0 0 4.8-2.4c.4-4.2-.7-7.8-2.9-10.9zM8.5 14c-1 0-1.7-.9-1.7-2s.8-2 1.7-2 1.8.9 1.7 2c0 1.1-.8 2-1.7 2zm7 0c-1 0-1.7-.9-1.7-2s.8-2 1.7-2 1.8.9 1.7 2c0 1.1-.7 2-1.7 2z" },
  };
  const ico = (p) => `<svg viewBox="0 0 24 24" aria-hidden="true"><path d="${p}" fill="currentColor"/></svg>`;
  const href = (k, h) => (/^https:\/\//.test(h) ? h : NETS[k].u(h.trim()));

  const css = `
.td-social{display:inline-flex;gap:6px;align-items:center}
.td-social[hidden]{display:none}
.td-social a{display:grid;place-items:center;width:36px;height:36px;border-radius:50%;color:inherit;opacity:.8;transition:opacity .2s,background .2s}
.td-social a:hover,.td-social a:focus-visible{opacity:1;background:rgba(127,127,127,.18)}
.td-social svg{width:19px;height:19px}
.td-share{position:fixed;z-index:90;left:50%;bottom:calc(18px + env(safe-area-inset-bottom));transform:translate(-50%,16px);opacity:0;pointer-events:none;
  width:min(92vw,380px);background:#15191c;color:#fff;border-radius:22px;padding:16px;box-shadow:0 24px 60px -20px rgba(0,0,0,.6);
  transition:transform .3s cubic-bezier(.2,.8,.2,1),opacity .2s;font:15px/1.35 Archivo,system-ui,sans-serif}
.td-share.on{opacity:1;transform:translate(-50%,0);pointer-events:auto}
.td-share h4{margin:0 0 4px;font-size:16px}
.td-share p{margin:0 0 12px;color:rgba(255,255,255,.65);font-size:13.5px}
.td-share button{display:flex;align-items:center;gap:12px;width:100%;margin-top:8px;padding:12px 14px;border:0;border-radius:14px;
  background:rgba(255,255,255,.08);color:#fff;font:600 15px Archivo,system-ui,sans-serif;cursor:pointer;text-align:left}
.td-share button:hover,.td-share button:focus-visible{background:rgba(255,255,255,.16)}
.td-share button svg{width:20px;height:20px;flex:none}
.td-share .fb{background:#1877f2}.td-share .fb:hover{background:#2d86f5}
.td-share .x{position:absolute;top:10px;right:10px;width:34px;height:34px;margin:0;padding:0;justify-content:center;background:none;font-size:22px}
@media (prefers-reduced-motion:reduce){.td-share{transition:none}}`;
  document.head.insertAdjacentHTML("beforeend", `<style>${css}</style>`);

  function renderSocial() {
    const on = Object.keys(NETS).filter((k) => S[k] && String(S[k]).trim());
    document.querySelectorAll("[data-social]").forEach((el) => {
      el.classList.add("td-social");
      el.innerHTML = on.map((k) => `<a href="${href(k, String(S[k]))}" target="_blank" rel="noopener" aria-label="Tampa Dads Meetup on ${NETS[k].n}">${ico(NETS[k].p)}</a>`).join("");
      el.hidden = !on.length;
    });
  }

  const LINK = "M10 14a5 5 0 0 0 7 0l3-3a5 5 0 0 0-7-7l-1 1M14 10a5 5 0 0 0-7 0l-3 3a5 5 0 0 0 7 7l1-1";
  const MORE = "M12 3v12M7 8l5-5 5 5M5 13v6a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2v-6";
  const line = (d) => `<svg viewBox="0 0 24 24" aria-hidden="true"><path d="${d}" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
  let box, last, cur;
  function build() {
    box = document.createElement("div");
    box.className = "td-share";
    box.setAttribute("role", "dialog");
    box.setAttribute("aria-label", "Share");
    box.innerHTML = `<button class="x" type="button" data-a="close" aria-label="Close">×</button><h4></h4><p>Facebook opens a post. For Instagram or TikTok, copy the link and paste it in your story, bio or caption.</p>
<button class="fb" type="button" data-a="fb">${ico(NETS.facebook.p)}Share on Facebook</button>
<button type="button" data-a="copy">${line(LINK)}<span>Copy link for Instagram or TikTok</span></button>
<button type="button" data-a="more" hidden>${line(MORE)}More apps</button>`;
    document.body.appendChild(box);
    box.addEventListener("click", async (e) => {
      const b = e.target.closest("[data-a]");
      if (!b) return;
      const a = b.dataset.a;
      if (a === "close") return close();
      if (a === "fb") { window.open("https://www.facebook.com/sharer/sharer.php?u=" + encodeURIComponent(cur.url), "fbshare", "width=640,height=600,noopener"); return close(); }
      if (a === "copy") {
        const s = b.querySelector("span");
        try { await navigator.clipboard.writeText(cur.url); s.textContent = "Link copied. Paste it in Instagram or TikTok"; }
        catch (err) { s.textContent = cur.url; }
        return;
      }
      if (a === "more") { try { await navigator.share({ title: cur.title, text: cur.text, url: cur.url }); close(); } catch (err) {} }
    });
    document.addEventListener("keydown", (e) => { if (e.key === "Escape" && box.classList.contains("on")) close(); });
    document.addEventListener("pointerdown", (e) => { if (box.classList.contains("on") && !box.contains(e.target) && !e.target.closest("[data-td-share]")) close(); });
  }
  function close() { box.classList.remove("on"); last && last.focus && last.focus({ preventScroll: true }); }
  function share(o) {
    if (!box) build();
    cur = { url: o.url || location.href, title: o.title || document.title, text: o.text || "" };
    last = document.activeElement;
    box.querySelector("h4").textContent = o.heading || "Share";
    const c = box.querySelector('[data-a="copy"] span');
    c.textContent = "Copy link for Instagram or TikTok";
    box.querySelector('[data-a="more"]').hidden = !navigator.share;
    box.classList.add("on");
    setTimeout(() => box.querySelector(".fb").focus({ preventScroll: true }), 60);
  }
  window.TD = { share, renderSocial };
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", renderSocial);
  else renderSocial();
})();
