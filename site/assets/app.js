/* ==========================================================================
   Kerb — shared application script
   Plain browser JS. No dependencies, no build step, no network resources.

   Exposes window.Kerb:
     config      Fuji network + ADDR map (fill ADDR at deploy)
     wallet      connect / chain helpers over raw window.ethereum
     calldata    hand-written ABI encoder (selector + padded words)
     read        eth_call helpers for kPKR, oracle, PegModule, AdvancePool
     quote       PegModule swap math, matching src/PegModule.sol
     fmt         amount / address formatting
     send        eth_sendTransaction wrapper
     toast       small transient status messages
   ========================================================================== */

(function () {
  "use strict";

  /* ------------------------------------------------------------------------
     Configuration
     Replace every zero address with the deployed Fuji address before shipping.
     The UI detects zero/unset addresses and stays in read-only preview mode.
     ------------------------------------------------------------------------ */

  var CHAIN = {
    id: 43113,
    hex: "0xa869",
    name: "Avalanche Fuji",
    rpc: "https://api.avax-test.network/ext/bc/C/rpc",
    explorer: "https://testnet.snowtrace.io",
    currency: { name: "Avalanche", symbol: "AVAX", decimals: 18 }
  };

  var ADDR = {
    kpkr: "0xda410cc1de0a2461567133065a8c420ba4710ffe",
    usdt: "0xe84f226ed7cf2cd16ca4992a3bcb1e4c5b33fcb1",
    oracle: "0xcbf3e98458a1e8263c945b1aace3a37e67d925ee",
    pegModule: "0xdc16294e8ea02a8dcbf28775c17465b6de8e7af5",
    batchFx: "0x0c576d8f590e3f61f4c7b05d490ea497ca665df9",
    router: "0x2cadac0b644b034732956e159a4e18b5b27cf111",
    advancePool: "0xbad00e63a585fafd25456583a095d9cd67bd8da5",
    kerbPool: "0xbb26c059889b9335d180645a1625fadb72c5fc15",
    wavax: "0xd00ae08403b9bbb9124bb305c09058e32c39a48c",
    poolAvax: "0x220f6de8fe19627f9428d2d11af001363765b5f8",
    avaxRouter: "0x653b2f3428f55339dd6f310dd0221de526a8065c",
    kXAU: "0x4d0c458a155e3bc0add12b0a7c4189606e0c4c40",
    kXAG: "0xae37faf4a3a0d2a6ecd91421862a47db88dc48fe",
    kXPT: "0x0a2fe303564a1a3e630b7bc2f0d5f11544ceb8d5",
    poolGold: "0xcb20945af27fc13ee4bae122ebe94e7cadf4a255",
    poolSilver: "0x6acbf77c21238a1cf4e47746ee74f3b520a7b8e6",
    poolPlatinum: "0x070badfb360cea81e192638b4e10518aef3fe8cd",
    xHUBC: "0xcf85230022c974da7bf875cc822b089b2e7d5a09",
    xLUCK: "0xd8f0b711381b7623945224c2387acf3e68e8c648",
    poolOGDC: "0xfa9db899386834e5ab5ef16048513530a2d21553",
    poolHUBC: "0x8217033953b2f7874e8852a17ee9ee7279200b76",
    poolLUCK: "0xa19092b11410516c9b8910dcfc4feb2c62e300a8",
    psxFeed: "0x0d6b428e30d064431ba8caed7be5c94c46f7ff92",
    psxTracker: "0xc6bca4f6d996f6eac5eeb12062251a099dcf1ece",
    kerbSite: "0x4e4c544dac174c505524ce90ae00f8b099590048"
  };

  /* 4-byte selectors (computed with `cast sig` from the Solidity sources) */
  var SEL = {
    balanceOf: "0x70a08231",
    getOrder: "0x209c0b36",
    settlementOf: "0x79900229",
    rolesOf: "0x2de94807",
    mintUsdt: "0x40c10f19",
    avaxSwapIn: "0x732d799b",
    avaxSwapOut: "0x24ad2c11",
    avaxAdd: "0xe4fa92e3",
    avaxRemove: "0xdd354bbe",
    poolAdd: "0xb576468e",
    poolRemove: "0xe39b0eb5",
    poolSwap: "0xa6220b66",
    poolReserves: "0x75172a8b",
    poolQuote: "0x8f79306e",
    feedLatest: "0x52bfe789",
    mintShares: "0x40c10f19",
    redeemShares: "0x1e9a6950",
    totalSupply: "0x18160ddd",
    decimals: "0x313ce567",
    reserveCap: "0x2223a5da",
    price: "0xa035b1fe",
    latest: "0x52bfe789",
    updatedAt: "0x7519ab50",
    maxStalePeriod: "0x7361e5ff",
    tin: "0x568d4b6f",
    tout: "0xfae036d5",
    inventory: "0x15d52a5c",
    creditLine: "0x1c3536e7",
    outstanding: "0xde58bafa",
    availableCredit: "0x5886216f",
    drawAdvance: "0xc0d3afbe",
    repay: "0x371fd8e6",
    sellUsdt: "0xe03754bd",
    buyUsdt: "0xd2a649cd",
    approve: "0x095ea7b3",
    allowance: "0xdd62ed3e",
    submitOrder: "0x44dc8274",
    settle: "0x8df82800",
    claim: "0xefa9a9be",
    timeToSettle: "0x6f3eca3d",
    currentEpoch: "0x0593aae7",
    orderCount: "0x84387623",
    swapAvaxIn: "0x696114bc",
    swapAvaxOut: "0x483766b6",
    claimFor: "0xbd2fb91d",
    ticketCount: "0xcfbd900f",
    deposit: "0x6e553f65",
    redeem: "0xba087652",
    totalAssets: "0x01e1d114",
    convertToAssets: "0x07a2d13a",
    totalOutstanding: "0x16078d04",
    idleLiquidity: "0x92f6b31c",
    feeBps: "0x24a9d853",
    multiplier: "0x1b3ed722",
    attestedReserve: "0x84859051",
    chunkCount: "0xf91f0937",
    html: "0x33c34ac3"
  };

  var FALLBACK = {
    price8: "27642000000", /* USD/PKR 276.42 at 8 decimals */
    tinBps: 30,
    toutBps: 30,
    feeBps: 200
  };

  var ZERO = /^0x0{40}$/i;

  function isAddress(value) {
    return typeof value === "string" && /^0x[0-9a-fA-F]{40}$/.test(value);
  }

  function isConfigured(value) {
    return isAddress(value) && !ZERO.test(value);
  }

  function anyConfigured() {
    return Object.keys(ADDR).some(function (k) {
      return isConfigured(ADDR[k]);
    });
  }

  /* ------------------------------------------------------------------------
     Formatting
     ------------------------------------------------------------------------ */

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
    if (maxDp != null) {
      frac = frac.slice(0, maxDp);
    }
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

  function shortAddr(addr) {
    if (!isAddress(addr)) return "";
    return addr.slice(0, 6) + "…" + addr.slice(-4);
  }

  function fmtPkr6(value) {
    return formatUnits(value, 6, 2);
  }

  function nowClock() {
    var d = new Date();
    return d.toTimeString().slice(0, 8);
  }

  /* ------------------------------------------------------------------------
     Calldata encoder
     ------------------------------------------------------------------------ */

  function padWord(hexNo0x) {
    return hexNo0x.padStart(64, "0");
  }

  function wordAddress(addr) {
    if (!isAddress(addr)) throw new Error("Invalid address: " + addr);
    return padWord(addr.toLowerCase().slice(2));
  }

  function wordUint(value) {
    var v = BigInt(value);
    if (v < 0n) throw new Error("Negative uint");
    return padWord(v.toString(16));
  }

  function encodeCall(selector, words) {
    return selector + (words || []).join("");
  }

  /**
   * Call descriptors. Each returns { to, data } ready for eth_call or
   * eth_sendTransaction. Reads throw only on malformed local config.
   */
  var calldata = {
    balanceOf: function (token, owner) {
      return { to: token, data: encodeCall(SEL.balanceOf, [wordAddress(owner)]) };
    },
    allowance: function (token, owner, spender) {
      return {
        to: token,
        data: encodeCall(SEL.allowance, [wordAddress(owner), wordAddress(spender)])
      };
    },
    totalSupply: function (token) {
      return { to: token, data: SEL.totalSupply };
    },
    reserveCap: function (token) {
      return { to: token, data: SEL.reserveCap };
    },
    decimals: function (token) {
      return { to: token, data: SEL.decimals };
    },
    oraclePrice: function (oracle) {
      return { to: oracle, data: SEL.price };
    },
    oracleLatest: function (oracle) {
      return { to: oracle, data: SEL.latest };
    },
    tin: function (peg) {
      return { to: peg, data: SEL.tin };
    },
    tout: function (peg) {
      return { to: peg, data: SEL.tout };
    },
    pegInventory: function (peg) {
      return { to: peg, data: SEL.inventory };
    },
    creditLine: function (pool, user) {
      return { to: pool, data: encodeCall(SEL.creditLine, [wordAddress(user)]) };
    },
    outstanding: function (pool, user) {
      return { to: pool, data: encodeCall(SEL.outstanding, [wordAddress(user)]) };
    },
    availableCredit: function (pool, user) {
      return { to: pool, data: encodeCall(SEL.availableCredit, [wordAddress(user)]) };
    },
    psxMultiplier: function (tracker) {
      return { to: tracker, data: SEL.multiplier };
    },
    psxReserve: function (tracker) {
      return { to: tracker, data: SEL.attestedReserve };
    },
    approve: function (token, spender, amount) {
      return {
        to: token,
        data: encodeCall(SEL.approve, [wordAddress(spender), wordUint(amount)])
      };
    },
    sellUsdt: function (peg, usdtIn, to) {
      return {
        to: peg,
        data: encodeCall(SEL.sellUsdt, [wordUint(usdtIn), wordAddress(to)])
      };
    },
    buyUsdt: function (peg, kpkrIn, to) {
      return {
        to: peg,
        data: encodeCall(SEL.buyUsdt, [wordUint(kpkrIn), wordAddress(to)])
      };
    },
    drawAdvance: function (pool, amount) {
      return { to: pool, data: encodeCall(SEL.drawAdvance, [wordUint(amount)]) };
    },
    repay: function (pool, amount) {
      return { to: pool, data: encodeCall(SEL.repay, [wordUint(amount)]) };
    },
    /* side: 0 = BuyA (pays tokenB), 1 = SellA (pays tokenA). limitPrice is a wad. */
    submitOrder: function (batch, marketId, side, amount, limitPrice) {
      return {
        to: batch,
        data: encodeCall(SEL.submitOrder, [
          wordUint(marketId),
          wordUint(side),
          wordUint(amount),
          wordUint(limitPrice)
        ])
      };
    },
    settle: function (batch, marketId) {
      return { to: batch, data: encodeCall(SEL.settle, [wordUint(marketId)]) };
    },
    claim: function (batch, marketId, epoch, orderId) {
      return {
        to: batch,
        data: encodeCall(SEL.claim, [wordUint(marketId), wordUint(epoch), wordUint(orderId)])
      };
    },
    timeToSettle: function (batch, marketId) {
      return { to: batch, data: encodeCall(SEL.timeToSettle, [wordUint(marketId)]) };
    },
    currentEpoch: function (batch, marketId) {
      return { to: batch, data: encodeCall(SEL.currentEpoch, [wordUint(marketId)]) };
    },
    orderCount: function (batch, marketId, epoch) {
      return {
        to: batch,
        data: encodeCall(SEL.orderCount, [wordUint(marketId), wordUint(epoch)])
      };
    },
    /* Payable: value = AVAX in wei. Market 1 is WAVAX/kPKR. */
    swapAvaxIn: function (router, marketId, limitPrice, valueWei) {
      return {
        to: router,
        value: "0x" + BigInt(valueWei).toString(16),
        data: encodeCall(SEL.swapAvaxIn, [wordUint(marketId), wordUint(limitPrice)])
      };
    },
    /* kPKR -> native AVAX: approve tokenB (kPKR) to the router first. Market 1 is WAVAX/kPKR. */
    swapAvaxOut: function (router, marketId, amountIn, limitPrice) {
      return {
        to: router,
        data: encodeCall(SEL.swapAvaxOut, [wordUint(marketId), wordUint(amountIn), wordUint(limitPrice)])
      };
    },
    poolAdd: function (pool, maxK, maxU, minShares, to) {
      return { to: pool, data: encodeCall(SEL.poolAdd, [wordUint(maxK), wordUint(maxU), wordUint(minShares), wordAddress(to)]) };
    },
    poolRemove: function (pool, shares, minK, minU, to) {
      return { to: pool, data: encodeCall(SEL.poolRemove, [wordUint(shares), wordUint(minK), wordUint(minU), wordAddress(to)]) };
    },
    poolSwap: function (pool, tokenIn, amountIn, minOut, to) {
      return { to: pool, data: encodeCall(SEL.poolSwap, [wordAddress(tokenIn), wordUint(amountIn), wordUint(minOut), wordAddress(to)]) };
    },
    /* MockUSDT is an open faucet on the testnet: anyone can mint test dollars to themselves. */
    mintTest: function (token, to, amount) {
      return { to: token, data: encodeCall(SEL.mintUsdt, [wordAddress(to), wordUint(amount)]) };
    },
    /* KerbAvaxRouter: plain AVAX in or out of the AVAX/PKR pool. valueWei is the AVAX sent. */
    avaxSwapIn: function (router, minOut, to, valueWei) {
      return { to: router, value: "0x" + BigInt(valueWei).toString(16), data: encodeCall(SEL.avaxSwapIn, [wordUint(minOut), wordAddress(to)]) };
    },
    avaxSwapOut: function (router, amountIn, minOut, to) {
      return { to: router, data: encodeCall(SEL.avaxSwapOut, [wordUint(amountIn), wordUint(minOut), wordAddress(to)]) };
    },
    avaxAdd: function (router, maxKpkr, minShares, to, valueWei) {
      return { to: router, value: "0x" + BigInt(valueWei).toString(16), data: encodeCall(SEL.avaxAdd, [wordUint(maxKpkr), wordUint(minShares), wordAddress(to)]) };
    },
    avaxRemove: function (router, shares, minAvax, minKpkr, to) {
      return { to: router, data: encodeCall(SEL.avaxRemove, [wordUint(shares), wordUint(minAvax), wordUint(minKpkr), wordAddress(to)]) };
    },
    poolReserves: function (pool) { return { to: pool, data: SEL.poolReserves }; },
    poolQuote: function (pool, tokenIn, amountIn) {
      return { to: pool, data: encodeCall(SEL.poolQuote, [wordAddress(tokenIn), wordUint(amountIn)]) };
    },
    getOrder: function (batch, marketId, epoch, orderId) {
      return { to: batch, data: encodeCall(SEL.getOrder, [wordUint(marketId), wordUint(epoch), wordUint(orderId)]) };
    },
    settlementOf: function (batch, marketId, epoch) {
      return { to: batch, data: encodeCall(SEL.settlementOf, [wordUint(marketId), wordUint(epoch)]) };
    },
    rolesOf: function (token, who) {
      return { to: token, data: encodeCall(SEL.rolesOf, [wordAddress(who)]) };
    },
    mintShares: function (token, to, shares) {
      return { to: token, data: encodeCall(SEL.mintShares, [wordAddress(to), wordUint(shares)]) };
    },
    redeemShares: function (token, from, shares) {
      return { to: token, data: encodeCall(SEL.redeemShares, [wordAddress(from), wordUint(shares)]) };
    },
    claimFor: function (router, ticketId) {
      return { to: router, data: encodeCall(SEL.claimFor, [wordUint(ticketId)]) };
    },
    deposit: function (pool, assets, receiver) {
      return {
        to: pool,
        data: encodeCall(SEL.deposit, [wordUint(assets), wordAddress(receiver)])
      };
    },
    redeem: function (pool, shares, receiver, owner) {
      return {
        to: pool,
        data: encodeCall(SEL.redeem, [wordUint(shares), wordAddress(receiver), wordAddress(owner)])
      };
    },
    convertToAssets: function (pool, shares) {
      return { to: pool, data: encodeCall(SEL.convertToAssets, [wordUint(shares)]) };
    }
  };

  /* ------------------------------------------------------------------------
     Wallet (raw window.ethereum)
     ------------------------------------------------------------------------ */

  var state = {
    account: null,
    chainId: null,
    provider: null
  };

  function provider() {
    return (typeof window !== "undefined" && window.ethereum) || null;
  }

  function emit(detail) {
    if (typeof window === "undefined") return;
    window.dispatchEvent(new CustomEvent("kerb:wallet", { detail: detail }));
  }

  function addFuji() {
    var p = provider();
    if (!p) return Promise.reject(new Error("No wallet detected"));
    return p.request({
      method: "wallet_addEthereumChain",
      params: [
        {
          chainId: CHAIN.hex,
          chainName: CHAIN.name,
          nativeCurrency: CHAIN.currency,
          rpcUrls: [CHAIN.rpc],
          blockExplorerUrls: [CHAIN.explorer]
        }
      ]
    });
  }

  function switchToFuji() {
    var p = provider();
    if (!p) return Promise.reject(new Error("No wallet detected"));
    return p
      .request({
        method: "wallet_switchEthereumChain",
        params: [{ chainId: CHAIN.hex }]
      })
      .catch(function (err) {
        if (err && (err.code === 4902 || err.code === -32603)) {
          return addFuji().then(function () {
            return p.request({
              method: "wallet_switchEthereumChain",
              params: [{ chainId: CHAIN.hex }]
            });
          });
        }
        throw err;
      });
  }

  async function getChainId() {
    var p = provider();
    if (!p) return null;
    var hex = await p.request({ method: "eth_chainId" });
    return parseInt(hex, 16);
  }

  async function connect() {
    var p = provider();
    if (!p) {
      throw new Error(
        "No Ethereum wallet found. Install a browser wallet, or use the demo without one."
      );
    }
    var accounts = await p.request({ method: "eth_requestAccounts" });
    if (!accounts || !accounts.length) {
      throw new Error("The wallet returned no accounts.");
    }
    var chainId = await getChainId();
    if (chainId !== CHAIN.id) {
      await switchToFuji();
      chainId = await getChainId();
    }
    state.provider = p;
    state.account = accounts[0];
    state.chainId = chainId;
    emit({ type: "connect", account: state.account, chainId: chainId });
    return { account: state.account, chainId: chainId };
  }

  function watch() {
    var p = provider();
    if (!p || !p.on) return;
    p.on("accountsChanged", function (accounts) {
      state.account = (accounts && accounts[0]) || null;
      emit({ type: "accounts", account: state.account });
    });
    p.on("chainChanged", function (hex) {
      state.chainId = parseInt(hex, 16);
      emit({ type: "chain", chainId: state.chainId });
    });
    p.on("disconnect", function () {
      state.account = null;
      state.chainId = null;
      emit({ type: "disconnect" });
    });
  }

  /* ------------------------------------------------------------------------
     eth_call / eth_sendTransaction
     ------------------------------------------------------------------------ */

  /* JSON-RPC against the public Fuji endpoint, used for reads when no wallet is
     connected to Fuji, so read-only visitors still see live data. */
  var rpcId = 0;
  var RPC_FALLBACKS = [
    CHAIN.rpc,
    "https://avalanche-fuji-c-chain-rpc.publicnode.com"
  ];
  var rpcPick = 0;
  async function rpc(method, params) {
    var lastErr;
    for (var n = 0; n < RPC_FALLBACKS.length; n++) {
      var url = RPC_FALLBACKS[(rpcPick + n) % RPC_FALLBACKS.length];
      try {
        var ctl = new AbortController();
        var timer = setTimeout(function () { ctl.abort(); }, 8000);
        var res = await fetch(url, {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ jsonrpc: "2.0", id: ++rpcId, method: method, params: params }),
          signal: ctl.signal
        });
        clearTimeout(timer);
        var body = await res.json();
        if (body.error) {
          /* the node answered: a revert is a real answer, not a reason to try another node */
          var re = new Error(body.error.message || "RPC error");
          re.code = body.error.code; re.data = body.error.data; re.answered = true;
          throw re;
        }
        rpcPick = (rpcPick + n) % RPC_FALLBACKS.length; /* stick with the one that worked */
        return body.result;
      } catch (e) {
        if (e && e.answered && !/rate limit|too many|unauthorized|api key/i.test(e.message)) throw e;
        lastErr = e;
      }
    }
    throw lastErr || new Error("RPC unavailable");
  }

  function readRequest(method, params) {
    var p = state.provider || provider();
    if (p && Number(state.chainId) === CHAIN.id) return p.request({ method: method, params: params });
    return rpc(method, params);
  }

  async function ethCall(to, data, block) {
    return readRequest("eth_call", [{ to: to, data: data }, block || "latest"]);
  }

  function hexToBigInt(hex) {
    if (!hex || hex === "0x") return 0n;
    return BigInt(hex);
  }

  async function readUint(to, data) {
    var res = await ethCall(to, data);
    return hexToBigInt(res);
  }

  /* PSX share-price feed: latest() returns (price with 8 decimals, updatedAt). */
  async function readFeed() {
    try {
      var hex = await ethCall(ADDR.psxFeed, SEL.feedLatest);
      if (!hex || hex.length < 130) return null;
      var p = BigInt("0x" + hex.slice(2, 66)), t = BigInt("0x" + hex.slice(66, 130));
      return p > 0n ? { price: p, at: Number(t) } : null;
    } catch (e) { return null; }
  }

  /* Convenience readers. Each returns a BigInt (or null when unavailable). */
  var read = {
    psxPrice: readFeed,
    kpkrBalance: function (owner) {
      return readUint(ADDR.kpkr, calldata.balanceOf(ADDR.kpkr, owner).data);
    },
    usdtBalance: function (owner) {
      return readUint(ADDR.usdt, calldata.balanceOf(ADDR.usdt, owner).data);
    },
    kpkrSupply: function () {
      return readUint(ADDR.kpkr, calldata.totalSupply(ADDR.kpkr).data);
    },
    reserveCap: function () {
      return readUint(ADDR.kpkr, calldata.reserveCap(ADDR.kpkr).data);
    },
    oraclePrice: function () {
      return readUint(ADDR.oracle, calldata.oraclePrice(ADDR.oracle).data);
    },
    oracleUpdatedAt: async function () {
      var res = await ethCall(ADDR.oracle, SEL.updatedAt);
      return hexToBigInt(res);
    },
    pegFees: async function () {
      var tin = await readUint(ADDR.pegModule, SEL.tin);
      var tout = await readUint(ADDR.pegModule, SEL.tout);
      return { tin: Number(tin), tout: Number(tout) };
    },
    creditLine: function (user) {
      return readUint(ADDR.advancePool, calldata.creditLine(ADDR.advancePool, user).data);
    },
    outstanding: function (user) {
      return readUint(ADDR.advancePool, calldata.outstanding(ADDR.advancePool, user).data);
    },
    availableCredit: function (user) {
      return readUint(ADDR.advancePool, calldata.availableCredit(ADDR.advancePool, user).data);
    },
    psxMultiplier: function () {
      return readUint(ADDR.psxTracker, SEL.multiplier);
    }
  };

  async function send(tx) {
    var p = state.provider || provider();
    if (!p) throw new Error("Connect a wallet first");
    if (!state.account) {
      /* wallet was authorised on an earlier visit: pick the account up silently */
      var known = await p.request({ method: "eth_accounts" });
      if (!known || !known.length) throw new Error("Connect a wallet first");
      state.account = known[0];
      state.provider = p;
    }
    var payload = Object.assign({ from: state.account }, tx);
    return p.request({ method: "eth_sendTransaction", params: [payload] });
  }

  /* Polls until the tx is mined. Resolves the receipt; rejects on revert or timeout. */
  async function waitForReceipt(hash, timeoutMs) {
    var p = state.provider || provider();
    if (!p) throw new Error("No wallet provider");
    var deadline = Date.now() + (timeoutMs || 120000);
    while (Date.now() < deadline) {
      var r = await p.request({ method: "eth_getTransactionReceipt", params: [hash] });
      if (r) {
        if (r.status === "0x0") throw new Error("Transaction reverted on-chain.");
        return r;
      }
      await new Promise(function (res) { setTimeout(res, 1500); });
    }
    throw new Error("Timed out waiting for confirmation.");
  }

  function errorText(err) {
    if (!err) return "Something went wrong. Check your wallet’s activity before trying again.";
    if (err.code === 4001) return "You cancelled in your wallet. Nothing was sent.";
    if (err.code === 4100) return "Your wallet isn’t connected to this site. Connect it and try again.";
    if (err.code === -32002) return "Your wallet already has a request open. Check it and try again.";
    if (err.friendly) return err.friendly;
    var msg = err.message || (err.data && err.data.message) || String(err);
    if (/round ended/i.test(msg)) return "This hour's round had ended. Try once more and Kerb will close it for you.";
    if (/user (rejected|denied)/i.test(msg)) return "You cancelled in your wallet. Nothing was sent.";
    if (/insufficient funds/i.test(msg)) return "Not enough AVAX to pay the network fee.";
    if (/connect a wallet|no wallet provider|no wallet detected/i.test(msg)) return "Connect a wallet first.";
    if (/no ethereum wallet found/i.test(msg)) return "No wallet found in this browser. Install one such as Core or MetaMask, or try the demo without one.";
    if (/returned no accounts/i.test(msg)) return "Your wallet didn’t share an account. Unlock it and try again.";
    if (/timed out/i.test(msg)) return "This is taking longer than usual. Check your wallet for the latest status.";
    /* raw node / contract text (reverts, custom errors) stays in the console only */
    if (typeof console !== "undefined") console.error("Kerb transaction error:", err);
    if (/reverted on-chain/i.test(msg)) return "It didn’t go through. Only the small network fee was used. Check the amount and try again.";
    if (/revert/i.test(msg)) return "It wouldn’t go through, so nothing was sent. Check the amount and try again.";
    return "Something went wrong. Check your wallet’s activity before trying again.";
  }

  /* ------------------------------------------------------------------------
     PegModule math — mirrors src/PegModule.sol exactly
       sell USDT: gross = usdtIn * price / 1e8;  out = gross - gross*tin/1e4
       buy  USDT: gross = kpkrIn * 1e8 / price;  out = gross - gross*tout/1e4
     All values are BigInt base units (6 decimals for both tokens).
     ------------------------------------------------------------------------ */

  var PRICE_SCALE = 100000000n; /* 1e8 */
  var BPS = 10000n;

  function quoteSellUsdt(usdtIn, price8, tinBps) {
    var gross = (usdtIn * price8) / PRICE_SCALE;
    var fee = (gross * BigInt(tinBps)) / BPS;
    return { gross: gross, fee: fee, out: gross - fee };
  }

  function quoteBuyUsdt(kpkrIn, price8, toutBps) {
    var gross = (kpkrIn * PRICE_SCALE) / price8;
    var fee = (gross * BigInt(toutBps)) / BPS;
    return { gross: gross, fee: fee, out: gross - fee };
  }

  function effectiveRate(price8) {
    /* PKR per USD as a display string with 2 decimals */
    return formatUnits(price8, 8, 2);
  }

  /* ------------------------------------------------------------------------
     UI utilities
     ------------------------------------------------------------------------ */

  function toast(message, kind) {
    if (typeof document === "undefined") return;
    var stack = document.querySelector(".toast-stack");
    if (!stack) {
      stack = document.createElement("div");
      stack.className = "toast-stack";
      stack.setAttribute("role", "status");
      stack.setAttribute("aria-live", "polite");
      document.body.appendChild(stack);
    }
    var el = document.createElement("div");
    el.className = "toast" + (kind === "error" ? " toast--error" : "");
    el.textContent = message;
    stack.appendChild(el);
    setTimeout(function () {
      el.style.opacity = "0";
      el.style.transition = "opacity 200ms ease";
      setTimeout(function () {
        if (el.parentNode) el.parentNode.removeChild(el);
      }, 220);
    }, kind === "error" ? 6500 : 4200);
  }

  function copyText(text) {
    if (navigator.clipboard && navigator.clipboard.writeText) {
      return navigator.clipboard.writeText(text);
    }
    return Promise.reject(new Error("Clipboard unavailable"));
  }

  /* Mobile navigation: one accessible disclosure, closes on link or Escape. */
  function initNav() {
    var toggle = document.querySelector("[data-menu-toggle]");
    var nav = document.querySelector("[data-nav]");
    if (!toggle || !nav) return;

    function setOpen(open) {
      nav.classList.toggle("is-open", open);
      toggle.setAttribute("aria-expanded", String(open));
      document.body.classList.toggle("nav-open", open);
    }

    toggle.addEventListener("click", function () {
      setOpen(!nav.classList.contains("is-open"));
    });

    nav.addEventListener("click", function (event) {
      var link = event.target.closest("a");
      if (link) setOpen(false);
    });

    document.addEventListener("keydown", function (event) {
      if (event.key === "Escape" && nav.classList.contains("is-open")) {
        setOpen(false);
        toggle.focus();
      }
    });

    window.addEventListener("resize", function () {
      if (window.innerWidth > 900 && nav.classList.contains("is-open")) {
        setOpen(false);
      }
    });
  }

  function initCopyButtons() {
    var buttons = document.querySelectorAll("[data-copy]");
    Array.prototype.forEach.call(buttons, function (btn) {
      btn.addEventListener("click", function () {
        var value = btn.getAttribute("data-copy");
        copyText(value)
          .then(function () {
            btn.setAttribute("aria-label", "Copied");
            toast("Copied " + shortAddr(value) + " to the clipboard.");
          })
          .catch(function () {
            toast("The browser blocked clipboard access.", "error");
          });
      });
    });
  }

  function initYear() {
    var nodes = document.querySelectorAll("[data-year]");
    Array.prototype.forEach.call(nodes, function (n) {
      n.textContent = String(new Date().getFullYear());
    });
  }

  function initAddressSlots() {
    var nodes = document.querySelectorAll("[data-addr]");
    Array.prototype.forEach.call(nodes, function (n) {
      var key = n.getAttribute("data-addr");
      var value = ADDR[key];
      if (isConfigured(value)) {
        n.textContent = shortAddr(value);
        n.setAttribute("data-copy", value);
        n.title = value;
      } else {
        n.textContent = "not deployed";
        n.classList.add("faint");
      }
    });
  }

  /* ------------------------------------------------------------------------
     Wiring + export
     ------------------------------------------------------------------------ */

  function init() {
    initNav();
    initCopyButtons();
    initYear();
    initAddressSlots();
    watch();
    emit({ type: "ready", hasProvider: !!provider() });
  }

  var Kerb = {
    config: {
      chain: CHAIN,
      ADDR: ADDR,
      SEL: SEL,
      fallback: FALLBACK,
      isConfigured: isConfigured,
      anyConfigured: anyConfigured
    },
    wallet: {
      provider: provider,
      connect: connect,
      addFuji: addFuji,
      switchToFuji: switchToFuji,
      getChainId: getChainId,
      state: state,
      watch: watch
    },
    calldata: calldata,
    read: read,
    ethCall: ethCall,
    hexToBigInt: hexToBigInt,
    send: send,
    rpc: rpc,
    waitForReceipt: waitForReceipt,
    readUint: readUint,
    quote: {
      sellUsdt: quoteSellUsdt,
      buyUsdt: quoteBuyUsdt,
      effectiveRate: effectiveRate,
      PRICE_SCALE: PRICE_SCALE,
      BPS: BPS
    },
    fmt: {
      units: formatUnits,
      parse: parseUnits,
      pkr: fmtPkr6,
      addr: shortAddr,
      clock: nowClock
    },
    toast: toast,
    copy: copyText,
    errorText: errorText,
    isAddress: isAddress
  };

  if (typeof window !== "undefined") {
    window.Kerb = Kerb;
    if (document.readyState === "loading") {
      document.addEventListener("DOMContentLoaded", init);
    } else {
      init();
    }
  }
})();
