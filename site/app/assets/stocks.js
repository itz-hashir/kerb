/* Stocks page: buy or sell the OGDC tracker through the hourly auction (market 2). */
(function () {
  "use strict";
  var K = window.Kerb;
  if (!K) return;
  var ADDR = K.config.ADDR, MARKET = 2, AP_ROLE = 8n, SELL = 1, BUY = 0;
  var dir = "buy", app = null, busy = false;

  function init() {
    app = K.app; if (!app || !app.$("form-stock")) return;
    var $ = app.$, on = app.on, val = app.val, setText = app.setText;

    function bal() { return (app.state.balances) || {}; }
    function syncDir() {
      var buy = dir === "buy";
      $("stock-dir-buy").setAttribute("aria-pressed", String(buy));
      $("stock-dir-sell").setAttribute("aria-pressed", String(!buy));
      setText("stock-amount-label", buy ? "PKR to spend" : "Shares to sell");
      setText("stock-amount-suffix", buy ? "PKR" : "OGDC");
      setText("stock-limit-label", buy ? "Highest price you will pay (PKR per share)" : "Lowest price you will take (PKR per share)");
      setText("stock-estimate-unit", buy ? "OGDC shares, at least" : "PKR, at least");
      setText("stock-submit", buy ? "Place buy order" : "Place sell order");
      setText("stock-note", buy
        ? "Your order joins this hour's auction. Everyone trades at one fair price. If nobody takes the other side, you get everything back."
        : "Your shares join this hour's auction. Everyone trades at one fair price. If nobody takes the other side, you get everything back.");
      $("stock-amount").value = buy ? "1000" : "1";
      if (market && !edited) { $("stock-limit").value = K.fmt.units(market.price, 8, 2).replace(/,/g, ""); }
      balNote(); estimate();
    }
    function enough() {
      var b = bal(); if (!app.state.account) return true;
      var amt = K.fmt.parse(val("stock-amount"), dir === "buy" ? 6 : 18), have = dir === "buy" ? b.kpkr : b.psx;
      return have == null || amt <= have;
    }
    function balNote() {
      if (!app.state.account) return setText("stock-balance-note", "Connect a wallet to see your balance.");
      var b = bal();
      setText("stock-balance-note", dir === "buy"
        ? "You have " + app.fmt6(b.kpkr) + " PKR." + (enough() ? "" : " That is not enough. Get PKR on the swap page first.")
        : "You have " + app.fmt18(b.psx, 4) + " OGDC shares." + (enough() ? "" : " That is more than you hold."));
    }
    function estimate() {
      var amt = K.fmt.parse(val("stock-amount"), dir === "buy" ? 6 : 18);
      var lim = K.fmt.parse(val("stock-limit"), 6);
      if (amt <= 0n || lim <= 0n) return setText("stock-estimate", "0");
      if (dir === "buy") setText("stock-estimate", K.fmt.units((amt * 10n ** 18n) / lim, 18, 4)); /* 6dp rupees / 6dp price -> 18dp shares */
      else setText("stock-estimate", K.fmt.units((amt * lim) / 10n ** 18n, 6, 2));
    }

    on("stock-dir-buy", "click", function () { dir = "buy"; syncDir(); });
    on("stock-dir-sell", "click", function () { dir = "sell"; syncDir(); });
    on("stock-amount", "input", function () { estimate(); balNote(); });
    on("stock-limit", "input", estimate);
    on("stock-max", "click", function () {
      var b = bal(), v = dir === "buy" ? b.kpkr : b.psx;
      if (v == null) return;
      $("stock-amount").value = K.fmt.units(v, dir === "buy" ? 6 : 18, dir === "buy" ? 2 : 6).replace(/,/g, "");
      estimate();
    });

    on("form-stock", "submit", async function (e) {
      e.preventDefault();
      if (busy || !app.requireWallet()) return;
      busy = true;
      try {
        var buy = dir === "buy";
        var amt = K.fmt.parse(val("stock-amount"), buy ? 6 : 18);
        var lim = K.fmt.parse(val("stock-limit"), 6);
        if (amt <= 0n) return K.toast(buy ? "Enter how many PKR to spend." : "Enter how many shares to sell.", "error");
        if (lim <= 0n) return K.toast("Enter a price per share.", "error");
        var token = buy ? ADDR.kpkr : ADDR.psxTracker;
        var have = buy ? bal().kpkr : bal().psx;
        if (have != null && have < amt) return K.toast(buy ? "You don't have that many PKR. Get some on the swap page first." : "You don't hold that many shares.", "error");
        await app.ensureRoundOpen(MARKET);
        await app.approveThen(token, ADDR.batchFx, amt, function () {
          return app.sendAndWait(K.calldata.submitOrder(ADDR.batchFx, MARKET, buy ? BUY : SELL, amt, lim), "Order placed");
        }, buy ? "kPKR" : "xOGDC");
        loadOrders();
      } catch (err) { K.toast(K.errorText(err), "error"); }
      finally { busy = false; }
    });

    /* ---- your orders ---- */
    async function word(hex, i) { return BigInt("0x" + hex.slice(2 + i * 64, 2 + (i + 1) * 64)); }
    async function loadOrders() {
      var acct = app.state.account, wrap = $("stock-orders-wrap"), list = $("stock-orders");
      if (!acct) { wrap.hidden = true; return; }
      try {
        var cur = await app.readUint(ADDR.batchFx, K.calldata.currentEpoch(ADDR.batchFx, MARKET).data);
        if (cur == null) return;
        var items = [], me = acct.toLowerCase();
        for (var ep = cur; ep >= 0n && ep > cur - 6n; ep--) {
          var n = await app.readUint(ADDR.batchFx, K.calldata.orderCount(ADDR.batchFx, MARKET, ep).data);
          var st = await K.ethCall(ADDR.batchFx, K.calldata.settlementOf(ADDR.batchFx, MARKET, ep).data);
          var settled = (await word(st, 0)) === 1n, price = await word(st, 1);
          for (var i = 0n; i < (n || 0n) && i < 128n; i++) {
            var o = await K.ethCall(ADDR.batchFx, K.calldata.getOrder(ADDR.batchFx, MARKET, ep, i).data);
            if (("0x" + o.slice(26, 66)).toLowerCase() !== me) continue;
            items.push({ ep: ep, id: i, sell: (await word(o, 1)) === 1n, amt: await word(o, 2), lim: await word(o, 3), claimed: (await word(o, 4)) === 1n, settled: settled, price: price });
          }
        }
        list.textContent = "";
        items.slice(0, 8).forEach(function (it) {
          var li = document.createElement("li"); li.className = "stock-order";
          var what = it.sell ? "Sell " + K.fmt.units(it.amt, 18, 4) + " OGDC" : "Buy with " + K.fmt.units(it.amt, 6, 2) + " PKR";
          var state = it.claimed ? "Collected" : it.settled ? "Ready to collect" : "Waiting for the hour to close";
          var span = document.createElement("span"); span.textContent = what + ". " + state + ".";
          li.appendChild(span);
          if (it.settled && !it.claimed) {
            var b = document.createElement("button"); b.type = "button"; b.className = "btn btn--ghost btn--sm"; b.textContent = "Collect";
            b.addEventListener("click", async function () {
              if (!app.requireWallet()) return;
              try { await app.sendAndWait(K.calldata.claim(ADDR.batchFx, MARKET, it.ep, it.id), "Collected"); loadOrders(); }
              catch (err) { K.toast(K.errorText(err), "error"); }
            });
            li.appendChild(b);
          }
          list.appendChild(li);
        });
        wrap.hidden = items.length === 0;
      } catch (e) { /* reads are best effort */ }
    }

    /* ---- desk (issuer role only) ---- */
    async function loadDesk() {
      var acct = app.state.account, panel = $("desk-panel");
      if (!acct) { panel.hidden = true; return; }
      var roles = await app.readUint(ADDR.psxTracker, K.calldata.rolesOf(ADDR.psxTracker, acct).data);
      panel.hidden = !(roles != null && (roles & AP_ROLE) === AP_ROLE);
    }
    on("form-desk", "submit", async function (e) {
      e.preventDefault(); if (!app.requireWallet()) return;
      try {
        var sh = K.fmt.parse(val("desk-amount"), 18);
        if (sh <= 0n) return K.toast("Enter how many shares to issue.", "error");
        var to = (val("desk-to") || "").trim() || app.state.account;
        await app.sendAndWait(K.calldata.mintShares(ADDR.psxTracker, to, sh), "Shares issued");
      } catch (err) { K.toast(K.errorText(err), "error"); }
    });
    on("desk-redeem", "click", async function () {
      if (!app.requireWallet()) return;
      try {
        var sh = K.fmt.parse(val("desk-amount"), 18);
        if (sh <= 0n) return K.toast("Enter how many shares to take back.", "error");
        var from = (val("desk-to") || "").trim() || app.state.account;
        await app.sendAndWait(K.calldata.redeemShares(ADDR.psxTracker, from, sh), "Shares taken back");
      } catch (err) { K.toast(K.errorText(err), "error"); }
    });

    var market = null;
    async function loadPrice() {
      var f = await K.read.psxPrice();
      if (!f) { setText("psx-price", "Not available"); setText("psx-price-at", "No price posted yet"); return; }
      market = f;
      var p = K.fmt.units(f.price, 8, 2);
      setText("psx-price", "PKR " + p + " per share");
      var days = Math.floor((Date.now() / 1000 - f.at) / 86400);
      var when = new Date(f.at * 1000).toLocaleString("en-GB", { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit", timeZone: "Asia/Karachi" }) + " PKT";
      setText("psx-price-at", days >= 4 ? when + ". Out of date." : when);
      if (!edited) { var lim = $("stock-limit"); lim.value = p.replace(/,/g, ""); estimate(); }
    }
    var edited = false;
    on("stock-limit", "input", function () { edited = true; });
    function tick() { balNote(); estimate(); loadOrders(); loadDesk(); loadPrice(); }
    window.addEventListener("kerb:wallet", function () { setTimeout(tick, 400); });
    setInterval(tick, 15000);
    syncDir(); setTimeout(tick, 1200);
  }
  if (K.app) init(); else window.addEventListener("kerb:app-ready", init);
})();
