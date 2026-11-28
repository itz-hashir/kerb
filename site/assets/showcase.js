/* ==========================================================================
   Kerb: showcase layer for the overview and pitch pages.
   - [data-draw]     the machine drawing. Tap a numbered tag to dim everything else.
   - [data-journey]  a route that inks itself as you scroll, with a rider on the line.
   Progressive enhancement: with this script absent, the drawing and the journey steps are
   fully visible and readable. Respects prefers-reduced-motion.
   ========================================================================== */
(function () {
  "use strict";
  var reduce = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;

  function ready(fn) {
    if (document.readyState !== "loading") fn();
    else document.addEventListener("DOMContentLoaded", fn);
  }

  function clamp(v, a, b) { return Math.max(a, Math.min(b, v)); }
  function ease(t) { return 1 - Math.pow(1 - t, 3); }

  ready(function () {

    /* ---- "where next" popup (overview only) ----
       Opens once per browser session a moment after the overview loads. Skipped for deep links
       and for people who already scrolled or clicked, since they are exploring. A footer button
       reopens it. It is a non-modal <dialog>: no backdrop, no focus trap, the page stays usable. */
    document.querySelectorAll("dialog[data-guide]").forEach(function (dlg) {
      if (typeof dlg.show !== "function") return;
      var KEY = "kerb-guide-seen", opener = null, timer = 0;
      function seen() { try { return window.sessionStorage.getItem(KEY) === "1"; } catch (e) { return false; } }
      function mark() { try { window.sessionStorage.setItem(KEY, "1"); } catch (e) {} }
      function open(from) {
        if (dlg.open) return;
        opener = from || null;
        dlg.show();
        mark();
        /* show() moves focus into the note; on the automatic open, give it back so no ring appears
           and the visitor's place on the page is untouched. A deliberate reopen keeps focus inside. */
        if (!from && document.activeElement && dlg.contains(document.activeElement)) document.activeElement.blur();
      }
      function close() { if (dlg.open) dlg.close(); }
      dlg.addEventListener("close", function () {
        mark();
        if (opener && document.contains(opener)) opener.focus({ preventScroll: true });
        opener = null;
      });
      dlg.addEventListener("click", function (e) {
        var b = e.target.closest ? e.target.closest("[data-guide-close]") : null;
        if (b) close();
      });
      document.addEventListener("keydown", function (e) { if (e.key === "Escape" && dlg.open) close(); });
      document.querySelectorAll("[data-guide-open]").forEach(function (b) {
        b.addEventListener("click", function () { open(b); });
      });
      var deep = location.hash.indexOf("#", 1) > 0;                      /* #/docs#risks style links */
      if (!seen() && !deep) {
        timer = window.setTimeout(function () { open(null); }, 3500);
        var cancel = function () { window.clearTimeout(timer); window.removeEventListener("scroll", onScroll); };
        var onScroll = function () { if (window.scrollY > 900) cancel(); };   /* already reading the page */
        window.addEventListener("scroll", onScroll, { passive: true });
      }
    });

    /* ---- machine drawing: tag focus ---- */
    document.querySelectorAll("[data-draw]").forEach(function (root) {
      var tags = Array.prototype.slice.call(root.querySelectorAll("[data-tag]"));
      var note = root.querySelector("[data-note]");
      var idle = note ? note.getAttribute("data-idle") : "";
      var current = null;
      function apply(n) {
        current = n;
        if (n == null) root.removeAttribute("data-focus");
        else root.setAttribute("data-focus", String(n));
        root.querySelectorAll(".d-part").forEach(function (p) {
          var list = (p.getAttribute("data-p") || "").split(" ");
          p.classList.toggle("is-on", n != null && list.indexOf(String(n)) >= 0);
        });
        tags.forEach(function (t) {
          t.setAttribute("aria-pressed", String(String(n) === t.getAttribute("data-tag")));
        });
        if (note) {
          var t = n == null ? null : tags.filter(function (x) { return x.getAttribute("data-tag") === String(n); })[0];
          note.innerHTML = t ? t.getAttribute("data-text") : idle;
        }
      }
      tags.forEach(function (t) {
        t.addEventListener("click", function () {
          var n = t.getAttribute("data-tag");
          apply(current === n ? null : n);
        });
      });
      /* balloons in the drawing are clickable too */
      root.querySelectorAll(".d-balloon").forEach(function (b) {
        b.style.cursor = "pointer";
        b.addEventListener("click", function () {
          var n = b.getAttribute("data-n");
          apply(current === n ? null : n);
        });
      });
      apply(null);
    });

    /* ---- scroll-drawn journey ---- */
    document.querySelectorAll("[data-journey]").forEach(function (root) {
      var svgs = Array.prototype.slice.call(root.querySelectorAll("svg"));
      var steps = Array.prototype.slice.call(root.querySelectorAll("[data-step]"));
      var meter = root.querySelector("[data-meter]");
      if (!svgs.length || !steps.length) return;
      var n = steps.length;

      if (reduce) {
        steps.forEach(function (s) { s.classList.add("is-done"); });
        svgs.forEach(function (svg) {
          var nodes = svg.querySelectorAll(".j-node");
          for (var i = 0; i < nodes.length; i++) nodes[i].classList.add("is-done");
          var r = svg.querySelector(".j-rider"); if (r) r.style.display = "none";
        });
        return;
      }

      root.classList.add("kjourney--live");
      var paths = svgs.map(function (svg) {
        var p = svg.querySelector(".j-path");
        return { svg: svg, path: p, len: p ? p.getTotalLength() : 0, rider: svg.querySelector(".j-rider"), nodes: svg.querySelectorAll(".j-node") };
      });
      var anchors = paths.map(function (o) {
        /* where each station sits along the path, as a fraction of its length */
        var out = [];
        for (var i = 0; i < o.nodes.length; i++) {
          var t = o.nodes[i].getAttribute("transform").match(/translate\(([-\d.]+)[ ,]+([-\d.]+)\)/);
          var x = parseFloat(t[1]), y = parseFloat(t[2]), best = 0, bd = 1e9;
          for (var k = 0; k <= 200; k++) {
            var pt = o.path.getPointAtLength(o.len * k / 200);
            var d = (pt.x - x) * (pt.x - x) + (pt.y - y) * (pt.y - y);
            if (d < bd) { bd = d; best = k / 200; }
          }
          out.push(best);
        }
        return out;
      });

      var ticking = false;
      function update() {
        ticking = false;
        var r = root.getBoundingClientRect();
        var span = r.height - window.innerHeight;
        var p = span > 0 ? clamp(-r.top / span, 0, 1) : 1;
        /* leave a little scroll at each end to arrive and to leave */
        var u = clamp((p - 0.04) / 0.9, 0, 1);
        var idx = clamp(Math.floor(u * n - 0.0001), 0, n - 1);
        paths.forEach(function (o, i) {
          if (!o.path) return;
          var anchorsHere = anchors[i];
          /* map u (0..1 across all steps) onto the path through the station anchors */
          var seg = u * (n - 1), a = clamp(Math.floor(seg), 0, n - 2), f = seg - a;
          var frac = anchorsHere[a] + (anchorsHere[a + 1] - anchorsHere[a]) * ease(f);
          if (u >= 1) frac = 1;
          o.path.style.strokeDasharray = "1 1";
          o.path.style.strokeDashoffset = String(1 - frac);
          var pt = o.path.getPointAtLength(o.len * frac);
          if (o.rider) o.rider.setAttribute("transform", "translate(" + pt.x + " " + pt.y + ")");
          for (var k = 0; k < o.nodes.length; k++) {
            var reached = frac >= anchorsHere[k] - 0.002;
            o.nodes[k].classList.toggle("is-done", reached && k < idx);
            o.nodes[k].classList.toggle("is-now", k === idx);
          }
        });
        steps.forEach(function (s, k) {
          s.classList.toggle("is-now", k === idx);
          s.classList.toggle("is-done", k < idx);
        });
        if (meter) meter.textContent = String(idx + 1) + " of " + n;
      }
      function onScroll() { if (!ticking) { ticking = true; window.requestAnimationFrame(update); } }
      window.addEventListener("scroll", onScroll, { passive: true });
      window.addEventListener("resize", onScroll);
      update();
    });
  });
})();
