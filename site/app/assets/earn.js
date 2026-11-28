/* Earn page: tabs plus the PKR/dollars liquidity pool (add, withdraw, swap). */
(function () {
  "use strict";
  var K = window.Kerb;
  if (!K) return;
  var ADDR = K.config.ADDR;
  var POOL = ADDR.kerbPool;
  var SLIP_BPS = 50n; /* 0.5% room on every min amount */
  var app = null, res = { k: null, u: null, supply: null }, mine = 0n, edited = false, dir = "usdt", busy = false;

  function init() {
    app = K.app;
    if (!app || !app.$("form-lp-add")) return;
    var $ = app.$, on = app.on, val = app.val, setText = app.setText;
    var P6 = 10n ** 6n;

    /* ---------- tabs ---------- */
    function showTab(which) {
      var pool = which === "pool";
      $("earn-lend").hidden = pool;
      $("earn-pool").hidden = !pool;
      $("earn-tab-lend").setAttribute("aria-pressed", String(!pool));
      $("earn-tab-pool").setAttribute("aria-pressed", String(pool));
      setText("earn-h1", pool ? "Add to the PKR and dollars pool." : "Lend your PKR.");
      setText("earn-lede", pool
        ? "Put in PKR and dollars together and earn a share of the 0.30% fee on every swap. Take your money out whenever you want."
        : "Lend PKR you are not using and earn a share of cash-advance fees. Withdraw whenever you want.");
      if (pool) readPool();
      try { history.replaceState(null, "", pool ? "#pool" : "#lend"); } catch (e) {}
    }
    on("earn-tab-lend", "click", function () { showTab("lend"); });
    on("earn-tab-pool", "click", function () { showTab("pool"); });
    showTab(location.hash === "#pool" ? "pool" : "lend");

    /* ---------- reads ---------- */
    function bal() { return app.state.balances || {}; }
    function words(hex) { var out = []; for (var i = 0; i < (hex.length - 2) / 64; i++) out.push(BigInt("0x" + hex.slice(2 + i * 64, 2 + (i + 1) * 64))); return out; }

    async function readPool() {
      try {
        var r = words(await K.ethCall(POOL, K.calldata.poolReserves(POOL).data));
        res.k = r[0]; res.u = r[1];
        res.supply = await app.readUint(POOL, K.calldata.totalSupply(POOL).data);
        mine = app.state.account ? (await app.readUint(POOL, K.calldata.balanceOf(POOL, app.state.account).data)) || 0n : 0n;
      } catch (e) { return; }
      setText("lp-res-kpkr", app.fmt6(res.k, 0));
      setText("lp-res-usdt", app.fmt6(res.u, 2));
      setText("lp-price", res.u > 0n ? "PKR " + K.fmt.units((res.k * P6) / res.u, 6, 2) + " per $1" : "Not started");
      if (!app.state.account) setText("lp-mine", "Connect a wallet");
      else if (mine === 0n) setText("lp-mine", "None yet");
      else {
        var pct = Number((mine * 1000000n) / res.supply) / 10000;
        setText("lp-mine", pct.toFixed(pct < 1 ? 3 : 2) + "% (" + K.fmt.units(mine, 6, 2) + " shares)");
      }
      balNotes(); fillKpkr(); previewAdd(); previewRemove(); previewSwap();
    }

    function balNotes() {
      var b = bal();
      setText("lp-usdt-note", app.state.account ? "You have " + app.fmt6(b.usdt) + " dollars and " + app.fmt6(b.kpkr) + " PKR." : "Connect a wallet to see your balance.");
    }

    /* ---------- add ---------- */
    function matchKpkr(usdtIn) { return res.u && res.u > 0n ? (usdtIn * res.k) / res.u : null; }
    function fillKpkr() {
      if (edited) return;
      var u = K.fmt.parse(val("lp-usdt"), 6), k = matchKpkr(u);
      $("lp-kpkr").value = k == null || u <= 0n ? "" : K.fmt.units(k, 6, 2).replace(/,/g, "");
    }
    function previewAdd() {
      var u = K.fmt.parse(val("lp-usdt"), 6), k = K.fmt.parse(val("lp-kpkr"), 6);
      if (!res.supply || res.supply === 0n || u <= 0n || k <= 0n) return setText("lp-shares-est", "0");
      var sk = (k * res.supply) / res.k, su = (u * res.supply) / res.u;
      setText("lp-shares-est", K.fmt.units((sk < su ? sk : su), 6, 2));
    }
    on("lp-usdt", "input", function () { edited = false; fillKpkr(); previewAdd(); });
    on("lp-kpkr", "input", function () { edited = true; previewAdd(); });
    on("lp-usdt-max", "click", function () {
      var b = bal(); if (b.usdt == null) return;
      var m = b.usdt, k = matchKpkr(m);
      if (k != null && b.kpkr != null && k > b.kpkr) m = (b.kpkr * res.u) / res.k; /* limited by PKR */
      $("lp-usdt").value = K.fmt.units(m, 6, 2).replace(/,/g, ""); edited = false; fillKpkr(); previewAdd();
    });

    on("form-lp-add", "submit", async function (e) {
      e.preventDefault();
      if (busy || !app.requireWallet()) return;
      busy = true;
      try {
        var u = K.fmt.parse(val("lp-usdt"), 6), k = K.fmt.parse(val("lp-kpkr"), 6);
        if (u <= 0n || k <= 0n) return K.toast("Enter both amounts.", "error");
        var b = bal();
        if (b.usdt != null && b.usdt < u) return K.toast("You don't have that many dollars. Get some on the swap page first.", "error");
        if (b.kpkr != null && b.kpkr < k) return K.toast("You don't have that much PKR. Get some on the swap page first.", "error");
        var minShares = 0n;
        if (res.supply && res.supply > 0n) {
          var sk = (k * res.supply) / res.k, su = (u * res.supply) / res.u, est = sk < su ? sk : su;
          minShares = (est * (10000n - SLIP_BPS)) / 10000n;
        }
        await app.approveThen(ADDR.usdt, POOL, u, async function () {
          await app.approveThen(ADDR.kpkr, POOL, k, function () {
            return app.sendAndWait(K.calldata.poolAdd(POOL, k, u, minShares, app.state.account), "Added to the pool");
          }, "kPKR");
        }, "USDT");
        edited = false; readPool();
      } catch (err) { K.toast(K.errorText(err), "error"); }
      finally { busy = false; }
    });

    /* ---------- remove ---------- */
    function previewRemove() {
      var s = K.fmt.parse(val("lp-remove-shares"), 6);
      if (!res.supply || s <= 0n) { setText("lp-out-kpkr", "0"); setText("lp-out-usdt", "0"); return; }
      setText("lp-out-kpkr", K.fmt.units((s * res.k) / res.supply, 6, 2));
      setText("lp-out-usdt", K.fmt.units((s * res.u) / res.supply, 6, 2));
    }
    on("lp-remove-shares", "input", previewRemove);
    on("lp-remove-max", "click", function () { $("lp-remove-shares").value = K.fmt.units(mine, 6, 6).replace(/,/g, ""); previewRemove(); });
    on("form-lp-remove", "submit", async function (e) {
      e.preventDefault();
      if (busy || !app.requireWallet()) return;
      busy = true;
      try {
        var s = K.fmt.parse(val("lp-remove-shares"), 6);
        if (s <= 0n) return K.toast("Enter how many pool shares to withdraw.", "error");
        if (s > mine) return K.toast("That is more pool shares than you hold.", "error");
        var k = (s * res.k) / res.supply, u = (s * res.u) / res.supply;
        await app.sendAndWait(K.calldata.poolRemove(POOL, s, (k * (10000n - SLIP_BPS)) / 10000n, (u * (10000n - SLIP_BPS)) / 10000n, app.state.account), "Withdrawn");
        $("lp-remove-shares").value = ""; readPool();
      } catch (err) { K.toast(K.errorText(err), "error"); }
      finally { busy = false; }
    });

    /* ---------- swap through the pool ---------- */
    function outFor(amt) {
      var rIn = dir === "usdt" ? res.u : res.k, rOut = dir === "usdt" ? res.k : res.u;
      if (!rIn || !rOut || amt <= 0n) return 0n;
      var inFee = amt * 9970n;
      return (inFee * rOut) / (rIn * 10000n + inFee);
    }
    function previewSwap() {
      var amt = K.fmt.parse(val("lp-swap-amount"), 6), out = outFor(amt);
      setText("lp-swap-out", K.fmt.units(out, 6, 2));
      if (!res.k || !res.u || amt <= 0n || out <= 0n) return setText("lp-swap-rate", "Enter an amount to see the rate.");
      var mid = (res.k * P6) / res.u;                              /* pool price: PKR per $1, 6dp */
      var got = dir === "usdt" ? (out * P6) / amt : (amt * P6) / out; /* PKR per $1 you actually get */
      var off = Number(((mid > got ? mid - got : got - mid) * 10000n) / (mid || 1n)) / 100;
      if (off > 25) return setText("lp-swap-rate", "That is too big for the pool right now. Try a smaller amount.");
      setText("lp-swap-rate", "You get PKR " + K.fmt.units(got, 6, 2) + " per $1, which is " + off.toFixed(2) + "% away from the pool price (0.30% fee plus the size of your swap).");
    }
    function syncDir() {
      var u = dir === "usdt";
      $("lp-dir-usdt").setAttribute("aria-pressed", String(u));
      $("lp-dir-kpkr").setAttribute("aria-pressed", String(!u));
      setText("lp-swap-label", u ? "Dollars to swap" : "PKR to swap");
      setText("lp-swap-suffix", u ? "USDT" : "PKR");
      setText("lp-swap-unit", u ? "PKR, at least" : "dollars, at least");
      $("lp-swap-amount").value = u ? "1.00" : "276.42";
      previewSwap();
    }
    on("lp-dir-usdt", "click", function () { dir = "usdt"; syncDir(); });
    on("lp-dir-kpkr", "click", function () { dir = "kpkr"; syncDir(); });
    on("lp-swap-amount", "input", previewSwap);
    on("form-lp-swap", "submit", async function (e) {
      e.preventDefault();
      if (busy || !app.requireWallet()) return;
      busy = true;
      try {
        var amt = K.fmt.parse(val("lp-swap-amount"), 6);
        if (amt <= 0n) return K.toast("Enter an amount to swap.", "error");
        var have = dir === "usdt" ? bal().usdt : bal().kpkr;
        if (have != null && have < amt) return K.toast("You don't have that much to swap.", "error");
        var minOut = (outFor(amt) * (10000n - SLIP_BPS)) / 10000n;
        var token = dir === "usdt" ? ADDR.usdt : ADDR.kpkr;
        await app.approveThen(token, POOL, amt, function () {
          return app.sendAndWait(K.calldata.poolSwap(POOL, token, amt, minOut, app.state.account), "Swapped");
        }, dir === "usdt" ? "USDT" : "kPKR");
        readPool();
      } catch (err) { K.toast(K.errorText(err), "error"); }
      finally { busy = false; }
    });

    window.addEventListener("kerb:wallet", function () { setTimeout(readPool, 400); });
    setInterval(function () { if (!$("earn-pool").hidden) readPool(); }, 15000);
    syncDir(); readPool();
  }
  if (K.app) init(); else window.addEventListener("kerb:app-ready", init);
})();
