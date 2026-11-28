# Kerb — Spec

Kerb is a Pakistani-rupee stablecoin and settlement layer on Avalanche (Fuji testnet).
It gives Pakistani freelancers and investors a PKR-denominated on-ramp, a cheap FX
venue, cash-flow advances, and access to tokenized Pakistan-listed stocks — with the
whole frontend served on-chain (ERC-8244 `html()`), like zSwap.

## Why (ground facts)
- 2.37M PK freelancers, $1.16B FY26 freelance exports. Payout friction: Upwork 5-day
  hold, Fiverr 14-day clearance, Payoneer 1.2–4% FX, P2P-USDT→bank freezes, ESFCA 50%
  retention. They need: fast USDT→PKR, and advances against pending payouts.
- No live PKR price feed anywhere (Pyth USD/PKR "coming soon"). We run our own
  attested push oracle with circuit breakers.
- xStocks model (Backed Assets): 1:1 custodied SPV tokens, KYC/whitelist only at
  mint/redeem via Authorized Participants (APs), permissionless secondary trading,
  Chainlink Proof-of-Reserve, dividend handled by a rebasing multiplier. We mirror this
  for PSX stocks and for the kPKR reserve attestation.
- Bear-market rule: the PKR reserve NEVER holds AVAX or volatile crypto. Backing is
  USDT + off-chain HQLA attested on-chain. AVAX only ever transits (swap in → USDT/kPKR
  out), never sits in reserve.

## Components (12 contracts + mocks)
1. **kPKR** — ERC20, 6 decimals. Supply mintable only up to `reserveCap` (attested
   off-chain PKR/HQLA reserves, xStocks-style proof-of-reserve). Mint/burn gated to the
   issuer (MINTER role, held by an allowlisted authorized participant). Never minted
   against crypto. Pausable transfers. MINTER/PAUSER roles.
2. **PkrOracle** — push oracle for USD/PKR (8 dec). Guards: `maxStalePeriod`
   staleness revert, `maxDeviationBps` per-update step breaker, updater role.
3. **PegModule** — treasury FX desk for instant kPKR↔USDT, swapping from **held
   inventory only — it never mints kPKR**. Rate = oracle USD/PKR ±`tin`/`tout` fee,
   each direction bounded by the module's own token balance. This is the convenience
   instant-swap venue; it cannot inflate kPKR supply or be drained beyond its funded
   inventory. kPKR backing stays fiat and high-quality liquid assets only, not USDT.
4. **BatchFX** — generic hourly uniform-price batch auction per token pair
   (USDT/kPKR, WAVAX/kPKR, PSX/kPKR). Orders collected, cleared at one price,
   10bps protocol fee. One price per round with no priority inside a round, so there is no gas-race advantage. Makers are the liquidity here. Instant AMM pools (KerbPair) were added later and sit beside it.
   Optional per-order settlement hook (`IAdvanceHook`) for advance repayment.
5. **KerbRouter** — wraps native AVAX→WAVAX and routes into BatchFX so users
   swap AVAX↔kPKR in one tx.
6. **AdvancePool** — ERC4626 vault denominated in **kPKR**. Lenders deposit kPKR, earn
   flat advance fees. Freelancers draw a kPKR advance against an attested pending-payout
   credit line; the advance auto-repays when their incoming payout is converted to kPKR
   through BatchFX (repay-on-convert hook fires on kPKR output = Payoneer Capital
   Advance, on-chain). Hook honors `token == kPKR` only.
7. **PsxTracker** — xStocks-style tokenized PSX stock. AP-gated mint/redeem (KYC
   whitelist), permissionless transfer, dividend via `multiplier` rebasing, Chainlink-
   style PoR hook.
8. **KerbSite** — serves the dapp HTML on-chain via SSTORE2 chunks; `html()` per
   ERC-8244. Owner-settable chunks.
9. **Mocks** — MockUSDT (6 dec), MockWAVAX (deposit/withdraw) for Fuji.

## Monetization (how Kerb earns)
- PegModule `tin`/`tout` spread on every PKR↔USDT swap (earned on funded inventory).
- BatchFX 10bps fee on every cleared trade (booked per token, withdrawable by the owner only up to what was booked).
- AdvancePool flat advance fee (spread between what the freelancer pays and lender yield).
- Custody and mint/redeem spread on tokenized stocks (off-chain, mainnet design; not in the prototype contracts).
- Reserve HQLA yield (T-bills ~12%) accrues to the issuer off-chain (Circle model),
  NOT paid to kPKR holders — keeps kPKR a pure payment token and avoids a security.

## Peg defense (sustains bear market)
- kPKR only mints against attested fiat/HQLA reserves (`reserveCap`) → cannot over-issue,
  never crypto-backed.
- PegModule offers a par-rate USDT round-trip from funded inventory (tin/tout bounded) →
  anchors price without minting; drain is capped at its own balance.
- Oracle breakers (staleness + max step) stop a bad feed from mispricing swaps.
- Pausable. No AVAX/crypto in reserve → a crypto crash can't break backing (reserves are
  PKR T-bills, uncorrelated with crypto).

## Added during the hackathon: open pools
- **KerbPair**: constant-product pool between one asset and kPKR, 0.30% fee kept by liquidity providers, no owner or admin, minimum liquidity locked, reserves tracked internally and credited with `sync()` (so a stock dividend reaches liquidity providers).
- **KerbAvaxRouter**: wraps and unwraps AVAX so the AVAX/PKR pool is used with plain AVAX in one transaction.
- **KerbCommodity**: capped token (18 decimals) for gold, silver and platinum, minted up to an attested `reserveCap`.
- The hourly auction still gives a single fair price for larger or patient trades. The pools give instant swaps. They complement each other, and arbitrage keeps pool prices near the oracle and auction prices.
- Pools never pay Kerb. Kerb's revenue stays the PegModule spread, the auction fee and the advance fee.

## Out of scope (dropped, with reason)
- On-chain yield to kPKR holders: turns kPKR into a security; reserve yield is issuer
  revenue (Circle/Tether model).
- Real KYC/custody/banking integration: off-chain + testnet mocks here.
