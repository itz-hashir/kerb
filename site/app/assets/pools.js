/* Pools page: swap, add and withdraw in the AVAX, metal and stock pools against PKR.
   One code path for all seven pools. AVAX goes through the router so people use plain AVAX;
   every other asset is a token the pool pulls directly. */
(function () {
  "use strict";
  var K = window.Kerb;
  if (!K) return;
  var ADDR = K.config.ADDR;
  var SLIP_BPS = 50n; /* 0.5% room on every minimum */
  var P6 = 10n ** 6n, P18 = 10n ** 18n;

  /* usd = the market price of one unit in dollars, used only for the opening default amounts and the plain-English note */
  var MARKETS = {
    avax:     { name: "AVAX",     pair: "AVAX and PKR",     pool: ADDR.poolAvax,     token: null,        native: true,  unit: "AVAX",     swapDef: "0.004", note: "AVAX is swapped in your wallet and sent straight to the pool. Nothing is held by Kerb." },
    gold:     { name: "Gold",     pair: "Gold and PKR",     pool: ADDR.poolGold,     token: ADDR.kXAU,   native: false, unit: "gold",     swapDef: "0.001", note: "Each token is one troy ounce of gold held in custody. New tokens can only be issued up to what the custodian has confirmed." },
    silver:   { name: "Silver",   pair: "Silver and PKR",   pool: ADDR.poolSilver,   token: ADDR.kXAG,   native: false, unit: "silver",   swapDef: "0.08",  note: "Each token is one troy ounce of silver held in custody. New tokens can only be issued up to what the custodian has confirmed." },
    platinum: { name: "Platinum", pair: "Platinum and PKR", pool: ADDR.poolPlatinum, token: ADDR.kXPT,   native: false, unit: "platinum", swapDef: "0.003", note: "Each token is one troy ounce of platinum held in custody. New tokens can only be issued up to what the custodian has confirmed." },
    ogdc:     { name: "OGDC",     pair: "OGDC shares and PKR", pool: ADDR.poolOGDC,  token: ADDR.psxTracker, native: false, unit: "OGDC shares", swapDef: "3", note: "Each token tracks one OGDC share on the Pakistan Stock Exchange. Dividends raise your balance, and the pool picks them up for everyone who has added to it." },
    hubc:     { name: "HUBC",     pair: "HUBC shares and PKR", pool: ADDR.poolHUBC,  token: ADDR.xHUBC,  native: false, unit: "HUBC shares", swapDef: "4", note: "Each token tracks one HUBC share on the Pakistan Stock Exchange. Dividends raise your balance, and the pool picks them up for everyone who has added to it." },
    luck:     { name: "LUCK",     pair: "LUCK shares and PKR", pool: ADDR.poolLUCK,  token: ADDR.xLUCK,  native: false, unit: "LUCK shares", swapDef: "2", note: "Each token tracks one LUCK share on the Pakistan Stock Exchange. Dividends raise your balance, and the pool picks them up for everyone who has added to it." }
  };

  var app = null, cur = "avax", dir = "sell", tab = "swap", busy = false, edited = false;
  var res = { a: null, k: null, supply: null }, mine = 0n, bals = { asset: null, kpkr: null };

  function init() {
    app = K.app;
    if (!app || !app.$("form-pp-swap")) return;
    var $ = app.$, on = app.on, val = app.val, setText = app.setText;
    var M = function () { return MARKETS[cur]; };

    /* ---------- reads ---------- */
    function words(hex) { var out = []; for (var i = 0; i < (hex.length - 2) / 64; i++) out.push(BigInt("0x" + hex.slice(2 + i * 64, 2 + (i + 1) * 64))); return out; }
    var gen = 0;
    async function readPool() {
      var my = ++gen, m = M();
      try {
        var r = words(await K.ethCall(m.pool, K.calldata.poolReserves(m.pool).data));
        var supply = await app.readUint(m.pool, K.calldata.totalSupply(m.pool).data);
        var acct = app.state.account, myShares = 0n, ba = null, bk = null;
        if (acct) {
          myShares = (await app.readUint(m.pool, K.calldata.balanceOf(m.pool, acct).data)) || 0n;
          bk = await app.readUint(ADDR.kpkr, K.calldata.balanceOf(ADDR.kpkr, acct).data);
          if (m.native) { var hb = await K.rpc("eth_getBalance", [acct, "latest"]); ba = BigInt(hb); }
          else ba = await app.readUint(m.token, K.calldata.balanceOf(m.token, acct).data);
        }
        if (my !== gen) return; /* the user switched pool while this was loading */
        res.a = r[0]; res.k = r[1]; res.supply = supply; mine = myShares; bals = { asset: ba, kpkr: bk };
      } catch (e) { return; }
      paint();
    }

    function fmtAsset(v, dp) { return K.fmt.units(v, 18, dp == null ? 4 : dp); }
    function pricePerUnit() { return res.a && res.a > 0n ? (res.k * P18) / res.a : null; } /* PKR (6dp) per 1 asset */

    function paint() {
      var m = M();
      setText("pp-l-asset", m.unit === "AVAX" ? "AVAX in the pool" : cap(m.unit) + " in the pool");
      setText("pp-res-asset", fmtAsset(res.a, 4));
      setText("pp-res-kpkr", app.fmt6(res.k, 0));
      var pr = pricePerUnit();
      setText("pp-price", pr ? "PKR " + K.fmt.units(pr, 6, 2) + " per " + one(m) : "Not started");
      if (!app.state.account) setText("pp-mine", "Connect a wallet");
      else if (mine === 0n) setText("pp-mine", "None yet");
      else { var pct = Number((mine * 1000000n) / res.supply) / 10000; setText("pp-mine", pct.toFixed(pct < 1 ? 3 : 2) + "%"); }
      var have = app.state.account ? "You have " + (bals.asset == null ? "n/a" : fmtAsset(bals.asset, 4)) + " " + m.unit + " and " + app.fmt6(bals.kpkr) + " PKR." : "Connect a wallet to see your balance.";
      setText("pp-swap-note", have); setText("pp-add-note", have);
      setText("pp-asset-note", m.note);
      fillKpkr(); previewSwap(); previewAdd(); previewRemove();
    }
    function cap(s) { return s.charAt(0).toUpperCase() + s.slice(1); }
    function one(m) { return m.native ? "AVAX" : m.name === "Gold" || m.name === "Silver" || m.name === "Platinum" ? "troy ounce" : "share"; }

    /* ---------- pick a pool ---------- */
    function pick(key) {
      cur = key; var m = M();
      var btns = document.querySelectorAll("#pp-picker button");
      for (var i = 0; i < btns.length; i++) btns[i].setAttribute("aria-pressed", String(btns[i].getAttribute("data-market") === key));
      setText("pp-title", m.pair);
      dir = m.native ? "sell" : "buy"; edited = false;
      res = { a: null, k: null, supply: null }; mine = 0n; bals = { asset: null, kpkr: null };
      syncDir();
      $("pp-add-asset").value = m.swapDef; $("pp-add-kpkr").value = ""; $("pp-rm-shares").value = "";
      setText("pp-add-asset-label", cap(m.unit) + " to add"); setText("pp-add-suffix", suffix(m));
      setText("pp-rm-asset-unit", m.unit);
      ["pp-res-asset", "pp-res-kpkr", "pp-price", "pp-mine"].forEach(function (id) { setText(id, "…"); });
      try { history.replaceState(null, "", "#" + key); } catch (e) {}
      readPool();
    }
    function suffix(m) { return m.native ? "AVAX" : m.name === "Gold" || m.name === "Silver" || m.name === "Platinum" ? "oz" : m.name; }
    var picker = $("pp-picker");
    picker.addEventListener("click", function (e) { var b = e.target.closest && e.target.closest("button[data-market]"); if (b) pick(b.getAttribute("data-market")); });

    /* ---------- tabs ---------- */
    function showTab(which) {
      tab = which;
      ["swap", "add", "remove"].forEach(function (t) {
        $("pp-" + t).hidden = t !== which;
        $("pp-tab-" + t).setAttribute("aria-pressed", String(t === which));
      });
    }
    on("pp-tab-swap", "click", function () { showTab("swap"); });
    on("pp-tab-add", "click", function () { showTab("add"); });
    on("pp-tab-remove", "click", function () { showTab("remove"); });

    /* ---------- swap ---------- */
    function inRes() { return dir === "sell" ? [res.a, res.k] : [res.k, res.a]; }
    function outFor(amt) {
      var r = inRes(); if (!r[0] || !r[1] || amt <= 0n) return 0n;
      var inFee = amt * 9970n;
      return (inFee * r[1]) / (r[0] * 10000n + inFee);
    }
    function amtDecimals() { return dir === "sell" ? 18 : 6; }
    function syncDir() {
      var m = M(), sell = dir === "sell";
      setText("pp-dir-sell", "Sell " + m.name); setText("pp-dir-buy", "Buy " + m.name);
      $("pp-dir-sell").setAttribute("aria-pressed", String(sell)); $("pp-dir-buy").setAttribute("aria-pressed", String(!sell));
      setText("pp-swap-label", sell ? cap(m.unit) + " to sell" : "PKR to spend");
      setText("pp-swap-suffix", sell ? suffix(m) : "PKR");
      setText("pp-swap-unit", sell ? "PKR, at least" : m.unit + ", at least");
      var pr = pricePerUnit();
      $("pp-swap-amount").value = sell ? m.swapDef : (pr ? K.fmt.units((BigInt(Math.round(Number(m.swapDef) * 1e6)) * pr) / P6, 6, 2).replace(/,/g, "") : "100");
      setText("pp-swap-submit", sell ? "Sell " + m.name + " for PKR" : "Buy " + m.name + " with PKR");
      previewSwap();
    }
    function previewSwap() {
      var amt = K.fmt.parse(val("pp-swap-amount"), amtDecimals()), out = outFor(amt), sell = dir === "sell";
      setText("pp-swap-out", sell ? K.fmt.units(out, 6, 2) : fmtAsset(out, 6));
      var rate = $("pp-swap-rate");
      if (!res.a || amt <= 0n || out <= 0n) { rate.textContent = "Enter an amount to see the rate."; return; }
      var mid = pricePerUnit();                                       /* PKR(6dp) per asset unit */
      var got = sell ? (out * P18) / amt : (amt * P18) / out;       /* PKR(6dp) per asset unit actually paid or received */
      var off = Number(((mid > got ? mid - got : got - mid) * 10000n) / (mid || 1n)) / 100;
      if (off > 25) { rate.textContent = "That is too big for the pool right now. Try a smaller amount."; return; }
      rate.textContent = (sell ? "You get " : "You pay ") + "PKR " + K.fmt.units(got, 6, 2) + " per " + one(M()) + ", " + off.toFixed(2) + "% away from the pool price (0.30% fee plus the size of your swap).";
    }
    on("pp-dir-sell", "click", function () { dir = "sell"; syncDir(); });
    on("pp-dir-buy", "click", function () { dir = "buy"; syncDir(); });
    on("pp-swap-amount", "input", previewSwap);
    on("pp-swap-max", "click", function () {
      var have = dir === "sell" ? bals.asset : bals.kpkr; if (have == null) return;
      if (dir === "sell" && M().native) have = have > 5n * 10n ** 16n ? have - 5n * 10n ** 16n : 0n; /* leave 0.05 AVAX for fees */
      $("pp-swap-amount").value = K.fmt.units(have, amtDecimals(), amtDecimals()).replace(/,/g, ""); previewSwap();
    });

    on("form-pp-swap", "submit", async function (e) {
      e.preventDefault();
      if (busy || !app.requireWallet()) return;
      busy = true;
      try {
        var m = M(), sell = dir === "sell", amt = K.fmt.parse(val("pp-swap-amount"), amtDecimals());
        if (amt <= 0n) return K.toast("Enter an amount to swap.", "error");
        var have = sell ? bals.asset : bals.kpkr;
        if (have != null && have < amt) return K.toast("You don't have that much to swap.", "error");
        var minOut = (outFor(amt) * (10000n - SLIP_BPS)) / 10000n;
        if (minOut <= 0n) return K.toast("That amount is too small to swap.", "error");
        if (m.native && sell) {
          await app.sendAndWait(K.calldata.avaxSwapIn(ADDR.avaxRouter, minOut, app.state.account, amt), "Sold AVAX for PKR");
        } else if (m.native) {
          await app.approveThen(ADDR.kpkr, ADDR.avaxRouter, amt, function () {
            return app.sendAndWait(K.calldata.avaxSwapOut(ADDR.avaxRouter, amt, minOut, app.state.account), "Bought AVAX with PKR");
          }, "kPKR");
        } else {
          var tokenIn = sell ? m.token : ADDR.kpkr;
          await app.approveThen(tokenIn, m.pool, amt, function () {
            return app.sendAndWait(K.calldata.poolSwap(m.pool, tokenIn, amt, minOut, app.state.account), sell ? "Sold " + m.name : "Bought " + m.name);
          }, sell ? m.name : "kPKR");
        }
        readPool();
      } catch (err) { K.toast(K.errorText(err), "error"); }
      finally { busy = false; }
    });

    /* ---------- add ---------- */
    function fillKpkr() {
      if (edited) return;
      var a = K.fmt.parse(val("pp-add-asset"), 18);
      $("pp-add-kpkr").value = (!res.a || res.a === 0n || a <= 0n) ? "" : K.fmt.units((a * res.k) / res.a, 6, 2).replace(/,/g, "");
    }
    function estShares(a, k) {
      if (!res.supply || res.supply === 0n || !res.a || !res.k) return 0n;
      var sa = (a * res.supply) / res.a, sk = (k * res.supply) / res.k;
      return sa < sk ? sa : sk;
    }
    function previewAdd() {
      var a = K.fmt.parse(val("pp-add-asset"), 18), k = K.fmt.parse(val("pp-add-kpkr"), 6);
      var est = a > 0n && k > 0n ? estShares(a, k) : 0n;
      if (!res.supply || est === 0n) return setText("pp-add-shares", "0%");
      var after = Number(((mine + est) * 1000000n) / (res.supply + est)) / 10000;
      setText("pp-add-shares", (after < 0.01 ? "<0.01" : after.toFixed(after < 1 ? 3 : 2)) + "%");
    }
    on("pp-add-asset", "input", function () { edited = false; fillKpkr(); previewAdd(); });
    on("pp-add-kpkr", "input", function () { edited = true; previewAdd(); });
    on("pp-add-max", "click", function () {
      if (bals.asset == null || !res.a) return;
      var a = bals.asset;
      if (M().native) a = a > 5n * 10n ** 16n ? a - 5n * 10n ** 16n : 0n;
      var k = (a * res.k) / res.a;
      if (bals.kpkr != null && k > bals.kpkr) a = (bals.kpkr * res.a) / res.k; /* limited by PKR */
      $("pp-add-asset").value = K.fmt.units(a, 18, 18).replace(/,/g, ""); edited = false; fillKpkr(); previewAdd();
    });
    on("form-pp-add", "submit", async function (e) {
      e.preventDefault();
      if (busy || !app.requireWallet()) return;
      busy = true;
      try {
        var m = M(), a = K.fmt.parse(val("pp-add-asset"), 18), k = K.fmt.parse(val("pp-add-kpkr"), 6);
        if (a <= 0n || k <= 0n) return K.toast("Enter both amounts.", "error");
        if (bals.asset != null && bals.asset < a) return K.toast("You don't have that much " + m.unit + ".", "error");
        if (bals.kpkr != null && bals.kpkr < k) return K.toast("You don't have that much PKR. Get some on the swap page first.", "error");
        var minShares = (estShares(a, k) * (10000n - SLIP_BPS)) / 10000n;
        if (m.native) {
          await app.approveThen(ADDR.kpkr, ADDR.avaxRouter, k, function () {
            return app.sendAndWait(K.calldata.avaxAdd(ADDR.avaxRouter, k, minShares, app.state.account, a), "Added to the pool");
          }, "kPKR");
        } else {
          await app.approveThen(m.token, m.pool, a, async function () {
            await app.approveThen(ADDR.kpkr, m.pool, k, function () {
              return app.sendAndWait(K.calldata.poolAdd(m.pool, a, k, minShares, app.state.account), "Added to the pool");
            }, "kPKR");
          }, m.name);
        }
        edited = false; readPool();
      } catch (err) { K.toast(K.errorText(err), "error"); }
      finally { busy = false; }
    });

    /* ---------- withdraw ---------- */
    function pctToShares() {
      var raw = (val("pp-rm-shares") || "").replace(/,/g, "").trim();
      if (!/^\d*\.?\d{0,2}$/.test(raw) || raw === "" || raw === ".") return 0n;
      var parts = raw.split("."), basis = BigInt(parts[0] || "0") * 100n + BigInt(((parts[1] || "") + "00").slice(0, 2)); /* percent x100 */
      if (basis > 10000n) basis = 10000n;
      return (mine * basis) / 10000n;
    }
    function previewRemove() {
      var s = pctToShares();
      if (!res.supply || s <= 0n) { setText("pp-rm-asset", "0"); setText("pp-rm-kpkr", "0"); return; }
      setText("pp-rm-asset", fmtAsset((s * res.a) / res.supply, 6));
      setText("pp-rm-kpkr", K.fmt.units((s * res.k) / res.supply, 6, 2));
    }
    on("pp-rm-shares", "input", previewRemove);
    on("pp-rm-max", "click", function () { $("pp-rm-shares").value = "100"; previewRemove(); });
    on("form-pp-remove", "submit", async function (e) {
      e.preventDefault();
      if (busy || !app.requireWallet()) return;
      busy = true;
      try {
        var m = M(), s = pctToShares();
        if (mine === 0n) return K.toast("You have nothing in this pool yet.", "error");
        if (s <= 0n) return K.toast("Enter how much of your share to take out, from 1 to 100.", "error");
        var a = (s * res.a) / res.supply, k = (s * res.k) / res.supply;
        var minA = (a * (10000n - SLIP_BPS)) / 10000n, minK = (k * (10000n - SLIP_BPS)) / 10000n;
        if (m.native) {
          await app.approveThen(m.pool, ADDR.avaxRouter, s, function () {
            return app.sendAndWait(K.calldata.avaxRemove(ADDR.avaxRouter, s, minA, minK, app.state.account), "Withdrawn");
          }, "pool shares");
        } else {
          await app.sendAndWait(K.calldata.poolRemove(m.pool, s, minA, minK, app.state.account), "Withdrawn");
        }
        $("pp-rm-shares").value = ""; readPool();
      } catch (err) { K.toast(K.errorText(err), "error"); }
      finally { busy = false; }
    });

    window.addEventListener("kerb:wallet", function () { setTimeout(readPool, 400); });
    setInterval(readPool, 15000);

    var start = (location.hash || "").replace(/^#/, "").split("#").pop();
    pick(MARKETS[start] ? start : "avax");
  }
  if (K.app) init(); else window.addEventListener("kerb:app-ready", init);
})();
