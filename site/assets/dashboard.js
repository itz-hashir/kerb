/* ==========================================================================
   Kerb dashboard wiring — dashboard.js
   Binds the static dashboard.html to the Kerb contracts on Avalanche Fuji
   through the window.Kerb API (app.js, loaded first with `defer`).

   Reads use Kerb.ethCall, which falls back to the public Fuji RPC when no
   wallet is connected, so a read-only visitor still sees live data. Writes
   go through the wallet only (Kerb.send + Kerb.waitForReceipt).
   ========================================================================== */
(function () {
  "use strict";

  if (typeof window === "undefined" || !window.Kerb) return;

  var K = window.Kerb;
  var ADDR = K.config.ADDR;
  var SEL = K.config.SEL;
  var CHAIN = K.config.chain;

  /* Live Fuji WAVAX (BatchFX market 1 token A). */
  var WAVAX = "0xd00ae08403B9bbb9124bB305C09058E32C39A48c";

  /* BatchFX market layout from script/Deploy.s.sol:
     0 = USDT/kPKR, 1 = WAVAX/kPKR, 2 = xOGDC(PSX)/kPKR.
     tokenA is the paid asset on a SellA order; kPKR (tokenB) is paid on BuyA.
     BatchFX limitPrice is tokenB base units per 1e18 tokenA base units, so a
     whole-token price P (kPKR per 1 tokenA) is encoded as P * 10^priceDp with
     priceDp = 18 + decimalsB(6) - decimalsA = 24 - decimalsA. */
  var MARKETS = [
    { id: 0, tokenA: ADDR.usdt, symbolA: "USDT", decimalsA: 6, priceDp: 18 },
    { id: 1, tokenA: WAVAX, symbolA: "WAVAX", decimalsA: 18, priceDp: 6 },
    { id: 2, tokenA: ADDR.psxTracker, symbolA: "xOGDC", decimalsA: 18, priceDp: 6 }
  ];

  var AVAX_MARKET = 1;

  /* ------------------------------------------------------------------------
     DOM helpers
     ------------------------------------------------------------------------ */
  function $(id) { return document.getElementById(id); }
  function setText(id, text) { var el = $(id); if (el) el.textContent = text; }
  function setHidden(id, hidden) { var el = $(id); if (el) el.hidden = !!hidden; }
  function on(id, ev, fn) { var el = $(id); if (el) el.addEventListener(ev, fn); }
  function val(id) { var el = $(id); return el ? el.value : ""; }

  function fmt6(v, dp) { return v == null ? "—" : K.fmt.units(v, 6, dp == null ? 2 : dp); }
  function fmt18(v, dp) { return v == null ? "—" : K.fmt.units(v, 18, dp == null ? 4 : dp); }

  /* ------------------------------------------------------------------------
     State
     ------------------------------------------------------------------------ */
  var state = {
    account: null,
    chainId: null,
    price: null,     /* oracle price, 1e8 */
    fees: null,      /* { tin, tout } bps */
    balances: {},    /* kpkr, usdt, avax, wavax, shares, psx (BigInt) */
    pool: {},
    credit: {},
    countdownTimer: null,
    batchDeadline: null
  };

  function onFuji() { return state.account && Number(state.chainId) === CHAIN.id; }

  /* ------------------------------------------------------------------------
     Low-level reads not covered by Kerb.read
     ------------------------------------------------------------------------ */
  async function readUint(to, data) {
    try { return await K.readUint(to, data); } catch (e) { return null; }
  }
  function balanceOf(token, owner) { return readUint(token, K.calldata.balanceOf(token, owner).data); }
  function allowance(token, owner, spender) { return readUint(token, K.calldata.allowance(token, owner, spender).data); }

  async function nativeBalance(owner) {
    try {
      var hex = await K.ethCall ? null : null; /* placeholder guard */
      return K.hexToBigInt(await rpcGetBalance(owner));
    } catch (e) { return null; }
  }
  async function rpcGetBalance(owner) {
    /* eth_getBalance via the same provider/public-RPC routing as reads. */
    var p = K.wallet.provider && K.wallet.provider();
    if (p && Number(state.chainId) === CHAIN.id) {
      return p.request({ method: "eth_getBalance", params: [owner, "latest"] });
    }
    var res = await fetch(CHAIN.rpc, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: Date.now(), method: "eth_getBalance", params: [owner, "latest"] })
    });
    var body = await res.json();
    if (body.error) throw new Error(body.error.message || "RPC error");
    return body.result;
  }

  /* ------------------------------------------------------------------------
     Wallet lifecycle
     ------------------------------------------------------------------------ */
  function renderWallet() {
    var configured = K.config.anyConfigured();
    setHidden("banner-deploy", configured);

    if (!state.account) {
      setText("wallet-account", "No wallet connected");
      setText("wallet-network", "Reads run on the public Fuji RPC. Connect a wallet to transact.");
      setText("addr-badge", "read-only");
      setHidden("banner-network", true);
      setHidden("switch-fuji", true);
      return;
    }
    setText("wallet-account", K.fmt.addr(state.account));
    var fuji = Number(state.chainId) === CHAIN.id;
    setText("wallet-network", fuji ? "Avalanche Fuji (43113)" : "Wrong network — chain " + state.chainId);
    setText("addr-badge", fuji ? "connected" : "wrong network");
    setHidden("banner-network", fuji);
    setHidden("switch-fuji", fuji);
  }

  async function connect() {
    try {
      var r = await K.wallet.connect();
      state.account = r.account;
      state.chainId = r.chainId;
      renderWallet();
      refresh();
    } catch (e) {
      K.toast(K.errorText(e), "error");
    }
  }

  /* ------------------------------------------------------------------------
     Reads — shared panel (always runs, wallet or not)
     ------------------------------------------------------------------------ */
  async function readShared() {
    var price = await K.read.oraclePrice();
    state.price = price;
    var fees = await K.read.pegFees().catch(function () { return null; });
    state.fees = fees;

    /* Peg rate + fees */
    if (price != null) {
      var rate = K.quote.effectiveRate(price);
      setText("sell-rate", rate + " PKR/USD");
      setText("buy-rate", rate + " PKR/USD");
    }
    if (fees) {
      setText("sell-fee-bps", fees.tin + " bps");
      setText("buy-fee-bps", fees.tout + " bps");
      setText("pool-fee-badge", "fee " + fees.tin + " bps"); /* overwritten below with pool feeBps */
    }

    /* Oracle age */
    var updatedAt = await K.read.oracleUpdatedAt().catch(function () { return null; });
    if (updatedAt != null) {
      var age = Math.max(0, Math.floor(Date.now() / 1000) - Number(updatedAt));
      setText("sell-age", age + "s ago");
      setText("buy-age", age + "s ago");
    }

    /* Peg inventory: inventory() -> (kpkrBalance, usdtBalance), two 32-byte words */
    var inv = await K.ethCall(ADDR.pegModule, SEL.inventory).catch(function () { return null; });
    if (inv && inv.length >= 2 + 128) {
      var kpkrInv = K.hexToBigInt("0x" + inv.slice(2, 66));
      var usdtInv = K.hexToBigInt("0x" + inv.slice(66, 130));
      setText("sell-inv", fmt6(kpkrInv) + " kPKR");
      setText("buy-inv", fmt6(usdtInv) + " USDT");
    }

    /* kPKR supply (balances panel context) */
    var supply = await K.read.kpkrSupply();
    if (supply != null) setText("psx-supply", fmt6(supply) + " kPKR supply");

    await readPool();
    await readBatch();
    await readPsx();

    updateQuotes();
  }

  async function readPool() {
    var totalAssets = await readUint(ADDR.advancePool, SEL.totalAssets);
    var totalOut = await readUint(ADDR.advancePool, SEL.totalOutstanding);
    var idle = await readUint(ADDR.advancePool, SEL.idleLiquidity);
    var feeBps = await readUint(ADDR.advancePool, SEL.feeBps);
    state.pool = { totalAssets: totalAssets, totalOut: totalOut, idle: idle, feeBps: feeBps };

    if (totalAssets != null) setText("pool-total-assets", fmt6(totalAssets) + " kPKR");
    if (totalOut != null) setText("pool-total-outstanding", fmt6(totalOut) + " kPKR");
    if (idle != null) setText("pool-idle", fmt6(idle) + " kPKR");
    if (feeBps != null) {
      setText("pool-fee-badge", "fee " + feeBps + " bps");
      setText("credit-fee-badge", "fee " + feeBps + " bps");
      setText("fl-fee", feeBps + " bps of each draw");
    }
    if (totalAssets != null && idle != null && totalAssets > 0n) {
      var pct = Number((idle * 10000n) / totalAssets) / 100;
      var fill = $("pool-meter-fill");
      if (fill) fill.style.width = Math.min(100, pct) + "%";
      setText("pool-meter-label", pct.toFixed(1) + "% idle");
    }
  }

  async function readBatch() {
    var marketId = Number(val("batch-market") || "0");
    var epoch = await readUint(ADDR.batchFx, K.calldata.currentEpoch(ADDR.batchFx, marketId).data);
    var tts = await readUint(ADDR.batchFx, K.calldata.timeToSettle(ADDR.batchFx, marketId).data);
    var orders = epoch == null ? null : await readUint(ADDR.batchFx, K.calldata.orderCount(ADDR.batchFx, marketId, epoch).data);

    if (epoch != null) setText("batch-epoch", epoch.toString());
    if (orders != null) setText("batch-orders", orders.toString());

    if (tts != null) {
      state.batchDeadline = Math.floor(Date.now() / 1000) + Number(tts);
      startCountdown();
      var settleBtn = $("batch-settle");
      if (settleBtn) settleBtn.disabled = Number(tts) > 0 || !onFuji();
      setText("batch-state", Number(tts) > 0 ? "collecting orders" : "ready to settle");
    }
  }

  function startCountdown() {
    clearInterval(state.countdownTimer);
    function tick() {
      if (state.batchDeadline == null) return;
      var left = Math.max(0, state.batchDeadline - Math.floor(Date.now() / 1000));
      var m = Math.floor(left / 60), s = left % 60;
      setText("batch-countdown", (m < 10 ? "0" : "") + m + ":" + (s < 10 ? "0" : "") + s);
      if (left === 0) {
        var btn = $("batch-settle");
        if (btn) btn.disabled = !onFuji();
        setText("batch-state", "ready to settle");
      }
    }
    tick();
    state.countdownTimer = setInterval(tick, 1000);
  }

  async function readPsx() {
    var mult = await K.read.psxMultiplier();
    var reserve = await readUint(ADDR.psxTracker, SEL.attestedReserve);
    var supply = await readUint(ADDR.psxTracker, SEL.totalSupply);
    if (mult != null) setText("psx-multiplier", K.fmt.units(mult, 18, 4) + "x");
    if (reserve != null) setText("psx-reserve", fmt6(reserve) + " kPKR");
    if (supply != null) setText("psx-supply", fmt18(supply) + " xOGDC");
  }

  /* ------------------------------------------------------------------------
     Reads — account specific (require an address)
     ------------------------------------------------------------------------ */
  async function readAccount() {
    if (!state.account) {
      ["bal-kpkr", "bal-usdt", "bal-avax", "bal-xogdc", "bal-shares", "sell-balance", "buy-balance",
       "sell-allowance", "buy-allowance", "avax-balance", "fl-credit", "fl-outstanding",
       "fl-available", "repay-outstanding", "redeem-value", "psx-balance"].forEach(function (id) {
        setText(id, "—");
      });
      setText("bal-shares-sub", "Connect a wallet");
      return;
    }
    var a = state.account;
    var kpkr = await balanceOf(ADDR.kpkr, a);
    var usdt = await balanceOf(ADDR.usdt, a);
    var psx = await balanceOf(ADDR.psxTracker, a);
    var wavax = await balanceOf(WAVAX, a);
    var shares = await balanceOf(ADDR.advancePool, a);
    var avax = await nativeBalance(a);
    state.balances = { kpkr: kpkr, usdt: usdt, psx: psx, wavax: wavax, shares: shares, avax: avax };

    setText("bal-kpkr", fmt6(kpkr));
    setText("bal-usdt", fmt6(usdt));
    setText("bal-avax", fmt18(avax));
    setText("bal-xogdc", fmt18(psx));
    setText("bal-shares", fmt6(shares));
    setText("psx-balance", fmt18(psx) + " xOGDC");

    setText("sell-balance", fmt6(usdt));
    setText("buy-balance", fmt6(kpkr));
    setText("avax-balance", fmt18(avax));

    var sellAllow = await allowance(ADDR.usdt, a, ADDR.pegModule);
    var buyAllow = await allowance(ADDR.kpkr, a, ADDR.pegModule);
    setText("sell-allowance", fmt6(sellAllow));
    setText("buy-allowance", fmt6(buyAllow));

    /* Share value */
    if (shares != null && shares > 0n) {
      var assets = await readUint(ADDR.advancePool, K.calldata.convertToAssets(ADDR.advancePool, shares).data);
      if (assets != null) {
        setText("bal-shares-sub", "Asset value " + fmt6(assets) + " kPKR");
        setText("redeem-value", fmt6(assets));
      }
    } else {
      setText("bal-shares-sub", "Asset value 0 kPKR");
      setText("redeem-value", "0");
    }

    /* Freelancer credit */
    var credit = await K.read.creditLine(a);
    var outstanding = await K.read.outstanding(a);
    var available = await K.read.availableCredit(a);
    state.credit = { credit: credit, outstanding: outstanding, available: available };
    setText("fl-credit", fmt6(credit));
    setText("fl-outstanding", fmt6(outstanding));
    setText("fl-available", fmt6(available));
    setText("repay-outstanding", fmt6(outstanding));
  }

  /* ------------------------------------------------------------------------
     Peg quotes (live, local math)
     ------------------------------------------------------------------------ */
  function updateQuotes() {
    if (state.price == null || !state.fees) return;
    var sellIn = K.fmt.parse(val("sell-amount"), 6);
    var buyIn = K.fmt.parse(val("buy-amount"), 6);
    var sellQ = K.quote.sellUsdt(sellIn, state.price, state.fees.tin);
    var buyQ = K.quote.buyUsdt(buyIn, state.price, state.fees.tout);
    setText("sell-out", fmt6(sellQ.out));
    setText("sell-fee", fmt6(sellQ.fee) + " kPKR");
    setText("buy-out", fmt6(buyQ.out));
    setText("buy-fee", fmt6(buyQ.fee) + " USDT");
  }

  /* ------------------------------------------------------------------------
     Peg tab toggle
     ------------------------------------------------------------------------ */
  function selectPegTab(which) {
    var sell = which === "sell";
    setHidden("peg-panel-sell", !sell);
    setHidden("peg-panel-buy", sell);
    var ts = $("peg-tab-sell"), tb = $("peg-tab-buy");
    if (ts) { ts.setAttribute("aria-selected", String(sell)); ts.tabIndex = sell ? 0 : -1; }
    if (tb) { tb.setAttribute("aria-selected", String(!sell)); tb.tabIndex = sell ? -1 : 0; }
  }

  /* ------------------------------------------------------------------------
     Write helpers
     ------------------------------------------------------------------------ */
  function requireWallet() {
    if (!onFuji()) {
      K.toast(state.account ? "Switch your wallet to Avalanche Fuji." : "Connect a wallet first.", "error");
      return false;
    }
    return true;
  }

  function statusLink(hash) {
    var link = $("app-status-link");
    if (link) {
      link.href = CHAIN.explorer + "/tx/" + hash;
      link.hidden = false;
    }
    setText("app-status-text", "Submitted " + K.fmt.addr(hash) + " — waiting for confirmation…");
  }

  async function sendAndWait(tx, label) {
    var hash = await K.send(tx);
    statusLink(hash);
    await K.waitForReceipt(hash);
    K.toast(label + " confirmed.");
    setText("app-status-text", label + " confirmed.");
    await refresh();
  }

  /* approveThen — ensures `spender` is allowed to pull `amount` of `token`, then runs action() */
  async function approveThen(token, spender, amount, action, label) {
    var current = await allowance(token, spender, state.account);
    if (current == null || current < amount) {
      K.toast("Approving " + label + "…");
      var aHash = await K.send(K.calldata.approve(token, spender, amount));
      statusLink(aHash);
      await K.waitForReceipt(aHash);
    }
    return action();
  }

  /* ------------------------------------------------------------------------
     Form submit handlers
     ------------------------------------------------------------------------ */
  function wireSell() {
    on("form-sell", "submit", async function (e) {
      e.preventDefault();
      if (!requireWallet()) return;
      try {
        var amt = K.fmt.parse(val("sell-amount"), 6);
        if (amt <= 0n) return K.toast("Enter a USDT amount.", "error");
        await approveThen(ADDR.usdt, ADDR.pegModule, amt, function () {
          return sendAndWait(K.calldata.sellUsdt(ADDR.pegModule, amt, state.account), "Sell USDT");
        }, "USDT");
      } catch (err) { K.toast(K.errorText(err), "error"); }
    });
  }

  function wireBuy() {
    on("form-buy", "submit", async function (e) {
      e.preventDefault();
      if (!requireWallet()) return;
      try {
        var amt = K.fmt.parse(val("buy-amount"), 6);
        if (amt <= 0n) return K.toast("Enter a kPKR amount.", "error");
        await approveThen(ADDR.kpkr, ADDR.pegModule, amt, function () {
          return sendAndWait(K.calldata.buyUsdt(ADDR.pegModule, amt, state.account), "Buy USDT");
        }, "kPKR");
      } catch (err) { K.toast(K.errorText(err), "error"); }
    });
  }

  function marketOf(id) { return MARKETS[id] || MARKETS[0]; }

  /* Oracle-derived limit for a market, as a whole-token kPKR-per-tokenA string.
     The USD/PKR oracle (1e8) prices market 0 directly (USDT ~ USD); there is no
     on-chain feed for WAVAX or xOGDC, so those return null and the user must
     type a limit rather than inherit another market's. */
  function oracleLimit(m, fallback) {
    if (m.id !== 0) return null;
    if (state.price == null) return fallback == null ? null : fallback;
    return K.fmt.units(state.price, 8, 8);
  }

  /* Market 1 SellA pulls the WAVAX ERC20, not native AVAX: wrap the shortfall
     first with WAVAX.deposit() so a wallet with only AVAX does not revert. */
  var WAVAX_DEPOSIT = "0xd0e30db0";
  async function wrapWavaxShortfall(need) {
    var have = await balanceOf(WAVAX, state.account);
    if (have == null || have >= need) return;
    var shortfall = need - have;
    K.toast("Wrapping " + fmt18(shortfall) + " AVAX to WAVAX…");
    var hash = await K.send({ to: WAVAX, data: WAVAX_DEPOSIT, value: "0x" + shortfall.toString(16) });
    statusLink(hash);
    await K.waitForReceipt(hash);
    setText("app-status-text", "Wrapped " + fmt18(shortfall) + " AVAX to WAVAX.");
  }

  function wireOrder() {
    var limitInput = $("batch-limit");
    var fileLimitDefault = limitInput ? limitInput.value : "";

    function syncLimitWad() {
      var m = marketOf(Number(val("batch-market") || "0"));
      var limit = K.fmt.parse(val("batch-limit"), m.priceDp);
      setText("batch-limit-wad", "scaled " + limit.toString() + " (1e" + m.priceDp + ")");
    }

    /* Keep the suffix + pay note in sync with market/side selection. */
    function syncOrder() {
      var mId = Number(val("batch-market") || "0");
      var side = Number(val("batch-side") || "1"); /* 1 = SellA */
      var m = marketOf(mId);
      var payToken = side === 1 ? m.symbolA : "kPKR";
      setText("batch-amount-suffix", payToken);
      setText("batch-pay-note", "You pay " + payToken + ". Approval to BatchFX is requested first.");
      setText("batch-market-note", "Token A is " + m.symbolA + " (" + m.decimalsA + " dp). The limit price is kPKR per 1 "
        + m.symbolA + ", scaled by 1e" + m.priceDp + ".");
      syncLimitWad();
      readBatch();
    }
    on("batch-market", "change", function () {
      var m = marketOf(Number(val("batch-market") || "0"));
      var def = oracleLimit(m, fileLimitDefault);
      if (limitInput) limitInput.value = def == null ? "" : def;
      syncOrder();
    });
    on("batch-side", "change", syncOrder);
    on("batch-limit", "input", syncLimitWad);
    syncOrder();

    on("form-order", "submit", async function (e) {
      e.preventDefault();
      if (!requireWallet()) return;
      try {
        var mId = Number(val("batch-market") || "0");
        var side = Number(val("batch-side") || "1");
        var m = marketOf(mId);
        var payToken = side === 1 ? m.tokenA : ADDR.kpkr;
        var payDecimals = side === 1 ? m.decimalsA : 6;
        var amt = K.fmt.parse(val("batch-amount"), payDecimals);
        var limit = K.fmt.parse(val("batch-limit"), m.priceDp);
        if (amt <= 0n) return K.toast("Enter an order amount.", "error");
        if (mId === AVAX_MARKET && side === 1) await wrapWavaxShortfall(amt);
        await approveThen(payToken, ADDR.batchFx, amt, function () {
          return sendAndWait(K.calldata.submitOrder(ADDR.batchFx, mId, side, amt, limit), "Submit order");
        }, side === 1 ? m.symbolA : "kPKR");
      } catch (err) { K.toast(K.errorText(err), "error"); }
    });

    on("batch-settle", "click", async function () {
      if (!requireWallet()) return;
      try {
        var mId = Number(val("batch-market") || "0");
        await sendAndWait(K.calldata.settle(ADDR.batchFx, mId), "Settle epoch");
      } catch (err) { K.toast(K.errorText(err), "error"); }
    });
  }

  function wireClaim() {
    on("form-claim", "submit", async function (e) {
      e.preventDefault();
      if (!requireWallet()) return;
      try {
        var mId = Number(val("batch-market") || "0");
        var epoch = BigInt(val("claim-epoch") || "0");
        var order = BigInt(val("claim-order") || "0");
        await sendAndWait(K.calldata.claim(ADDR.batchFx, mId, epoch, order), "Claim fill");
      } catch (err) { K.toast(K.errorText(err), "error"); }
    });
  }

  function wireAvax() {
    var dir = "in"; /* in = AVAX->kPKR (swapAvaxIn), out = kPKR->AVAX (swapAvaxOut) */
    var priceDp = marketOf(AVAX_MARKET).priceDp; /* 6: 18-dp WAVAX vs 6-dp kPKR */
    function syncDir() {
      var inBtn = $("avax-dir-in"), outBtn = $("avax-dir-out");
      if (inBtn) inBtn.setAttribute("aria-pressed", String(dir === "in"));
      if (outBtn) outBtn.setAttribute("aria-pressed", String(dir === "out"));
      setText("avax-amount-label", dir === "in" ? "AVAX to sell" : "kPKR to sell");
      setText("avax-amount-suffix", dir === "in" ? "AVAX" : "kPKR");
      setText("avax-estimate-unit", dir === "in" ? "kPKR at your limit" : "AVAX at your limit");
      setText("avax-pay-note", dir === "in"
        ? "Wraps your AVAX to WAVAX and submits a SellA order on market 1. A ticket id is returned; nothing is paid until the batch settles."
        : "Approves kPKR to the router, then submits a BuyA order on market 1. Claim the ticket after settlement.");
      setText("avax-submit", dir === "in" ? "Swap AVAX into the batch" : "Swap kPKR into the batch");
      updateAvaxEstimate();
    }
    function updateAvaxEstimate() {
      var limit = K.fmt.parse(val("avax-limit"), priceDp);
      setText("avax-limit-wad", "scaled " + limit.toString() + " (1e" + priceDp + ")");
      /* limit is kPKR base units per 1e18 WAVAX base units; amt is AVAX wei
         (dir in) or kPKR base units (dir out). */
      var amt = K.fmt.parse(val("avax-amount"), dir === "in" ? 18 : 6);
      if (dir === "in") {
        var est = (amt * limit) / (10n ** 18n);
        setText("avax-estimate", fmt6(est));
      } else {
        var estAvax = limit > 0n ? (amt * (10n ** 18n)) / limit : 0n;
        setText("avax-estimate", fmt18(estAvax));
      }
    }
    on("avax-dir-in", "click", function () { dir = "in"; syncDir(); });
    on("avax-dir-out", "click", function () { dir = "out"; syncDir(); });
    on("avax-amount", "input", updateAvaxEstimate);
    on("avax-limit", "input", updateAvaxEstimate);
    syncDir();

    on("form-avax", "submit", async function (e) {
      e.preventDefault();
      if (!requireWallet()) return;
      try {
        var limit = K.fmt.parse(val("avax-limit"), priceDp);
        if (dir === "in") {
          var avaxWei = K.fmt.parse(val("avax-amount"), 18);
          if (avaxWei <= 0n) return K.toast("Enter an AVAX amount.", "error");
          var tx = K.calldata.swapAvaxIn(ADDR.router, AVAX_MARKET, limit, avaxWei);
          tx.value = "0x" + avaxWei.toString(16);
          await sendAndWait(tx, "Swap AVAX in");
        } else {
          var kpkrIn = K.fmt.parse(val("avax-amount"), 6);
          if (kpkrIn <= 0n) return K.toast("Enter a kPKR amount.", "error");
          await approveThen(ADDR.kpkr, ADDR.router, kpkrIn, function () {
            return sendAndWait(K.calldata.swapAvaxOut(ADDR.router, AVAX_MARKET, kpkrIn, limit), "Swap kPKR for AVAX");
          }, "kPKR");
        }
      } catch (err) { K.toast(K.errorText(err), "error"); }
    });
  }

  function wireTicket() {
    on("form-ticket", "submit", async function (e) {
      e.preventDefault();
      if (!requireWallet()) return;
      try {
        var id = BigInt(val("ticket-id") || "0");
        await sendAndWait(K.calldata.claimFor(ADDR.router, id), "Claim ticket");
      } catch (err) { K.toast(K.errorText(err), "error"); }
    });
  }

  function wireVault() {
    on("form-deposit", "submit", async function (e) {
      e.preventDefault();
      if (!requireWallet()) return;
      try {
        var amt = K.fmt.parse(val("deposit-amount"), 6);
        if (amt <= 0n) return K.toast("Enter a kPKR amount.", "error");
        await approveThen(ADDR.kpkr, ADDR.advancePool, amt, function () {
          return sendAndWait(K.calldata.deposit(ADDR.advancePool, amt, state.account), "Deposit");
        }, "kPKR");
      } catch (err) { K.toast(K.errorText(err), "error"); }
    });
    on("form-redeem", "submit", async function (e) {
      e.preventDefault();
      if (!requireWallet()) return;
      try {
        var shares = K.fmt.parse(val("redeem-shares"), 6);
        if (shares <= 0n) return K.toast("Enter a share amount.", "error");
        await sendAndWait(K.calldata.redeem(ADDR.advancePool, shares, state.account, state.account), "Redeem");
      } catch (err) { K.toast(K.errorText(err), "error"); }
    });
    on("form-draw", "submit", async function (e) {
      e.preventDefault();
      if (!requireWallet()) return;
      try {
        var amt = K.fmt.parse(val("draw-amount"), 6);
        if (amt <= 0n) return K.toast("Enter a kPKR amount.", "error");
        await sendAndWait(K.calldata.drawAdvance(ADDR.advancePool, amt), "Draw advance");
      } catch (err) { K.toast(K.errorText(err), "error"); }
    });
    on("form-repay", "submit", async function (e) {
      e.preventDefault();
      if (!requireWallet()) return;
      try {
        var amt = K.fmt.parse(val("repay-amount"), 6);
        if (amt <= 0n) return K.toast("Enter a kPKR amount.", "error");
        await approveThen(ADDR.kpkr, ADDR.advancePool, amt, function () {
          return sendAndWait(K.calldata.repay(ADDR.advancePool, amt), "Repay advance");
        }, "kPKR");
      } catch (err) { K.toast(K.errorText(err), "error"); }
    });
  }

  /* MAX buttons: fill data-target input from the matching balance/credit value */
  function wireMaxButtons() {
    var btns = document.querySelectorAll("[data-max]");
    Array.prototype.forEach.call(btns, function (btn) {
      btn.addEventListener("click", function () {
        var kind = btn.getAttribute("data-max");
        var targetId = btn.getAttribute("data-target");
        var el = targetId && $(targetId);
        if (!el) return;
        var b = state.balances, c = state.credit;
        var v = null, dec = 6;
        if (kind === "usdt") v = b.usdt;
        else if (kind === "kpkr") v = b.kpkr;
        else if (kind === "avax") { v = b.avax; dec = 18; }
        else if (kind === "shares") { v = b.shares; dec = 6; }
        else if (kind === "batch") {
          var side = Number(val("batch-side") || "1");
          var m = marketOf(Number(val("batch-market") || "0"));
          if (side === 1) { v = m.id === 1 ? b.wavax : (m.id === 2 ? b.psx : b.usdt); dec = m.decimalsA; }
          else { v = b.kpkr; dec = 6; }
        }
        else if (kind === "outstanding") v = c.outstanding;
        else if (kind === "available") v = c.available;
        if (v == null) return;
        el.value = K.fmt.units(v, dec, dec === 18 ? 6 : 2).replace(/,/g, "");
        el.dispatchEvent(new Event("input", { bubbles: true }));
      });
    });
  }

  /* ------------------------------------------------------------------------
     Refresh orchestration
     ------------------------------------------------------------------------ */
  var refreshing = false;
  async function refresh() {
    if (refreshing) return;
    refreshing = true;
    try {
      await readShared();
      await readAccount();
    } catch (e) {
      /* swallow — individual reads already defend; keep the poll alive */
    } finally {
      refreshing = false;
    }
  }

  /* ------------------------------------------------------------------------
     Init
     ------------------------------------------------------------------------ */
  function init() {
    renderWallet();

    on("connect-wallet", "click", connect);
    on("refresh", "click", refresh);
    on("switch-fuji", "click", async function () {
      try { await K.wallet.switchToFuji(); state.chainId = CHAIN.id; renderWallet(); refresh(); }
      catch (e) { K.toast(K.errorText(e), "error"); }
    });

    on("peg-tab-sell", "click", function () { selectPegTab("sell"); });
    on("peg-tab-buy", "click", function () { selectPegTab("buy"); });
    on("sell-amount", "input", updateQuotes);
    on("buy-amount", "input", updateQuotes);

    wireSell();
    wireBuy();
    wireOrder();
    wireClaim();
    wireAvax();
    wireTicket();
    wireVault();
    wireMaxButtons();

    /* Track wallet changes (account/chain) emitted by app.js */
    K.wallet.watch(function (ev) {
      if (ev.type === "disconnect") { state.account = null; state.chainId = null; }
      else { if (ev.account !== undefined) state.account = ev.account; if (ev.chainId !== undefined) state.chainId = ev.chainId; }
      renderWallet();
      refresh();
    });

    /* If a wallet is already authorized, pick it up silently. */
    var p = K.wallet.provider && K.wallet.provider();
    if (p) {
      p.request({ method: "eth_accounts" }).then(function (accts) {
        if (accts && accts.length) {
          state.account = accts[0];
          K.wallet.getChainId().then(function (cid) { state.chainId = cid; renderWallet(); refresh(); });
        }
      }).catch(function () {});
    }

    refresh();
    setInterval(refresh, 20000);
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", init);
  } else {
    init();
  }
})();
