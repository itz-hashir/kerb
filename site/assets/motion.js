/* ==========================================================================
   Kerb — motion layer. Progressive enhancement only: every element is fully
   visible and usable with this script absent or disabled. No dependencies.
   - [data-reveal]        one calm entrance as it scrolls in (non-repeating)
   - .splitline           hero lines clip up on load
   - [data-marquee]       seamless loop (duplicates its own track once)
   - [data-stage]         interactive expanding carousel (avalanche-style)
   Respects prefers-reduced-motion.
   ========================================================================== */
(function () {
  "use strict";
  var reduce = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;

  function ready(fn) {
    if (document.readyState !== "loading") fn();
    else document.addEventListener("DOMContentLoaded", fn);
  }

  ready(function () {
    /* ---- split-line hero: wrap already handled in markup; just trigger ---- */
    var splits = document.querySelectorAll(".splitline");
    splits.forEach(function (el, i) {
      Array.prototype.forEach.call(el.children, function (span, j) {
        span.style.setProperty("--line-i", j);
      });
      if (reduce) { el.classList.add("is-in"); return; }
      /* timer, not rAF: rAF is paused in background tabs and would leave the headline hidden */
      setTimeout(function () { el.classList.add("is-in"); }, 60);
    });

    /* ---- scroll reveal ---- */
    var reveals = document.querySelectorAll("[data-reveal]");
    if (reduce || !("IntersectionObserver" in window)) {
      reveals.forEach(function (el) { el.classList.add("is-in"); });
    } else {
      var io = new IntersectionObserver(function (entries) {
        entries.forEach(function (e) {
          if (e.isIntersecting) { e.target.classList.add("is-in"); io.unobserve(e.target); }
        });
      }, { threshold: 0.14, rootMargin: "0px 0px -8% 0px" });
      reveals.forEach(function (el) { io.observe(el); });
    }

    /* ---- marquee: clone the track once for a seamless loop ---- */
    document.querySelectorAll("[data-marquee]").forEach(function (wrap) {
      var track = wrap.querySelector(".kmarquee__track");
      if (!track || track.dataset.cloned) return;
      var clone = track.cloneNode(true);
      clone.setAttribute("aria-hidden", "true");
      track.dataset.cloned = "1";
      wrap.appendChild(clone);
    });

    /* ---- interactive stage carousel (click a panel to expand it) ---- */
    document.querySelectorAll("[data-stage]").forEach(function (stage) {
      var cards = Array.prototype.slice.call(stage.querySelectorAll("[data-stage-card]"));
      if (!cards.length) return;
      function setActive(i) {
        stage.dataset.active = String(i);
        cards.forEach(function (c, j) {
          c.setAttribute("aria-expanded", j === i ? "true" : "false");
        });
      }
      cards.forEach(function (card, i) {
        card.addEventListener("click", function () { setActive(i); });
        card.addEventListener("keydown", function (ev) {
          if (ev.key === "Enter" || ev.key === " ") { ev.preventDefault(); setActive(i); }
          if (ev.key === "ArrowRight") { ev.preventDefault(); setActive(Math.min(i + 1, cards.length - 1)); cards[Math.min(i + 1, cards.length - 1)].focus(); }
          if (ev.key === "ArrowLeft") { ev.preventDefault(); setActive(Math.max(i - 1, 0)); cards[Math.max(i - 1, 0)].focus(); }
        });
      });
      setActive(parseInt(stage.dataset.active || "0", 10));
    });

    /* ---- live rate ticker on the overview hero console (read-only) ----
       Uses window.Kerb if present to show today's on-chain rate; otherwise the
       static example stays. Never blocks render. */
    try {
      var K = window.Kerb;
      var rateEls = document.querySelectorAll("[data-live-rate]");
      if (K && K.read && K.read.oraclePrice && K.quote && rateEls.length) {
        K.read.oraclePrice().then(function (p) {
          if (!p) return;
          var r = K.quote.effectiveRate(p);
          rateEls.forEach(function (el) { el.textContent = r; });
        }).catch(function () {});
      }
    } catch (e) { /* non-fatal */ }
  });
})();
