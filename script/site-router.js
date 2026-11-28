/* Kerb single-document router. Inlined by script/build-site.mjs; not loaded as a file.
   The document starts as the rendered index page. Navigation swaps the whole document with
   document.open/write/close, using page bodies and shared assets stored inside this document.
   Routes use the hash: #/app/swap, #/docs#risks (second # = in-page anchor). */
(function () {
  "use strict";
  var W = window, D = document, H = W.history;
  var KR = W.__kr, first = !KR;

  if (first) {
    KR = W.__kr = { gen: 0, timers: [], listeners: [], cur: "/", internal: false, h: {}, data: {}, man: null, src: "", os: null };
    KR.src = D.currentScript.text;
    KR.os = {
      si: W.setInterval, st: W.setTimeout, ci: W.clearInterval, ct: W.clearTimeout,
      add: EventTarget.prototype.addEventListener, rs: H.replaceState
    };
    /* Track page-owned timers and window/document listeners so a navigation can drop them. */
    W.setInterval = function () {
      var id = KR.os.si.apply(W, arguments);
      KR.timers.push({ i: 1, id: id });
      return id;
    };
    W.setTimeout = function (fn, ms) {
      var id = KR.os.st.apply(W, arguments);
      if ((ms | 0) >= 500) KR.timers.push({ i: 0, id: id });
      return id;
    };
    EventTarget.prototype.addEventListener = function (type, fn, opts) {
      if (!KR.internal && (this === W || this === D)) KR.listeners.push({ t: this, type: type, fn: fn, opts: opts });
      return KR.os.add.apply(this, arguments);
    };
    /* A page that writes a bare "#x" URL (earn tabs write #pool / #lend) keeps its route. */
    H.replaceState = function (s, t, u) {
      if (typeof u === "string" && /^#(?!\/)/.test(u)) u = "#" + KR.cur + u;
      return KR.os.rs.call(H, s, t, u);
    };
    try { H.scrollRestoration = "manual"; } catch (e) {}
  }

  function dec(s) { return s.replace(/<\\(!--|\/(?:script|style)|script)/gi, "<$1"); }
  function esc(s) { return s.replace(/<\/(script)/gi, "<\\/$1"); }

  function parse(h) {
    if (h.charAt(0) === "#") h = h.slice(1);
    if (h === "") return { route: "/", anchor: "" };
    if (h.charAt(0) !== "/") return { route: null, anchor: safeDecode(h) };
    var i = h.indexOf("#");
    var path = i < 0 ? h : h.slice(0, i);
    var anchor = i < 0 ? "" : safeDecode(h.slice(i + 1));
    if (path.length > 1) path = path.replace(/\/+$/, "");
    if (!KR.man.routes[path]) path = "/";
    return { route: path, anchor: anchor };
  }
  function safeDecode(s) { try { return decodeURIComponent(s); } catch (e) { return s; } }
  function target(route, anchor) { return "#" + route + (anchor ? "#" + anchor : ""); }

  function resolve(href) {
    var file = KR.man.routes[KR.cur].file, u;
    try { u = new URL(href, "https://kerb.invalid/" + file); } catch (e) { return null; }
    var p = u.pathname.replace(/^\/+/, "").replace(/(^|\/)index\.html$/, "$1").replace(/\.html$/, "").replace(/\/+$/, "");
    var route = "/" + p;
    if (!KR.man.routes[route]) return null;
    return { route: route, anchor: safeDecode(u.hash.replace(/^#/, "")) };
  }

  function jump(anchor) {
    if (!anchor) { to(0); return; }
    var el = D.getElementById(anchor);
    if (!el) { try { el = D.querySelector('[name="' + anchor.replace(/"/g, "") + '"]'); } catch (e) {} }
    if (!el) return;
    var hh = 0, hd = D.querySelector(".site-head, header");
    if (hd && /sticky|fixed/.test(W.getComputedStyle(hd).position)) hh = hd.offsetHeight;
    to(el.getBoundingClientRect().top + W.pageYOffset - hh - 16);
  }
  function to(y) { try { W.scrollTo({ top: y, left: 0, behavior: "instant" }); } catch (e) { W.scrollTo(0, y); } }

  function go(route, anchor) {
    var t = target(route, anchor);
    if (location.hash === t) { jump(anchor); return; }
    location.hash = t; /* fires hashchange -> onHash */
  }

  function onHash() {
    var p = parse(location.hash);
    if (p.route === null || p.route === KR.cur) { jump(p.anchor); return; }
    render(p.route, p.anchor);
  }

  function onClick(e) {
    if (e.defaultPrevented || e.button || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    var a = e.target && e.target.closest ? e.target.closest("a[href]") : null;
    if (!a) return;
    if ((a.target && a.target !== "_self") || a.hasAttribute("download")) return;
    var href = a.getAttribute("href");
    if (/^(?:[a-z][a-z0-9+.-]*:|\/\/)/i.test(href)) return;
    if (href === "#") { e.preventDefault(); to(0); return; }
    var t = resolve(href);
    if (!t) return;
    e.preventDefault();
    go(t.route, t.anchor);
  }

  function clean() {
    KR.timers.forEach(function (t) { (t.i ? KR.os.ci : KR.os.ct).call(W, t.id); });
    KR.timers = [];
    KR.listeners.forEach(function (l) { try { l.t.removeEventListener(l.type, l.fn, l.opts); } catch (e) {} });
    KR.listeners = [];
  }

  function script(code) { return "<script>" + esc(code) + "<\/script>"; }

  function pageHtml(route) {
    var P = KR.man.routes[route], s = "<!doctype html><html" + P.htmlAttrs + "><head>";
    P.head.forEach(function (it) {
      if (it.k === "raw") s += it.h;
      else if (it.k === "css") s += "<style>" + KR.data[it.n] + "</style>";
      else if (it.k === "style") s += "<style>" + it.t + "</style>";
      else if (it.k === "js") s += script(it.t);
    });
    s += "</head><body" + P.bodyAttrs + ">" + KR.data["r:" + route] + script(KR.src);
    P.tail.forEach(function (it) { s += script(it.n ? KR.data[it.n] : it.t); });
    return s + "</body></html>";
  }

  function render(route, anchor) {
    if (!KR.man.routes[route]) return;
    clean();
    KR.gen++;
    KR.cur = route;
    /* Scripts that read location.hash themselves (earn: #pool) see the bare anchor while booting. */
    if (anchor && KR.data["r:" + route].indexOf('id="' + anchor + '"') < 0) KR.os.rs.call(H, null, "", "#" + anchor);
    var html = pageHtml(route);
    to(0);
    D.open();
    D.write(html);
    D.close();
    to(0);
    KR.os.st.call(W, function () { jump(anchor); }, 0);
    KR.os.st.call(W, function () {
      if (location.hash.indexOf("#/") !== 0) KR.os.rs.call(H, null, "", target(route, anchor));
      if (anchor) jump(anchor);
    }, 450);
  }

  function patchWallet() {
    var e = W.ethereum;
    try {
      if (e && typeof e.on === "function" && !e.on.__k) {
        var o = e.on;
        var n = function (ev, fn) {
          var g = KR.gen;
          return o.call(this, ev, function () { if (g === KR.gen) return fn.apply(this, arguments); });
        };
        n.__k = 1;
        e.on = n;
      }
    } catch (err) {}
  }

  function install() {
    KR.internal = true;
    [[W, "hashchange", onHash], [W, "popstate", onHash], [D, "click", onClick]].forEach(function (r) {
      var old = KR.h[r[1]];
      if (old) r[0].removeEventListener(r[1], old);
      r[0].addEventListener(r[1], r[2]);
      KR.h[r[1]] = r[2];
    });
    KR.internal = false;
    patchWallet();
  }

  if (first) {
    KR.man = JSON.parse(D.getElementById("k-manifest").textContent);
    Array.prototype.forEach.call(D.querySelectorAll("[data-k]"), function (n) {
      KR.data[n.getAttribute("data-k")] = dec(n.textContent);
    });
    install();
    var p = parse(location.hash);
    if (p.route && p.route !== "/") {
      /* Deep link: the static index only shows until the first render. */
      KR.os.add.call(D, "DOMContentLoaded", function () { render(p.route, p.anchor); });
    } else {
      if (p.anchor) KR.os.st.call(W, function () { jump(p.anchor); }, 60);
    }
  } else {
    install();
  }
})();
