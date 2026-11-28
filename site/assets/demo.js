/* ==========================================================================
   Kerb — interactive demo engine (no wallet, no network)

   A simulation of one freelancer invoice settling through the hourly
   WAVAX/kPKR batch. Every number is computed locally with BigInt, using the
   same rules as the contracts:

     BatchFX._clear / claim        clearing price, pro-rata fills, fees
     AdvancePool.drawAdvance       flat fee withheld up front
     AdvancePool.onSettle          hook repayment capped by proceeds and debt
     PegModule.sellUsdt/buyUsdt    desk quote with tin/tout spread

   The module loads in a browser and in Node. Nothing touches `document` or
   `window` until boot(), which only runs when the demo page is present.
   ========================================================================== */

(function () {
  "use strict";

  /* ------------------------------------------------------------------------
     Constants (mirrors the contracts)
     ------------------------------------------------------------------------ */

  var WAD = 1000000000000000000n; /* 1e18 */
  var BPS = 10000n; /* basis points */
  var PRICE_SCALE = 100000000n; /* oracle 1e8 */
  var BATCH_FEE_BPS = 10n; /* BatchFX.FEE_BPS */
  var BPS_ADVANCE_MAX = 1000n; /* AdvancePool.MAX_FEE_BPS = 10% */
  var PEG_FEE_MAX = 500n; /* PegModule.MAX_FEE_BPS = 5% */
  var EPOCH_SECONDS = 3600;
  var CLOCK_BASE = 9 * 3600; /* simulated 09:00:00 start */

  var SIDE_BUY = 0; /* BuyA: pays tokenB (kPKR), receives tokenA (WAVAX) */
  var SIDE_SELL = 1; /* SellA: pays tokenA (WAVAX), receives tokenB (kPKR) */

  var DEFAULTS = {
    avax: 6n * WAD, /* client pays 6 AVAX */
    price8: 27642000000n, /* 276.42 PKR per USD */
    avaxUsd8: 3000000000n, /* $30.00 per AVAX, fixed reference */
    advance: 25000000000n, /* 25,000 kPKR gross */
    advanceFeeBps: 200n, /* 2%, as set on Fuji */
    pegTinBps: 30n, /* 0.30% USDT -> kPKR, as set on Fuji */
    pegToutBps: 30n, /* 0.30% kPKR -> USDT, as set on Fuji */
    creditLine: 100000000000n /* 100,000 kPKR */
  };

  /* ------------------------------------------------------------------------
     Small helpers
     ------------------------------------------------------------------------ */

  function mulDiv(a, b, divisor) {
    var d = BigInt(divisor);
    if (d === 0n) throw new Error("division by zero");
    return (BigInt(a) * BigInt(b)) / d;
  }

  function minBig(a, b) {
    return a < b ? a : b;
  }

  function pick(value, fallback) {
    return value === undefined || value === null || value === "" ? fallback : BigInt(value);
  }

  function stripZeros(s) {
    if (s.indexOf(".") === -1) return s;
    return s.replace(/0+$/, "").replace(/\.$/, "");
  }

  function formatUnits(value, decimals, maxDp) {
    decimals = decimals == null ? 6 : decimals;
    var neg = false;
    var v = BigInt(value);
    if (v < 0n) {
      neg = true;
      v = -v;
    }
    var base = 10n ** BigInt(decimals);
    var whole = (v / base).toString();
    var frac = (v % base).toString().padStart(decimals, "0");
    if (maxDp != null) frac = frac.slice(0, maxDp);
    frac = stripZeros(frac);
    var out = whole.replace(/\B(?=(\d{3})+(?!\d))/g, ",");
    if (frac) out += "." + frac;
    return (neg ? "-" : "") + out;
  }

  function parseUnits(input, decimals) {
    decimals = decimals == null ? 6 : decimals;
    var s = String(input == null ? "" : input).trim().replace(/,/g, "");
    if (!s || !/^\d*(\.\d*)?$/.test(s)) return 0n;
    var parts = s.split(".");
    var whole = parts[0] || "0";
    var frac = (parts[1] || "").padEnd(decimals, "0").slice(0, decimals);
    return BigInt(whole + frac);
  }

  function kerb() {
    return typeof window !== "undefined" && window.Kerb ? window.Kerb : null;
  }

  function show(value, decimals, maxDp) {
    var K = kerb();
    if (K && K.fmt && typeof K.fmt.units === "function") return K.fmt.units(value, decimals, maxDp);
    return formatUnits(value, decimals, maxDp);
  }

  /* ------------------------------------------------------------------------
     PegModule quote math — mirrors src/PegModule.sol
       sell USDT: gross = usdtIn * price / 1e8;  out = gross - gross*tin/1e4
       buy  USDT: gross = kpkrIn * 1e8 / price;  out = gross - gross*tout/1e4
     ------------------------------------------------------------------------ */

  function quoteSellUsdt(usdtIn, price8, tinBps) {
    var usdt = BigInt(usdtIn);
    var p = BigInt(price8);
    if (usdt <= 0n) throw new Error("usdtIn must be positive");
    if (p <= 0n) throw new Error("price must be positive");
    var tin = BigInt(tinBps == null ? DEFAULTS.pegTinBps : tinBps);
    if (tin < 0n || tin > PEG_FEE_MAX) throw new Error("tin out of range");
    var gross = (usdt * p) / PRICE_SCALE;
    var fee = (gross * tin) / BPS;
    return { gross: gross, fee: fee, out: gross - fee };
  }

  function quoteBuyUsdt(kpkrIn, price8, toutBps) {
    var kpkr = BigInt(kpkrIn);
    var p = BigInt(price8);
    if (kpkr <= 0n) throw new Error("kpkrIn must be positive");
    if (p <= 0n) throw new Error("price must be positive");
    var tout = BigInt(toutBps == null ? DEFAULTS.pegToutBps : toutBps);
    if (tout < 0n || tout > PEG_FEE_MAX) throw new Error("tout out of range");
    var gross = (kpkr * PRICE_SCALE) / p;
    var fee = (gross * tout) / BPS;
    return { gross: gross, fee: fee, out: gross - fee };
  }

  /* ------------------------------------------------------------------------
     AdvancePool — draw and hook repayment
     ------------------------------------------------------------------------ */

  function drawAdvance(amount, feeBps) {
    var gross = BigInt(amount);
    var bps = BigInt(feeBps == null ? DEFAULTS.advanceFeeBps : feeBps);
    if (gross <= 0n) throw new Error("advance must be positive");
    if (bps > BPS_ADVANCE_MAX) throw new Error("fee above MAX_FEE_BPS");
    var fee = (gross * bps) / BPS;
    return { gross: gross, fee: fee, net: gross - fee };
  }

  /* onSettle pulls min(outstanding, proceeds); the rest stays with the trader. */
  function hookRepay(outstanding, proceeds) {
    var owed = BigInt(outstanding);
    var amount = BigInt(proceeds);
    if (owed < 0n || amount < 0n) throw new Error("negative amount");
    var taken = minBig(owed, amount);
    return { taken: taken, toUser: amount - taken, remaining: owed - taken };
  }

  /* ------------------------------------------------------------------------
     BatchFX clearing — mirrors _clear()
     Price is wad: tokenB base units per 1e18 tokenA base units.
     ------------------------------------------------------------------------ */

  function clearBook(orders) {
    var best = {
      price: 0n,
      matchedA: 0n,
      willingSellA: 0n,
      willingBuyA: 0n,
      sellFillWad: 0n,
      buyFillWad: 0n
    };
    var n = orders.length;
    for (var i = 0; i < n; i++) {
      var p = BigInt(orders[i].limitPrice);
      if (p === 0n) continue;
      var sellA = 0n;
      var buyA = 0n;
      for (var j = 0; j < n; j++) {
        var o = orders[j];
        if (o.side === SIDE_SELL) {
          if (BigInt(o.limitPrice) <= p) sellA += BigInt(o.amountIn);
        } else if (BigInt(o.limitPrice) >= p) {
          buyA += mulDiv(o.amountIn, WAD, p);
        }
      }
      var matched = minBig(sellA, buyA);
      /* Strictly greater: the first candidate price wins a tie, as on chain. */
      if (matched > best.matchedA) {
        best.price = p;
        best.matchedA = matched;
        best.willingSellA = sellA;
        best.willingBuyA = buyA;
      }
    }
    best.sellFillWad = best.willingSellA === 0n ? 0n : mulDiv(best.matchedA, WAD, best.willingSellA);
    best.buyFillWad = best.willingBuyA === 0n ? 0n : mulDiv(best.matchedA, WAD, best.willingBuyA);
    return best;
  }

  /* ------------------------------------------------------------------------
     BatchFX claim — mirrors claim()
     Returns the output before fee, the fee, the net output, and the refund.
     ------------------------------------------------------------------------ */

  function claimOrder(order, settlement) {
    var p = settlement ? BigInt(settlement.price) : 0n;
    var amountIn = BigInt(order.amountIn);
    var limit = BigInt(order.limitPrice);
    var result = {
      side: order.side,
      filledA: 0n,
      grossOut: 0n,
      fee: 0n,
      netOut: 0n,
      refund: 0n
    };

    if (order.side === SIDE_SELL) {
      var filledA = 0n;
      if (p !== 0n && limit <= p) {
        filledA = mulDiv(amountIn, settlement.sellFillWad, WAD);
      }
      result.filledA = filledA;
      result.grossOut = mulDiv(filledA, p, WAD); /* kPKR owed */
      result.refund = amountIn - filledA; /* unsold WAVAX */
    } else {
      var demandA = 0n;
      var filledBuy = 0n;
      var spentB = 0n;
      if (p !== 0n && limit >= p) {
        demandA = mulDiv(amountIn, WAD, p);
        filledBuy = mulDiv(demandA, settlement.buyFillWad, WAD);
        spentB = mulDiv(filledBuy, p, WAD);
      }
      result.filledA = filledBuy;
      result.grossOut = filledBuy; /* WAVAX owed */
      result.refund = amountIn - spentB; /* unspent kPKR */
    }

    result.fee = mulDiv(result.grossOut, BATCH_FEE_BPS, BPS);
    result.netOut = result.grossOut - result.fee;
    return result;
  }

  /* ------------------------------------------------------------------------
     Reference price: PKR per AVAX in BatchFX wad units
     (kPKR 6-dec per 1e18 WAVAX) = avaxUsd(8) * pkrPerUsd(8) / 1e10
     ------------------------------------------------------------------------ */

  function referencePrice(price8, avaxUsd8) {
    return mulDiv(BigInt(avaxUsd8), BigInt(price8), 10000000000n);
  }

  /* ------------------------------------------------------------------------
     Simulation
     ------------------------------------------------------------------------ */

  function normalizeParams(input) {
    input = input || {};
    var p = {
      avax: pick(input.avax, DEFAULTS.avax),
      price8: pick(input.price8, DEFAULTS.price8),
      avaxUsd8: pick(input.avaxUsd8, DEFAULTS.avaxUsd8),
      advance: pick(input.advance, DEFAULTS.advance),
      advanceFeeBps: pick(input.advanceFeeBps, DEFAULTS.advanceFeeBps),
      pegTinBps: pick(input.pegTinBps, DEFAULTS.pegTinBps),
      pegToutBps: pick(input.pegToutBps, DEFAULTS.pegToutBps),
      creditLine: pick(input.creditLine, DEFAULTS.creditLine)
    };
    if (p.avax <= 0n) throw new Error("AVAX amount must be positive");
    if (p.price8 <= 0n) throw new Error("oracle price must be positive");
    if (p.avaxUsd8 <= 0n) throw new Error("AVAX/USD reference must be positive");
    if (p.advance <= 0n) throw new Error("advance must be positive");
    if (p.advance > p.creditLine) throw new Error("advance exceeds the credit line");
    if (p.advanceFeeBps > BPS_ADVANCE_MAX) throw new Error("advance fee above 10%");
    if (p.pegTinBps > PEG_FEE_MAX || p.pegToutBps > PEG_FEE_MAX) throw new Error("peg fee above 5%");
    return p;
  }

  function createSim(input) {
    var params = normalizeParams(input);
    var ref = referencePrice(params.price8, params.avaxUsd8);
    return {
      params: params,
      refPrice: ref,
      epoch: 0n,
      stepIndex: 0,
      t: 0,
      orders: [],
      nextOrderId: 1,
      clientOrderId: null,
      settlement: null,
      clientClaim: null,
      hookTaken: 0n,
      freelancerPayout: 0n,
      claims: [],
      client: { avax: 100n * WAD, committed: 0n, refunded: 0n },
      freelancer: {
        kpkr: 0n,
        outstanding: 0n,
        advanceNet: 0n,
        advanceFee: 0n,
        proceeds: 0n
      },
      pool: {
        idle: 250000n * 1000000n,
        outstanding: 0n,
        feeEarned: 0n,
        initial: 250000n * 1000000n
      },
      batch: { kpkrFees: 0n, wavaxFees: 0n, wavaxHeld: 0n, kpkrHeld: 0n, settledOrders: 0 },
      ledger: []
    };
  }

  function totalAssets(sim) {
    return sim.pool.idle + sim.pool.outstanding;
  }

  function log(sim, text, note, amount) {
    sim.ledger.push({
      t: sim.t,
      clock: clockLabel(sim.t),
      text: text,
      note: note || "",
      amount: amount || null
    });
  }

  function clockLabel(seconds) {
    var total = CLOCK_BASE + Math.max(0, Math.floor(seconds));
    var h = Math.floor(total / 3600) % 24;
    var m = Math.floor((total % 3600) / 60);
    var s = total % 60;
    return pad2(h) + ":" + pad2(m) + ":" + pad2(s);
  }

  function pad2(n) {
    return n < 10 ? "0" + n : String(n);
  }

  function addOrder(sim, spec) {
    var order = {
      id: sim.nextOrderId++,
      owner: spec.owner,
      label: spec.label,
      side: spec.side,
      amountIn: BigInt(spec.amountIn),
      limitPrice: BigInt(spec.limitPrice),
      epoch: sim.epoch,
      viaRouter: !!spec.viaRouter
    };
    sim.orders.push(order);
    if (spec.side === SIDE_SELL) sim.batch.wavaxHeld += order.amountIn;
    else sim.batch.kpkrHeld += order.amountIn;
    return order;
  }

  /* ---- steps ------------------------------------------------------------- */

  function stepDraw(sim) {
    var p = sim.params;
    var q = drawAdvance(p.advance, p.advanceFeeBps);

    sim.freelancer.advanceNet = q.net;
    sim.freelancer.advanceFee = q.fee;
    sim.freelancer.outstanding += q.gross;
    sim.freelancer.kpkr += q.net;

    sim.pool.idle -= q.net;
    sim.pool.outstanding += q.gross;
    sim.pool.feeEarned += q.fee;

    log(
      sim,
      "Freelancer draws an advance",
      "AdvancePool books " +
        fmtK(q.gross) +
        " kPKR against the credit line and withholds " +
        fmtK(q.fee) +
        " kPKR (2%) for lenders up front.",
      { value: q.net, decimals: 6, symbol: "kPKR", sign: "pos" }
    );
    sim.t += 90;
  }

  function stepRouter(sim) {
    var p = sim.params;
    /* 0.5% slippage from the reference: the freelancer's own limit. */
    var limit = mulDiv(sim.refPrice, 9950n, BPS);
    var order = addOrder(sim, {
      owner: "client",
      label: "Client · invoice",
      side: SIDE_SELL,
      amountIn: p.avax,
      limitPrice: limit,
      viaRouter: true
    });
    sim.clientOrderId = order.id;
    sim.client.avax -= p.avax;
    sim.client.committed = p.avax;

    log(
      sim,
      "Client pays " + show(p.avax, 18, 4) + " AVAX",
      "KerbRouter wraps to WAVAX and submits a SellA order at a " +
        show(limit, 6, 2) +
        " kPKR limit. The ticket is assigned to the freelancer, who owns the kPKR proceeds.",
      { value: p.avax, decimals: 18, symbol: "AVAX", sign: "neg" }
    );
    sim.t += 240;
  }

  function stepBook(sim) {
    var p = sim.params;
    var r = sim.refPrice;

    addOrder(sim, {
      owner: "freelancer-2",
      label: "Another freelancer",
      side: SIDE_SELL,
      amountIn: 3n * WAD,
      limitPrice: mulDiv(r, 9950n, BPS)
    });
    addOrder(sim, {
      owner: "market-maker",
      label: "Market maker",
      side: SIDE_SELL,
      amountIn: 7n * WAD,
      limitPrice: mulDiv(r, 10100n, BPS)
    });
    addOrder(sim, {
      owner: "buyer-1",
      label: "Importer",
      side: SIDE_BUY,
      amountIn: 12000n * 1000000n,
      limitPrice: mulDiv(r, 10200n, BPS)
    });
    addOrder(sim, {
      owner: "buyer-2",
      label: "Treasury desk",
      side: SIDE_BUY,
      amountIn: 36000n * 1000000n,
      limitPrice: r
    });
    addOrder(sim, {
      owner: "buyer-3",
      label: "Opportunistic bid",
      side: SIDE_BUY,
      amountIn: 20000n * 1000000n,
      limitPrice: mulDiv(r, 9800n, BPS)
    });

    log(
      sim,
      "Orders build up for the epoch",
      "Three sellers offer WAVAX for kPKR; three buyers bid kPKR for WAVAX. Nothing executes yet — the book waits for the hour to end.",
      null
    );
    sim.t += 1500;
  }

  function stepSettle(sim) {
    sim.settlement = clearBook(sim.orders);
    sim.epoch += 1n;

    var s = sim.settlement;
    if (s.price === 0n) {
      log(sim, "Epoch ends — no cross", "No bid and ask overlapped, so nothing clears this epoch. Every order is refunded in full.", null);
    } else {
      log(
        sim,
        "Epoch ends — the batch settles",
        "One uniform price for everyone: " +
          show(s.price, 6, 2) +
          " PKR per AVAX. Matched " +
          show(s.matchedA, 18, 4) +
          " AVAX; sells fill " +
          fillPercent(s.sellFillWad) +
          ", bids fill " +
          fillPercent(s.buyFillWad) +
          ".",
        null
      );
    }
    sim.t += 60;
  }

  function stepHook(sim) {
    var order = findOrder(sim, sim.clientOrderId);
    var claim = claimOrder(order, sim.settlement);
    sim.clientClaim = claim;
    sim.batch.kpkrFees += claim.fee;

    var h = hookRepay(sim.freelancer.outstanding, claim.netOut);
    sim.hookTaken = h.taken;
    sim.freelancerPayout = h.toUser;
    sim.freelancer.outstanding = h.remaining;
    sim.freelancer.proceeds = claim.netOut;

    sim.pool.outstanding -= h.taken;
    sim.pool.idle += h.taken;

    log(
      sim,
      h.taken === 0n ? "Hook finds nothing to repay" : "Hook repays the advance",
      "BatchFX approves AdvancePool on the " +
        fmtK(claim.netOut) +
        " kPKR output. onSettle pulls min(outstanding, proceeds) = " +
        fmtK(h.taken) +
        " kPKR; " +
        fmtK(h.remaining) +
        " kPKR of the advance stays open.",
      { value: h.taken, decimals: 6, symbol: "kPKR", sign: "neg" }
    );
    sim.t += 45;
  }

  function stepPayout(sim) {
    var s = sim.settlement;
    var sellerGross = 0n;
    var sellerFees = 0n;
    var buyerOut = 0n;
    var buyerFees = 0n;
    var refundedKpkr = 0n;
    var refundedWavax = 0n;
    var filledOrders = 0;

    sim.claims = [];
    for (var i = 0; i < sim.orders.length; i++) {
      var order = sim.orders[i];
      var claim = order.id === sim.clientOrderId ? sim.clientClaim : claimOrder(order, s);
      sim.claims.push({ order: order, claim: claim });

      if (claim.grossOut > 0n) filledOrders++;

      if (order.side === SIDE_SELL) {
        sellerGross += claim.grossOut;
        if (order.id !== sim.clientOrderId) sellerFees += claim.fee;
        refundedWavax += claim.refund;
        sim.batch.kpkrHeld -= claim.grossOut; /* paid out of the batch */
        sim.batch.wavaxHeld -= claim.refund;
      } else {
        buyerOut += claim.grossOut;
        buyerFees += claim.fee;
        refundedKpkr += claim.refund;
        sim.batch.wavaxHeld -= claim.grossOut;
        sim.batch.kpkrHeld -= claim.refund;
      }
    }

    sim.batch.kpkrFees += sellerFees; /* the client's fee was added in stepHook */
    sim.batch.settledOrders = filledOrders;
    sim.batch.wavaxFees += buyerFees;

    var clientClaim = sim.clientClaim;
    sim.client.avax += clientClaim.refund;
    sim.client.refunded = clientClaim.refund;
    sim.freelancer.kpkr += sim.freelancerPayout;

    log(
      sim,
      "Freelancer keeps the remainder",
      "After the hook, " +
        fmtK(sim.freelancerPayout) +
        " kPKR lands in the freelancer's wallet. Outstanding is now " +
        fmtK(sim.freelancer.outstanding) +
        " kPKR.",
      { value: sim.freelancerPayout, decimals: 6, symbol: "kPKR", sign: "pos" }
    );

    log(
      sim,
      "Client gets the unfilled AVAX back",
      "KerbRouter unwraps and returns " +
        show(clientClaim.refund, 18, 4) +
        " AVAX; the filled part bought " +
        fmtK(clientClaim.grossOut) +
        " kPKR for the invoice.",
      { value: clientClaim.refund, decimals: 18, symbol: "AVAX", sign: "pos" }
    );

    log(
      sim,
      "Buyers receive WAVAX",
      show(buyerOut, 18, 4) +
        " WAVAX delivered at the uniform price, with " +
        show(buyerFees, 18, 6) +
        " WAVAX kept as protocol fee; " +
        fmtK(refundedKpkr) +
        " kPKR of bids missed the clearing price and is refunded.",
      { value: buyerOut, decimals: 18, symbol: "WAVAX", sign: "pos" }
    );

    sim.t += 45;
  }

  function findOrder(sim, id) {
    for (var i = 0; i < sim.orders.length; i++) {
      if (sim.orders[i].id === id) return sim.orders[i];
    }
    throw new Error("unknown order " + id);
  }

  var STEPS = [
    {
      id: "draw",
      label: "Advance",
      title: "The freelancer draws an advance",
      desc:
        "The invoice will settle in an hour, but rent is due now. AdvancePool books a gross advance against the attested credit line and withholds a flat 1% fee, which stays in the vault for lenders.",
      run: stepDraw
    },
    {
      id: "router",
      label: "Client pays",
      title: "The client sends AVAX through the router",
      desc:
        "KerbRouter wraps the AVAX to WAVAX and submits one SellA order into the current epoch. The freelancer owns the ticket, so the kPKR output is theirs — and the advance hook can reach it.",
      run: stepRouter
    },
    {
      id: "book",
      label: "Book builds",
      title: "Orders build up in the book",
      desc:
        "Other freelancers and market makers offer WAVAX; importers and a treasury desk bid kPKR. Everyone states a limit price and commits the full input amount; no order executes until the epoch ends.",
      run: stepBook
    },
    {
      id: "settle",
      label: "Settle",
      title: "The epoch ends and the batch settles",
      desc:
        "Anyone can call settle. It picks the single price that matches the most AVAX, then pro-rates each side to that volume. One price, no ordering advantage, no front-running.",
      run: stepSettle
    },
    {
      id: "hook",
      label: "Hook",
      title: "The hook repays the advance",
      desc:
        "BatchFX fires AdvancePool.onSettle on the seller's kPKR leg. The pool pulls min(outstanding, proceeds) straight out of the settlement, so the advance is repaid before the money ever reaches the freelancer.",
      run: stepHook
    },
    {
      id: "payout",
      label: "Balances",
      title: "Balances update",
      desc:
        "Claims pay out: the freelancer keeps the surplus, the client gets unfilled AVAX back, buyers receive WAVAX, and the vault's receivable turns back into idle liquidity. The ledger records every leg.",
      run: stepPayout
    }
  ];

  function advance(sim) {
    if (sim.stepIndex >= STEPS.length) {
      return { done: true, index: STEPS.length - 1, step: null, events: [] };
    }
    var index = sim.stepIndex;
    var step = STEPS[index];
    var start = sim.ledger.length;
    step.run(sim);
    sim.stepIndex += 1;
    return {
      done: sim.stepIndex >= STEPS.length,
      index: index,
      step: step,
      events: sim.ledger.slice(start)
    };
  }

  function runFull(sim) {
    var out = [];
    while (sim.stepIndex < STEPS.length) out.push(advance(sim));
    return out;
  }

  function timeToSettle(sim) {
    return Math.max(0, EPOCH_SECONDS - (sim.t % EPOCH_SECONDS));
  }

  /* ------------------------------------------------------------------------
     Formatting shortcuts used by the UI
     ------------------------------------------------------------------------ */

  function fmtK(value) {
    return show(value, 6, 2);
  }

  function fillPercent(wad) {
    var bps = mulDiv(wad, 10000n, WAD);
    return show(bps, 2, 2) + "%";
  }

  function priceLabel(wad) {
    return show(wad, 6, 2) + " PKR/AVAX";
  }

  /* ------------------------------------------------------------------------
     selfTest — fixed scenarios with hand-computed expectations
     ------------------------------------------------------------------------ */

  function str(value) {
    return typeof value === "bigint" ? value.toString() : String(value);
  }

  function eq(results, name, actual, expected) {
    var a = str(actual);
    var e = str(expected);
    results.push({ name: name, pass: a === e, expected: e, actual: a });
  }

  function ok(results, name, condition, detail) {
    results.push({
      name: name,
      pass: !!condition,
      expected: "true",
      actual: condition ? "true" : "false" + (detail ? " (" + detail + ")" : "")
    });
  }

  function selfTest() {
    var results = [];

    /* 1. Reference price: $30 AVAX at 276.42 PKR/USD = 8,292.6 PKR. */
    eq(results, "reference price at 276.42 PKR/USD and $30 AVAX", referencePrice(27642000000n, 3000000000n), 8292600000n);

    /* 2. PegModule sell: 1,000 USDT at 276.42, tin 25 bps.
          gross = 1000e6 * 276.42e8 / 1e8 = 276,420e6
          fee   = 276,420e6 * 25 / 10,000 = 691.05e6
          out   = 275,728.95e6 */
    var sell = quoteSellUsdt(1000000000n, 27642000000n, 25n);
    eq(results, "peg sell gross (1,000 USDT @ 276.42)", sell.gross, 276420000000n);
    eq(results, "peg sell fee (25 bps)", sell.fee, 691050000n);
    eq(results, "peg sell out", sell.out, 275728950000n);

    /* 3. Peg sell of 1 USDT floors in the desk's favour. */
    var sellOne = quoteSellUsdt(1000000n, 27642000000n, 25n);
    eq(results, "peg sell 1 USDT gross", sellOne.gross, 276420000n);
    eq(results, "peg sell 1 USDT fee", sellOne.fee, 691050n);
    eq(results, "peg sell 1 USDT out", sellOne.out, 275728950n);

    /* 4. PegModule buy: 276,420 kPKR at 276.42, tout 50 bps.
          gross = 276,420e6 * 1e8 / 276.42e8 = 1,000e6 USDT
          fee   = 5e6;  out = 995e6 */
    var buy = quoteBuyUsdt(276420000000n, 27642000000n, 50n);
    eq(results, "peg buy gross (276,420 kPKR @ 276.42)", buy.gross, 1000000000n);
    eq(results, "peg buy fee (50 bps)", buy.fee, 5000000n);
    eq(results, "peg buy out", buy.out, 995000000n);

    /* 5. Clear a two-order book.
          Sell 2 AVAX @ 8,000 PKR; buy 20,000 kPKR @ 10,000 PKR.
          p = 8,000: sellA 2e18, buyA 20,000e6*1e18/8,000e6 = 2.5e18 -> matched 2e18
          p = 10,000: sellA 2e18, buyA 2e18 -> matched 2e18 (tie, first price wins) */
    var book = [
      { side: SIDE_SELL, amountIn: 2n * WAD, limitPrice: 8000000000n },
      { side: SIDE_BUY, amountIn: 20000000000n, limitPrice: 10000000000n }
    ];
    var s1 = clearBook(book);
    eq(results, "clear price (tie keeps the first candidate)", s1.price, 8000000000n);
    eq(results, "clear matched A", s1.matchedA, 2000000000000000000n);
    eq(results, "clear seller fill wad", s1.sellFillWad, WAD);
    eq(results, "clear buyer fill wad", s1.buyFillWad, 800000000000000000n);
    eq(results, "clear willing sell A", s1.willingSellA, 2000000000000000000n);
    eq(results, "clear willing buy A", s1.willingBuyA, 2500000000000000000n);

    /* 6. Claim the seller: 2 AVAX filled, 16,000 kPKR gross, 16 kPKR fee. */
    var sellClaim = claimOrder(book[0], s1);
    eq(results, "seller filled A", sellClaim.filledA, 2000000000000000000n);
    eq(results, "seller gross out", sellClaim.grossOut, 16000000000n);
    eq(results, "seller fee (10 bps)", sellClaim.fee, 16000000n);
    eq(results, "seller net out", sellClaim.netOut, 15984000000n);
    eq(results, "seller refund", sellClaim.refund, 0n);

    /* 7. Claim the buyer: 2 AVAX at 8,000 = 16,000 kPKR spent of 20,000. */
    var buyClaim = claimOrder(book[1], s1);
    eq(results, "buyer filled A", buyClaim.filledA, 2000000000000000000n);
    eq(results, "buyer gross out", buyClaim.grossOut, 2000000000000000000n);
    eq(results, "buyer fee (10 bps of WAVAX)", buyClaim.fee, 2000000000000000n);
    eq(results, "buyer net out", buyClaim.netOut, 1998000000000000000n);
    eq(results, "buyer refund (kPKR)", buyClaim.refund, 4000000000n);

    /* 8. Pro-rata: two 1 AVAX asks @ 8,000, one 10,000 kPKR bid @ 8,000.
          buyA = 10,000e6*1e18/8,000e6 = 1.25e18; sellA = 2e18; matched 1.25e18
          sellFill = 1.25e18*1e18/2e18 = 0.625e18
          each seller: 0.625 AVAX filled -> 5,000 kPKR gross, 5 kPKR fee. */
    var proBook = [
      { side: SIDE_SELL, amountIn: WAD, limitPrice: 8000000000n },
      { side: SIDE_SELL, amountIn: WAD, limitPrice: 8000000000n },
      { side: SIDE_BUY, amountIn: 10000000000n, limitPrice: 8000000000n }
    ];
    var s2 = clearBook(proBook);
    eq(results, "pro-rata price", s2.price, 8000000000n);
    eq(results, "pro-rata matched A", s2.matchedA, 1250000000000000000n);
    eq(results, "pro-rata sell fill wad", s2.sellFillWad, 625000000000000000n);
    eq(results, "pro-rata buy fill wad", s2.buyFillWad, WAD);
    var p1 = claimOrder(proBook[0], s2);
    eq(results, "pro-rata seller 1 filled A", p1.filledA, 625000000000000000n);
    eq(results, "pro-rata seller 1 gross out", p1.grossOut, 5000000000n);
    eq(results, "pro-rata seller 1 net out", p1.netOut, 4995000000n);
    eq(results, "pro-rata seller 1 refund", p1.refund, 375000000000000000n);
    var p2 = claimOrder(proBook[2], s2);
    eq(results, "pro-rata buyer net out", p2.netOut, 1248750000000000000n);
    eq(results, "pro-rata buyer refund", p2.refund, 0n);

    /* 9. No cross: 10,000 ask vs 8,000 bid. Nothing clears, everyone refunded. */
    var dead = [
      { side: SIDE_SELL, amountIn: WAD, limitPrice: 10000000000n },
      { side: SIDE_BUY, amountIn: 8000000000n, limitPrice: 8000000000n }
    ];
    var s3 = clearBook(dead);
    eq(results, "no-cross price", s3.price, 0n);
    eq(results, "no-cross matched A", s3.matchedA, 0n);
    var d1 = claimOrder(dead[0], s3);
    eq(results, "no-cross seller net out", d1.netOut, 0n);
    eq(results, "no-cross seller refund", d1.refund, WAD);
    var d2 = claimOrder(dead[1], s3);
    eq(results, "no-cross buyer refund", d2.refund, 8000000000n);

    /* 10. Advance draw: 50,000 kPKR gross at 100 bps -> 500 fee, 49,500 net. */
    var adv = drawAdvance(50000000000n, 100n);
    eq(results, "advance fee (1%)", adv.fee, 500000000n);
    eq(results, "advance net", adv.net, 49500000000n);

    /* 11. Hook: min(outstanding, proceeds). */
    var h1 = hookRepay(50000000000n, 20000000000n);
    eq(results, "hook taken when proceeds < debt", h1.taken, 20000000000n);
    eq(results, "hook remaining when proceeds < debt", h1.remaining, 30000000000n);
    eq(results, "hook to user when proceeds < debt", h1.toUser, 0n);
    var h2 = hookRepay(50000000000n, 80000000000n);
    eq(results, "hook taken capped by debt", h2.taken, 50000000000n);
    eq(results, "hook remaining when proceeds > debt", h2.remaining, 0n);
    eq(results, "hook surplus to user", h2.toUser, 30000000000n);

    /* 12. End-to-end flow, checked for consistency and conservation.
           Fix the oracle so the reference price is exactly 10,000 PKR/AVAX:
           250 PKR/USD and $40/AVAX -> 40e8 * 250e8 / 1e10 = 1e10. */
    var sim = createSim({
      avax: 2n * WAD,
      price8: 25000000000n,
      avaxUsd8: 4000000000n,
      advance: 1000000000n,
      advanceFeeBps: 100n
    });
    eq(results, "flow reference price (10,000 PKR/AVAX)", sim.refPrice, 10000000000n);
    runFull(sim);
    eq(results, "flow runs all six steps", sim.stepIndex, 6);
    eq(results, "flow epoch advanced once", sim.epoch, 1n);
    ok(results, "flow ledger recorded every step", sim.ledger.length >= 6, "ledger=" + sim.ledger.length);
    ok(results, "flow client order exists and settled", sim.clientClaim !== null, "no client claim");

    var cs = sim.settlement;
    var sellInput = 0n;
    var sellFilled = 0n;
    var sellRefunds = 0n;
    var sellGross = 0n;
    var buyInput = 0n;
    var buyRefunds = 0n;
    var buyOutput = 0n;
    for (var i = 0; i < sim.claims.length; i++) {
      var entry = sim.claims[i];
      if (entry.order.side === SIDE_SELL) {
        sellInput += entry.order.amountIn;
        sellFilled += entry.claim.filledA;
        sellRefunds += entry.claim.refund;
        sellGross += entry.claim.grossOut;
      } else {
        buyInput += entry.order.amountIn;
        buyRefunds += entry.claim.refund;
        buyOutput += entry.claim.grossOut;
      }
    }
    var buySpent = buyInput - buyRefunds;
    var dust = BigInt(sim.claims.length);

    eq(results, "flow WAVAX in equals fills plus refunds", sellInput, sellFilled + sellRefunds);
    ok(results, "flow matched volume equals filled sell volume (rounding dust only)", cs.matchedA >= sellFilled && cs.matchedA - sellFilled < dust, "matched=" + cs.matchedA + " filled=" + sellFilled);
    ok(results, "flow buyer output equals matched A", buyOutput === cs.matchedA, "out=" + buyOutput + " matched=" + cs.matchedA);
    ok(results, "flow kPKR spent equals seller gross (rounding dust only)", buySpent >= sellGross && buySpent - sellGross < dust, "spent=" + buySpent + " gross=" + sellGross);
    ok(results, "flow buyers are refunded what they did not spend", buyRefunds <= buyInput, "refund=" + buyRefunds);
    ok(results, "flow batch keeps its fees", sim.batch.kpkrFees > 0n && sim.batch.wavaxFees > 0n, "kpkr=" + sim.batch.kpkrFees);
    eq(
      results,
      "flow freelancer ends with draw net + surplus",
      sim.freelancer.kpkr,
      sim.freelancer.advanceNet + sim.freelancerPayout
    );
    eq(results, "flow hook taken equals min(outstanding, net proceeds)", sim.hookTaken, sim.freelancer.advanceNet > 0n ? minBig(sim.params.advance, sim.freelancer.proceeds) : 0n);
    ok(results, "flow debt is paid down by the hook", sim.freelancer.outstanding < sim.params.advance, "left=" + sim.freelancer.outstanding);
    eq(results, "flow lender earned the advance fee", totalAssets(sim), sim.pool.initial + sim.freelancer.advanceFee);
    eq(results, "flow client keeps committed minus refund", sim.client.avax, 100n * WAD - sim.client.committed + sim.client.refunded);
    ok(results, "flow price sits at or below the reference", cs.price <= sim.refPrice && cs.price > 0n, "price=" + cs.price);

    var pass = results.every(function (r) {
      return r.pass;
    });
    return { pass: pass, results: results };
  }

  /* ------------------------------------------------------------------------
     Browser UI
     ------------------------------------------------------------------------ */

  var autoTimer = null;
  var ui = null;

  function byId(id) {
    return document.getElementById(id);
  }

  function el(tag, className, text) {
    var node = document.createElement(tag);
    if (className) node.className = className;
    if (text != null) node.textContent = text;
    return node;
  }

  function readInputs() {
    var avax = parseUnits(byId("demo-avax").value, 18);
    var price8 = parseUnits(byId("demo-price").value, 8);
    var advance = parseUnits(byId("demo-advance").value, 6);
    return { avax: avax, price8: price8, advance: advance };
  }

  function validate(input) {
    if (input.avax <= 0n) return "Enter an AVAX amount above zero.";
    if (input.avax > 1000n * WAD) return "Keep the payment at or below 1,000 AVAX.";
    if (input.price8 < 5000000000n || input.price8 > 200000000000n) {
      return "Enter an oracle price between 50 and 2,000 PKR per USD.";
    }
    if (input.advance < 1000000000n) return "Draw at least 1,000 kPKR.";
    if (input.advance > DEFAULTS.creditLine) return "The credit line is 100,000 kPKR.";
    return "";
  }

  function setHint(text, isError) {
    var hint = byId("demo-hint");
    if (!hint) return;
    hint.textContent = text;
    hint.classList.toggle("faint", false);
    hint.style.color = isError ? "var(--neg)" : "";
  }

  function stopAuto() {
    if (autoTimer !== null) {
      clearInterval(autoTimer);
      autoTimer = null;
    }
    var btn = byId("demo-auto");
    if (btn) {
      btn.setAttribute("aria-pressed", "false");
      btn.textContent = "Auto-play";
    }
  }

  function build() {
    var input = readInputs();
    var problem = validate(input);
    if (problem) {
      setHint(problem, true);
      return false;
    }
    try {
      ui.sim = createSim(input);
    } catch (err) {
      setHint(err.message || String(err), true);
      return false;
    }
    setHint("Changes restart the simulation. Numbers are illustrative; the math is the contract's.", false);
    render(true);
    return true;
  }

  function pulse(balances) {
    if (!balances) return;
    for (var key in balances) {
      if (!Object.prototype.hasOwnProperty.call(balances, key)) continue;
      var tile = document.querySelector('[data-bal="' + key + '"]');
      if (!tile || !balances[key]) continue;
      tile.classList.remove("is-updated");
      /* force the animation to restart */
      void tile.offsetWidth;
      tile.classList.add("is-updated");
    }
  }

  function renderAll() {
    renderBalances();
    renderBook();
    renderBatch();
    renderSteps();
    renderLedger();
    renderPeg();
  }

  function render() {
    renderAll();
  }

  function renderBalances() {
    var sim = ui.sim;
    var assets = totalAssets(sim);
    setBalance("client", show(sim.client.avax, 18, 4), "AVAX · " + show(sim.client.committed, 18, 4) + " committed · " + show(sim.client.refunded, 18, 4) + " refunded");
    setBalance(
      "freelancer",
      show(sim.freelancer.kpkr, 6, 2),
      "kPKR · advance " + fmtK(sim.freelancer.outstanding) + " outstanding"
    );
    setBalance(
      "lender",
      show(assets, 6, 2),
      "kPKR vault · idle " + show(sim.pool.idle, 6, 2) + " · fees " + fmtK(sim.pool.feeEarned)
    );
    setBalance(
      "batch",
      show(sim.batch.kpkrFees, 6, 2),
      "kPKR fees · " + show(sim.batch.wavaxFees, 18, 6) + " WAVAX · " + sim.batch.settledOrders + " settled"
    );
  }

  function setBalance(key, value, unit) {
    var tile = document.querySelector('[data-bal="' + key + '"]');
    if (!tile) return;
    var v = tile.querySelector("[data-bal-value]");
    var u = tile.querySelector("[data-bal-unit]");
    if (v) v.textContent = value;
    if (u) u.textContent = unit;
  }

  function renderBook() {
    var sim = ui.sim;
    var asks = [];
    var bids = [];
    for (var i = 0; i < sim.orders.length; i++) {
      var o = sim.orders[i];
      (o.side === SIDE_SELL ? asks : bids).push(o);
    }
    asks.sort(function (a, b) {
      return a.limitPrice < b.limitPrice ? -1 : a.limitPrice > b.limitPrice ? 1 : 0;
    });
    bids.sort(function (a, b) {
      return a.limitPrice > b.limitPrice ? -1 : a.limitPrice < b.limitPrice ? 1 : 0;
    });

    var askTotal = asks.reduce(function (acc, o) {
      return acc + o.amountIn;
    }, 0n);
    var bidTotal = bids.reduce(function (acc, o) {
      return acc + o.amountIn;
    }, 0n);

    fillBookSide("asks", asks, "Asks · WAVAX", show(askTotal, 18, 2) + " AVAX");
    fillBookSide("bids", bids, "Bids · kPKR", show(bidTotal, 6, 0) + " kPKR");
  }

  function fillBookSide(id, orders, title, total) {
    var side = byId("demo-book-" + id);
    if (!side) return;
    side.textContent = "";
    var head = el("div", "book__title");
    head.appendChild(el("span", null, title));
    head.appendChild(el("span", null, total));
    side.appendChild(head);

    if (!orders.length) {
      side.appendChild(el("p", "book__empty", id === "asks" ? "No asks yet." : "No bids yet."));
      return;
    }

    for (var i = 0; i < orders.length; i++) {
      var o = orders[i];
      var row = el("div", "book__row book__row--" + (id === "asks" ? "ask" : "bid"));
      if (o.id === ui.sim.clientOrderId) row.classList.add("is-yours");
      row.title = o.label + (o.viaRouter ? " · via KerbRouter" : "");
      var price = o.side === SIDE_SELL ? o.limitPrice : o.limitPrice;
      row.appendChild(el("span", "book__px", show(price, 6, 2)));
      var amount = o.side === SIDE_SELL ? show(o.amountIn, 18, 2) + " AVAX" : show(o.amountIn, 6, 0) + " kPKR";
      row.appendChild(el("span", "book__amt", amount));
      side.appendChild(row);
    }
  }

  function renderBatch() {
    var sim = ui.sim;
    var s = sim.settlement;
    setText("demo-epoch", "Epoch " + sim.epoch.toString() + (s ? " · settled" : " · open"));
    setText("demo-clear-price", s ? priceLabel(s.price) : "—");
    setText("demo-matched", s ? show(s.matchedA, 18, 4) + " AVAX" : "—");
    setText("demo-sell-fill", s ? fillPercent(s.sellFillWad) : "—");
    setText("demo-buy-fill", s ? fillPercent(s.buyFillWad) : "—");
    setText("demo-fees", fmtK(sim.batch.kpkrFees) + " kPKR");

    var left = timeToSettle(sim);
    var min = Math.floor(left / 60);
    var sec = left % 60;
    setText("demo-countdown", pad2(min) + ":" + pad2(sec));

    var meter = byId("demo-progress");
    if (meter) {
      var pct = s ? 100 : Math.round((sim.t / EPOCH_SECONDS) * 100);
      meter.style.width = Math.min(100, Math.max(0, pct)) + "%";
    }
  }

  function renderSteps() {
    var sim = ui.sim;
    var current = sim.stepIndex < STEPS.length ? STEPS[sim.stepIndex] : null;
    var done = sim.stepIndex;
    setText("demo-step-count", "Step " + done + " of " + STEPS.length);
    setText("demo-step-title", current ? current.title : "Simulation complete");
    setText(
      "demo-step-desc",
      current
        ? current.desc
        : "Every leg is settled. Change a value on the left, or reset to run the hour again."
    );

    var list = byId("demo-step-list");
    if (!list) return;
    for (var i = 0; i < list.children.length; i++) {
      var row = list.children[i];
      var stepIndex = Number(row.getAttribute("data-step"));
      row.removeAttribute("aria-current");
      var badge = row.querySelector(".badge");
      if (!badge) continue;
      if (stepIndex < done) badge.textContent = "done";
      else if (stepIndex === done && current) {
        badge.textContent = "current";
        row.setAttribute("aria-current", "step");
      } else badge.textContent = "queued";
    }

    var next = byId("demo-next");
    if (next) next.disabled = !current;
  }

  function renderLedger() {
    var list = byId("demo-ledger");
    if (!list) return;
    list.textContent = "";
    if (!ui.sim.ledger.length) {
      var empty = el("li", null, "");
      empty.appendChild(el("time", null, "—"));
      var msg = el("span", null, "No events yet. Advance the simulation to start the hour.");
      empty.appendChild(msg);
      list.appendChild(empty);
      return;
    }
    for (var i = 0; i < ui.sim.ledger.length; i++) {
      var entry = ui.sim.ledger[i];
      var li = el("li", null, "");
      li.appendChild(el("time", null, entry.clock));
      li.appendChild(el("span", null, entry.text));
      var amt = el("span", "amt");
      if (entry.amount) {
        var sign = entry.amount.sign === "neg" ? "-" : entry.amount.sign === "pos" ? "+" : "";
        amt.textContent = sign + show(entry.amount.value, entry.amount.decimals, entry.amount.decimals === 18 ? 4 : 2) + " " + entry.amount.symbol;
        if (entry.amount.sign === "pos") amt.classList.add("pos");
        if (entry.amount.sign === "neg") amt.classList.add("neg");
      } else {
        amt.textContent = "—";
        amt.classList.add("faint");
      }
      li.appendChild(amt);
      if (entry.note) {
        var note = el("span", "note", entry.note);
        li.appendChild(note);
      }
      list.appendChild(li);
    }
    list.scrollTop = list.scrollHeight;
  }

  function renderPeg() {
    var sim = ui.sim;
    var p = sim.params;
    var usdt = mulDiv(p.avax, p.avaxUsd8, WAD) / 100n; /* AVAX wei -> USDT 6-dec */
    var deskSell = quoteSellUsdt(usdt > 0n ? usdt : 1000000n, p.price8, p.pegTinBps);
    var deskBuy = quoteBuyUsdt(sim.freelancer.kpkr > 0n ? sim.freelancer.kpkr : 1000000n, p.price8, p.pegToutBps);

    setText("demo-peg-sell-in", show(usdt, 6, 2) + " USDT");
    setText("demo-peg-sell-gross", fmtK(deskSell.gross) + " kPKR");
    setText("demo-peg-sell-fee", fmtK(deskSell.fee) + " kPKR");
    setText("demo-peg-sell-out", fmtK(deskSell.out) + " kPKR");
    setText("demo-peg-buy-in", fmtK(sim.freelancer.kpkr > 0n ? sim.freelancer.kpkr : 1000000n) + " kPKR");
    setText("demo-peg-buy-out", show(deskBuy.out, 6, 2) + " USDT");
    setText("demo-peg-buy-fee", show(deskBuy.fee, 6, 2) + " USDT");
    var batchValue = sim.settlement && sim.settlement.price > 0n ? show(mulDiv(sim.settlement.matchedA, sim.settlement.price, WAD), 6, 2) + " kPKR" : "—";
    setText("demo-peg-batch", batchValue);
  }

  function setText(id, text) {
    var node = byId(id);
    if (node) node.textContent = text;
  }

  function onNext() {
    if (!ui.sim) return;
    if (ui.sim.stepIndex >= STEPS.length) return;
    var before = snapshot();
    var result = advance(ui.sim);
    renderAll();
    pulse(changedKeys(before));
    setStatus(result.done ? "Simulation complete. " : "Step " + (result.index + 1) + " of " + STEPS.length + ": " + result.step.title + ".");
    if (result.done) stopAuto();
  }

  function onAuto() {
    var btn = byId("demo-auto");
    if (!ui.sim) return;
    if (autoTimer !== null) {
      stopAuto();
      setStatus("Auto-play paused.");
      return;
    }
    if (ui.sim.stepIndex >= STEPS.length) {
      build();
    }
    if (btn) {
      btn.setAttribute("aria-pressed", "true");
      btn.textContent = "Pause";
    }
    setStatus("Auto-play running.");
    autoTimer = setInterval(function () {
      if (!ui.sim || ui.sim.stepIndex >= STEPS.length) {
        stopAuto();
        return;
      }
      onNext();
    }, 1700);
  }

  function onReset() {
    stopAuto();
    if (build()) setStatus("Simulation reset. Step 0 of " + STEPS.length + ".");
  }

  function currentBalances() {
    var sim = ui.sim;
    return {
      client: sim.client.avax,
      freelancer: sim.freelancer.kpkr,
      lender: totalAssets(sim),
      batch: sim.batch.kpkrFees
    };
  }

  function snapshot() {
    return currentBalances();
  }

  function changedKeys(before) {
    var now = currentBalances();
    var out = {};
    for (var key in now) {
      if (!Object.prototype.hasOwnProperty.call(now, key)) continue;
      if (now[key] !== before[key]) out[key] = true;
    }
    return out;
  }

  function setStatus(text) {
    setText("demo-status", text);
  }

  function buildStepList() {
    var list = byId("demo-step-list");
    if (!list) return;
    list.textContent = "";
    for (var i = 0; i < STEPS.length; i++) {
      var row = el("li", "data-row");
      row.setAttribute("data-step", String(i));
      var label = el("span", "data-row__label");
      label.appendChild(el("strong", null, String(i + 1) + ". " + STEPS[i].label));
      var badge = el("span", "badge", "queued");
      var value = el("span", "data-row__value");
      value.appendChild(badge);
      row.appendChild(label);
      row.appendChild(value);
      list.appendChild(row);
    }
  }

  function boot() {
    if (typeof document === "undefined") return;
    if (!byId("demo-ledger")) return;

    buildStepList();
    ui = { sim: null };

    var next = byId("demo-next");
    var auto = byId("demo-auto");
    var reset = byId("demo-reset");
    if (next) next.addEventListener("click", onNext);
    if (auto) auto.addEventListener("click", onAuto);
    if (reset) reset.addEventListener("click", onReset);

    ["demo-avax", "demo-price", "demo-advance"].forEach(function (id) {
      var input = byId(id);
      if (!input) return;
      input.addEventListener("change", onReset);
    });

    if (!build()) {
      /* Inputs are prefilled and valid; this only guards a hand-edited page. */
      return;
    }
    setStatus("Ready. Step 0 of " + STEPS.length + ".");
  }

  /* ------------------------------------------------------------------------
     Exports
     ------------------------------------------------------------------------ */

  var Demo = {
    constants: {
      WAD: WAD,
      BPS: BPS,
      PRICE_SCALE: PRICE_SCALE,
      BATCH_FEE_BPS: BATCH_FEE_BPS,
      EPOCH_SECONDS: EPOCH_SECONDS,
      SIDE_BUY: SIDE_BUY,
      SIDE_SELL: SIDE_SELL
    },
    defaults: DEFAULTS,
    steps: STEPS.map(function (s) {
      return { id: s.id, label: s.label, title: s.title, desc: s.desc };
    }),
    referencePrice: referencePrice,
    clearBook: clearBook,
    claimOrder: claimOrder,
    quoteSellUsdt: quoteSellUsdt,
    quoteBuyUsdt: quoteBuyUsdt,
    drawAdvance: drawAdvance,
    hookRepay: hookRepay,
    createSim: createSim,
    advance: advance,
    runFull: runFull,
    totalAssets: totalAssets,
    timeToSettle: timeToSettle,
    formatUnits: formatUnits,
    parseUnits: parseUnits,
    selfTest: selfTest
  };

  if (typeof module === "object" && module && module.exports) {
    module.exports = Demo;
  }
  if (typeof window !== "undefined") {
    window.Demo = Demo;
    if (typeof document !== "undefined") {
      if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", boot);
      else boot();
    }
  }
})();
