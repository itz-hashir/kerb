/* ==========================================================================
   Kerb app wiring — app-core.js (shared across every app/ task page)
   Binds each app/ task page to the Kerb contracts on Avalanche Fuji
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

  function fmt6(v, dp) { return v == null ? "n/a" : K.fmt.units(v, 6, dp == null ? 2 : dp); }
  function fmt18(v, dp) { return v == null ? "n/a" : K.fmt.units(v, 18, dp == null ? 4 : dp); }
  /* Plain-language display helpers (KERB-APP-SPEC glossary). Logic keeps
     contract symbols; only what the user reads goes through these. */
  function asPct(bps) { return bps == null ? "—" : (Number(bps) / 100).toFixed(2) + "%"; }
  var PLAIN = { kPKR: "PKR", USDT: "dollars", WAVAX: "AVAX", xOGDC: "OGDC shares" };
  function plain(sym) { return PLAIN[sym] || sym; }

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
      setText("wallet-network", "You can look around without a wallet. Connect one to send money.");
      setText("addr-badge", "just looking");
      setHidden("banner-network", true);
      setHidden("switch-fuji", true);
      setHidden("connect-wallet", false);
      setHidden("addr-badge", true);
      return;
    }
    setHidden("connect-wallet", true);
    setHidden("addr-badge", false);
    setText("wallet-account", K.fmt.addr(state.account));
    var fuji = Number(state.chainId) === CHAIN.id;
    setText("wallet-network", fuji ? "Avalanche Fuji test network" : "Switch your wallet to Avalanche Fuji to continue");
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
    var price = null, stale = false;
    try { price = await K.read.oraclePrice(); } catch (e) { stale = true; }
    state.price = price; state.stale = stale;
    var staleBanner = $("banner-stale"); if (staleBanner) staleBanner.hidden = !stale;
    var fees = await K.read.pegFees().catch(function () { return null; });
    state.fees = fees;

    /* Peg rate + fees */
    if (price != null) {
      var rate = K.quote.effectiveRate(price);
      setText("sell-rate", "PKR " + rate + " per $1");
      setText("buy-rate", "PKR " + rate + " per $1");
    }
    if (fees) {
      setText("sell-fee-bps", asPct(fees.tin));
      setText("buy-fee-bps", asPct(fees.tout));
      setText("pool-fee-badge", "fee " + asPct(fees.tin)); /* overwritten below with pool feeBps */
    }

    /* Oracle age */
    var updatedAt = await K.read.oracleUpdatedAt().catch(function () { return null; });
    if (updatedAt != null) {
      var age = Math.max(0, Math.floor(Date.now() / 1000) - Number(updatedAt));
      setText("sell-age", ago(age));
      setText("buy-age", ago(age));
    }

    /* Peg inventory: inventory() -> (kpkrBalance, usdtBalance), two 32-byte words */
    var inv = await K.ethCall(ADDR.pegModule, SEL.inventory).catch(function () { return null; });
    if (inv && inv.length >= 2 + 128) {
      var kpkrInv = K.hexToBigInt("0x" + inv.slice(2, 66));
      var usdtInv = K.hexToBigInt("0x" + inv.slice(66, 130));
      setText("sell-inv", fmt6(kpkrInv) + " PKR");
      setText("buy-inv", fmt6(usdtInv) + " dollars");
    }

    /* kPKR supply (balances panel context) */
    var supply = await K.read.kpkrSupply();
    if (supply != null) setText("psx-supply", fmt6(supply) + " PKR in circulation");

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

    if (totalAssets != null) setText("pool-total-assets", fmt6(totalAssets) + " PKR");
    if (totalOut != null) setText("pool-total-outstanding", fmt6(totalOut) + " PKR");
    if (idle != null) setText("pool-idle", fmt6(idle) + " PKR");
    if (feeBps != null) {
      setText("pool-fee-badge", "you earn " + asPct(feeBps));
      setText("credit-fee-badge", "fee " + asPct(feeBps));
      setText("fl-fee", asPct(feeBps) + " of each advance");
    }
    if (totalAssets != null && idle != null && totalAssets > 0n) {
      var pct = Number((idle * 10000n) / totalAssets) / 100;
      var fill = $("pool-meter-fill");
      if (fill) fill.style.width = Math.min(100, pct) + "%";
      setText("pool-meter-label", pct.toFixed(1) + "% ready to lend");
    }
  }

  async function readBatch() {
    var marketId = Number(val("batch-market") || "0");
    var epoch = await readUint(ADDR.batchFx, K.calldata.currentEpoch(ADDR.batchFx, marketId).data);
    var tts = await readUint(ADDR.batchFx, K.calldata.timeToSettle(ADDR.batchFx, marketId).data);
    var orders = epoch == null ? null : await readUint(ADDR.batchFx, K.calldata.orderCount(ADDR.batchFx, marketId, epoch).data);

    if (epoch != null) setText("batch-epoch", epoch.toString());
    if (orders != null) setText("batch-orders", orders.toString());

    /* last settled round: look back a few rounds and show the most recent clearing price */
    var lastEl = $("batch-last");
    if (lastEl && epoch != null) {
      var found = false;
      try {
        for (var ep = epoch; ep >= 0n && ep > epoch - 8n && !found; ep--) {
          var st = await K.ethCall(ADDR.batchFx, K.calldata.settlementOf(ADDR.batchFx, marketId, ep).data);
          if (BigInt("0x" + st.slice(2, 66)) === 1n) {
            var price = BigInt("0x" + st.slice(66, 130));
            var mk = marketOf(marketId);
            lastEl.textContent = "Last round (" + ep + ") cleared at " + K.fmt.units(price, mk.priceDp, 2) + " PKR per " + mk.symbolA + ".";
            found = true;
          }
        }
      } catch (e) { /* leave hidden */ }
      lastEl.hidden = !found;
      if (!found) { lastEl.hidden = false; lastEl.textContent = "No round has closed on this market yet."; }
    }

    if (tts != null) {
      state.batchDeadline = Math.floor(Date.now() / 1000) + Number(tts);
      startCountdown();
      var settleBtn = $("batch-settle");
      if (settleBtn) settleBtn.disabled = Number(tts) > 0 || !onFuji();
      setText("batch-state", Number(tts) > 0 ? "taking orders" : "ready to close");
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
        setText("batch-state", "ready to close");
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
    /* attestedReserve is in display share units (18 dp), PsxTracker.sol:79 */
    if (reserve != null) setText("psx-reserve", fmt18(reserve) + " OGDC shares");
    if (supply != null) setText("psx-supply", fmt18(supply) + " OGDC shares");
  }

  /* ------------------------------------------------------------------------
     Reads — account specific (require an address)
     ------------------------------------------------------------------------ */
  async function readAccount() {
    if (!state.account) {
      ["bal-kpkr", "bal-usdt", "bal-avax", "bal-xogdc", "bal-shares", "sell-balance", "buy-balance",
       "sell-allowance", "buy-allowance", "avax-balance", "fl-credit", "fl-outstanding",
       "fl-available", "repay-outstanding", "redeem-value", "psx-balance"].forEach(function (id) {
        setText(id, "…");
      });
      setText("psx-balance", "Connect a wallet to see yours");
      var pb = $("psx-balance"); if (pb) pb.classList.add("is-empty");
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
    setText("psx-balance", fmt18(psx) + " OGDC shares");
    var pb2 = $("psx-balance"); if (pb2) pb2.classList.remove("is-empty");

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
        setText("bal-shares-sub", "Worth " + fmt6(assets) + " PKR");
        setText("redeem-value", fmt6(assets));
      }
    } else {
      setText("bal-shares-sub", "Worth 0 PKR");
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
    setText("sell-fee", fmt6(sellQ.fee) + " PKR");
    setText("buy-out", fmt6(buyQ.out));
    setText("buy-fee", fmt6(buyQ.fee) + " dollars");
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
    setText("app-status-text", "Sent. Waiting for the network to confirm (" + K.fmt.addr(hash) + ")…");
  }


  /* Ask the node whether the transaction would succeed BEFORE the wallet opens, so a
     doomed transaction fails fast with a plain message instead of a spinner. */
  function withTimeout(promise, ms) {
    return new Promise(function (resolve, reject) {
      var t = setTimeout(function () { reject(new Error("timed out")); }, ms);
      promise.then(function (v) { clearTimeout(t); resolve(v); }, function (e) { clearTimeout(t); reject(e); });
    });
  }
  async function preflight(tx) {
    /* Estimate through the page's own public RPCs (with fallbacks), never the wallet's.
       Then hand the wallet an explicit gas limit so it has nothing to estimate and
       cannot sit on "Estimating". */
    var payload = { from: state.account, to: tx.to, data: tx.data };
    if (tx.value) payload.value = tx.value;
    try {
      var est = await withTimeout(K.rpc("eth_estimateGas", [payload]), 15000);
      var gas = (BigInt(est) * 13n) / 10n + 20000n;
      tx.gas = "0x" + gas.toString(16);
    } catch (e) {
      var msg = String((e && (e.message || (e.data && e.data.message))) || e);
      if (/timed out|failed to fetch|rpc unavailable|network/i.test(msg)) { tx.gas = tx.gas || "0x7a120"; return; } /* 500k fallback */
      if (/EpochEnded/.test(msg)) throw new Error("round ended");
      if (/ZeroPrice/.test(msg)) { var ez = new Error("zero price"); ez.friendly = "Enter the worst rate you will accept, in PKR per unit."; throw ez; }
      if (/ZeroAmount|ZeroValue/.test(msg)) { var ea = new Error("zero amount"); ea.friendly = "Enter an amount first."; throw ea; }
      if (/OrderBookFull/.test(msg)) { var eb = new Error("full"); eb.friendly = "This hour's round is full. Try again after it closes."; throw eb; }
      if (/insufficient funds/i.test(msg)) {
        var need = tx.value ? " You need a little more than the amount you entered, to cover the network fee." : "";
        var err = new Error("insufficient funds"); err.friendly = "Your wallet doesn't have enough AVAX for this." + need; throw err;
      }
      if (/ERC20|allowance|transfer amount exceeds|insufficient (balance|allowance)|TransferFromFailed/i.test(msg)) {
        var e2 = new Error("balance"); e2.friendly = "Your wallet doesn't hold enough of this to swap that amount."; throw e2;
      }
      var e3 = new Error("revert"); e3.friendly = "The network says this would fail, so nothing was sent. Check the amount and try again."; throw e3;
    }
  }

  /* Hourly rounds only roll over when someone closes the last one. Anyone may, so do it
     for the user when the round they are about to join has already ended. */
  async function ensureRoundOpen(marketId) {
    var tts = await readUint(ADDR.batchFx, K.calldata.timeToSettle(ADDR.batchFx, marketId).data);
    if (tts == null || Number(tts) > 0) return;
    K.toast("Closing the last hourly round so yours can start. Confirm in your wallet.");
    await sendAndWait(K.calldata.settle(ADDR.batchFx, marketId), "Last round closed", { skipPreflight: true });
  }

  async function sendAndWait(tx, label, opts) {
    if (opts && opts.skipPreflight) {
      /* no revert screening, but still give the wallet a gas limit so it never sits on "Estimating" */
      try { await preflight(tx); } catch (e) { tx.gas = tx.gas || "0x4c4b40"; }
    } else {
      await preflight(tx);
    }
    var hash = await K.send(tx);
    statusLink(hash);
    await K.waitForReceipt(hash);
    K.toast(label + ". Done.");
    setText("app-status-text", label + ": done.");
    await refresh();
  }

  /* approveThen — ensures `spender` is allowed to pull `amount` of `token`, then runs action() */
  async function approveThen(token, spender, amount, action, label) {
    var current = await allowance(token, state.account, spender);
    if (current == null || current < amount) {
      K.toast("Allowing Kerb to use your " + plain(label) + "…");
      var aTx = K.calldata.approve(token, spender, amount);
      try { await preflight(aTx); } catch (e) { aTx.gas = "0x30d40"; }
      var aHash = await K.send(aTx);
      statusLink(aHash);
      await K.waitForReceipt(aHash);
    }
    return action();
  }

  /* ------------------------------------------------------------------------
     Form submit handlers
     ------------------------------------------------------------------------ */
  function ago(sec) {
    if (sec < 90) return sec + " s ago";
    if (sec < 5400) return Math.round(sec / 60) + " min ago";
    return Math.round(sec / 3600) + " h ago";
  }

  function wireFaucet() {
    on("faucet-usdt", "click", async function () {
      if (!requireWallet()) return;
      try {
        await sendAndWait(K.calldata.mintTest(ADDR.usdt, state.account, 1000n * 1000000n), "1,000 test dollars added");
      } catch (err) { K.toast(K.errorText(err), "error"); }
    });
  }

  function wireSell() {
    on("form-sell", "submit", async function (e) {
      e.preventDefault();
      if (!requireWallet()) return;
      try {
        var amt = K.fmt.parse(val("sell-amount"), 6);
        if (amt <= 0n) return K.toast("Enter how many dollars to swap.", "error");
        await approveThen(ADDR.usdt, ADDR.pegModule, amt, function () {
          return sendAndWait(K.calldata.sellUsdt(ADDR.pegModule, amt, state.account), "Dollars to PKR");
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
        if (amt <= 0n) return K.toast("Enter how many PKR to swap.", "error");
        await approveThen(ADDR.kpkr, ADDR.pegModule, amt, function () {
          return sendAndWait(K.calldata.buyUsdt(ADDR.pegModule, amt, state.account), "PKR to dollars");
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
    K.toast("Getting your " + fmt18(shortfall) + " AVAX ready…");
    var wrapTx = { to: WAVAX, data: WAVAX_DEPOSIT, value: "0x" + shortfall.toString(16) };
    await preflight(wrapTx);
    var hash = await K.send(wrapTx);
    statusLink(hash);
    await K.waitForReceipt(hash);
    setText("app-status-text", "Your AVAX is ready for the auction.");
  }

  function wireOrder() {
    var limitInput = $("batch-limit");
    var fileLimitDefault = limitInput ? limitInput.value : "";

    function syncLimitWad() {
      setText("batch-limit-wad", "");
    }

    /* Keep the suffix + pay note in sync with market/side selection. */
    function syncOrder() {
      var mId = Number(val("batch-market") || "0");
      var side = Number(val("batch-side") || "1"); /* 1 = SellA */
      var m = marketOf(mId);
      var payToken = side === 1 ? m.symbolA : "kPKR";
      setText("batch-amount-suffix", plain(payToken));
      var UNIT_ONE = { USDT: "$1", WAVAX: "1 AVAX", xOGDC: "1 OGDC share" };
      setText("batch-pay-note", "You pay in " + plain(payToken) + ". Your wallet asks you to allow it first. Nothing changes hands until the round closes.");
      setText("batch-market-note", "Everyone in this round gets one fair price, in PKR per " + (UNIT_ONE[m.symbolA] || "1 " + plain(m.symbolA)) + ".");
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
        if (amt <= 0n) return K.toast("Enter an amount.", "error");
        if (limit <= 0n) return K.toast("Enter the worst rate you will accept, in PKR per unit.", "error");
        await ensureRoundOpen(mId);
        if (mId === AVAX_MARKET && side === 1) await wrapWavaxShortfall(amt);
        await approveThen(payToken, ADDR.batchFx, amt, function () {
          return sendAndWait(K.calldata.submitOrder(ADDR.batchFx, mId, side, amt, limit), "Order placed");
        }, side === 1 ? m.symbolA : "kPKR");
      } catch (err) { K.toast(K.errorText(err), "error"); }
    });

    on("batch-settle", "click", async function () {
      if (!requireWallet()) return;
      try {
        var mId = Number(val("batch-market") || "0");
        await sendAndWait(K.calldata.settle(ADDR.batchFx, mId), "Auction closed");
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
        await sendAndWait(K.calldata.claim(ADDR.batchFx, mId, epoch, order), "Collected");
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
      setText("avax-amount-label", dir === "in" ? "AVAX to swap" : "PKR to swap");
      setText("avax-amount-suffix", dir === "in" ? "AVAX" : "PKR");
      setText("avax-estimate-unit", dir === "in" ? "PKR, at least" : "AVAX, at least");
      setText("avax-pay-note", dir === "in"
        ? "Your AVAX joins this hour’s auction. You get a receipt number, and PKR arrives when the auction closes."
        : "Your PKR join this hour’s auction. You get a receipt number. Collect your AVAX after it closes.");
      setText("avax-submit", "Join the hourly auction");
      updateAvaxEstimate();
    }
    function updateAvaxEstimate() {
      var limit = K.fmt.parse(val("avax-limit"), priceDp);
      setText("avax-limit-wad", "");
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
          if (avaxWei <= 0n) return K.toast("Enter how much AVAX to swap.", "error");
          if (limit <= 0n) return K.toast("Enter the worst rate you will accept, in PKR per AVAX.", "error");
          await ensureRoundOpen(AVAX_MARKET);
          var tx = K.calldata.swapAvaxIn(ADDR.router, AVAX_MARKET, limit, avaxWei);
          tx.value = "0x" + avaxWei.toString(16);
          await sendAndWait(tx, "AVAX swap placed");
        } else {
          var kpkrIn = K.fmt.parse(val("avax-amount"), 6);
          if (kpkrIn <= 0n) return K.toast("Enter how many PKR to swap.", "error");
          if (limit <= 0n) return K.toast("Enter the worst rate you will accept, in PKR per AVAX.", "error");
          await ensureRoundOpen(AVAX_MARKET);
          await approveThen(ADDR.kpkr, ADDR.router, kpkrIn, function () {
            return sendAndWait(K.calldata.swapAvaxOut(ADDR.router, AVAX_MARKET, kpkrIn, limit), "PKR swap placed");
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
        await sendAndWait(K.calldata.claimFor(ADDR.router, id), "Collected");
      } catch (err) { K.toast(K.errorText(err), "error"); }
    });
  }

  function wireVault() {
    on("form-deposit", "submit", async function (e) {
      e.preventDefault();
      if (!requireWallet()) return;
      try {
        var amt = K.fmt.parse(val("deposit-amount"), 6);
        if (amt <= 0n) return K.toast("Enter how many PKR to lend.", "error");
        await approveThen(ADDR.kpkr, ADDR.advancePool, amt, function () {
          return sendAndWait(K.calldata.deposit(ADDR.advancePool, amt, state.account), "Lent");
        }, "kPKR");
      } catch (err) { K.toast(K.errorText(err), "error"); }
    });
    on("form-redeem", "submit", async function (e) {
      e.preventDefault();
      if (!requireWallet()) return;
      try {
        var shares = K.fmt.parse(val("redeem-shares"), 6);
        if (shares <= 0n) return K.toast("Enter how much to take back.", "error");
        await sendAndWait(K.calldata.redeem(ADDR.advancePool, shares, state.account, state.account), "PKR returned");
      } catch (err) { K.toast(K.errorText(err), "error"); }
    });
    on("form-draw", "submit", async function (e) {
      e.preventDefault();
      if (!requireWallet()) return;
      try {
        var amt = K.fmt.parse(val("draw-amount"), 6);
        if (amt <= 0n) return K.toast("Enter how many PKR you need.", "error");
        await sendAndWait(K.calldata.drawAdvance(ADDR.advancePool, amt), "Cash advance sent");
      } catch (err) { K.toast(K.errorText(err), "error"); }
    });
    on("form-repay", "submit", async function (e) {
      e.preventDefault();
      if (!requireWallet()) return;
      try {
        var amt = K.fmt.parse(val("repay-amount"), 6);
        if (amt <= 0n) return K.toast("Enter how many PKR to pay back.", "error");
        await approveThen(ADDR.kpkr, ADDR.advancePool, amt, function () {
          return sendAndWait(K.calldata.repay(ADDR.advancePool, amt), "Paid back");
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

    wireFaucet();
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

    K.app = { state: state, sendAndWait: sendAndWait, approveThen: approveThen, requireWallet: requireWallet,
              ensureRoundOpen: ensureRoundOpen, refresh: refresh, readUint: readUint, fmt6: fmt6, fmt18: fmt18, $: $,
              setText: setText, val: val, on: on };
    window.dispatchEvent(new CustomEvent("kerb:app-ready"));

    refresh();
    setInterval(refresh, 20000);
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", init);
  } else {
    init();
  }
})();
