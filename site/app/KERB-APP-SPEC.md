# Kerb app/ — design + build contract

The one cluttered `dashboard.html` is replaced by a folder of **task-focused pages**, each
driving exactly one Kerb action in plain, human language. This file is the contract every
page is built against. Read it fully before editing any page.

## Who the user is

A Pakistani freelancer who got paid in dollars and wants PKR they can spend. They are NOT
a protocol engineer. They do not know what "PegModule inventory", "SellA on market 1",
"reserveCap", "SSTORE2" or "ERC-8244" mean, and they must never see those words in UI copy.
Mechanism names belong in Docs, not here.

## Information architecture

```
site/
  index.html        overview (marketing)  — plain-language pass, not in this folder
  docs.html         mechanism reference    — keeps the jargon, on purpose
  demo.html         offline walkthrough
  dashboard.html    -> redirects to app/index.html (legacy)
  app/
    index.html      Wallet hub: balances + "what do you want to do?" cards
    swap.html       Turn dollars or AVAX into PKR   (PegModule + Router + AVAX)
    auction.html    Get a better price in the hourly auction (BatchFX)
    earn.html       Lend spare PKR, earn a fee       (AdvancePool deposit/redeem)
    credit.html     Cash advance on a pending payout    (AdvancePool draw/repay)
    stocks.html     Pakistani stock exposure            (PsxTracker)
    assets/
      app.css       task-page design system (imports nothing; built on site tokens)
      app-core.js   shared window.Kerb wiring for ALL task pages
```

One idea per page. NEVER put two unrelated actions on one page. A page shows: its own hero,
the shared wallet bar, the shared balance strip, its own action panel(s), and the shared footer.

## Plain-language glossary (UI copy MUST use the right column)

| Mechanism (never shown)        | What the user sees                                              |
|--------------------------------|----------------------------------------------------------------|
| kPKR                           | PKR (kPKR)                                          |
| USDT                           | dollars (USDT)                                                 |
| PegModule / desk inventory     | the instant desk                                              |
| oracle rate                    | today's rate                                                  |
| tin / tout bps                 | desk fee                                                      |
| BatchFX / SellA / BuyA / market| the hourly auction                                            |
| epoch                          | this hour's auction / auction round                           |
| limit price                    | the worst rate you'll accept                                  |
| settle                         | close the auction                                             |
| claim fill / ticket            | collect what you won                                          |
| AdvancePool deposit / shares   | lend PKR / your lend balance                               |
| redeem                         | take your PKR back                                         |
| drawAdvance / creditLine       | cash advance / your advance limit                            |
| outstanding                    | what you owe                                                  |
| repay                          | pay back                                                      |
| PsxTracker / xOGDC             | Pakistan stock tracker (OGDC)                                 |
| attestedReserve / reserveCap   | fully backed                                                  |
| WAVAX wrap                     | (silent — never surface "wrap" to the user)                  |

## Shared wiring contract (app-core.js)

`app-core.js` replaces `dashboard.js`. It exposes the SAME behaviour but is page-agnostic:
every handler binds through `on(id, ev, fn)` which is a no-op when the id is absent, and
`setText`/`setHidden` no-op on missing ids. So a page includes ONLY the DOM ids for its own
panel; the core wires whatever is present. This is already how the code behaves — do not add
per-page guards.

Preserved from dashboard.js verbatim (logic unchanged — these fixes are load-bearing):
- MARKETS priceDp: m0=18, m1=6, m2=6. AVAX_MARKET=1. WAVAX=0xd00ae08403B9bbb9124bB305C09058E32C39A48c.
- `wrapWavaxShortfall` (WAVAX.deposit 0xd0e30db0) before a market-1 SellA / swapAvaxIn.
- `oracleLimit` returns a value for m0 only; m1/m2 require a typed limit (no stale inherit).
- redeem/shares parsed at 6 dp; AVAX at 18 dp.
- 20s refresh poll; read-only reads via public RPC when no wallet.

Runtime copy: every string `app-core.js` writes into the page (setText/toast) now follows the
glossary: fees render as % via `asPct(bps)`, token symbols via `plain(sym)` (kPKR→PKR,
USDT→dollars, WAVAX→AVAX, xOGDC→OGDC stock). Contract symbols stay in logic only.
`*-limit-wad` hints are blanked (the scaled integer is never shown).

Ownership: `app-core.js`, `app.css`, `app/index.html` and this spec are parent-owned. Page
builders do not edit them; they report needed changes. Shared styles from the legacy
dashboard inline `<style>` (`[hidden]`, `.app-status`, `.batch-tools`, `.panel .subhead`,
`.btn[aria-busy]`) now live in `app.css`.

DOM id namespace (unchanged ids, now spread across pages):
- Wallet bar (every page): `wallet-account wallet-network addr-badge switch-fuji connect-wallet refresh banner-network banner-deploy app-status app-status-text app-status-link`
- Balance strip (every page): `bal-kpkr bal-usdt bal-avax bal-xogdc bal-shares bal-shares-sub`
- swap.html: peg `peg-tab-sell peg-tab-buy peg-panel-sell peg-panel-buy form-sell sell-amount sell-out sell-fee sell-rate sell-age sell-inv sell-balance sell-allowance sell-fee-bps form-buy buy-amount buy-out buy-fee buy-rate buy-age buy-inv buy-balance buy-allowance buy-fee-bps` + AVAX `avax-dir-in avax-dir-out form-avax avax-amount avax-amount-label avax-amount-suffix avax-limit avax-limit-wad avax-estimate avax-estimate-unit avax-pay-note avax-submit avax-balance form-ticket ticket-id`
- auction.html: `batch-market batch-side batch-amount batch-amount-suffix batch-limit batch-limit-wad batch-market-note batch-pay-note batch-epoch batch-orders batch-state batch-countdown batch-settle form-order form-claim claim-epoch claim-order`
- earn.html: `form-deposit deposit-amount form-redeem redeem-shares redeem-value pool-total-assets pool-total-outstanding pool-idle pool-fee-badge pool-meter-fill pool-meter-label`
- credit.html: `form-draw draw-amount form-repay repay-amount fl-credit fl-outstanding fl-available fl-fee repay-outstanding credit-fee-badge`
- stocks.html: `psx-multiplier psx-reserve psx-supply psx-balance`
- MAX buttons anywhere: `[data-max][data-target]` with data-max in {usdt,kpkr,avax,shares,batch,outstanding,available}.

Script include order on EVERY app page (paths relative to app/):
```html
<script src="../assets/app.js" defer></script>
<script src="assets/app-core.js" defer></script>
```
`app.js` (window.Kerb API) is reused unchanged from site/assets.

## Design system (app.css)

Built on the tokens already in `../assets/styles.css` (do not redefine them; app.css may add
task-page-only tokens/classes). Hallmark Floor is mandatory and non-waivable:

1. Every colour/font goes through a `:root` token. No literal hex past the token block.
2. Never `transition: all`; never animate width/height/top/left (use transform/opacity).
3. `overflow-x: clip` on html and body. Never 100vw.
4. Image grid tracks `minmax(0,1fr)`; headings `overflow-wrap:break-word; min-width:0`.
5. Every interactive element has an instant `:focus-visible`.
6. Every animation has a `prefers-reduced-motion: reduce` fallback; content visible with JS off.
7. No invented metrics/testimonials/logos. Numbers are read from chain or labelled illustrative.
8. Labels/table-heads/nav are body face, one step smaller, sentence case, untracked. No eyebrows
   in ALL CAPS, no decorative status dots, no middle-dot meta strings, no card-in-card, no emoji-as-icon.
9. Hero headline + one sentence + primary action visible at 1280x800 without scrolling. ~80 words/screen.

Voice: warm, concrete, second person. "Turn your dollars into PKR at today's rate." Lead each
page hero with the outcome, then one sentence of how, then the action. Mirror avalanche.com tone
("Your money moves when you decide"), not a spec sheet.

Icons/illustration: inline SVG only, currentColor + the site tokens, no external assets, no emoji.
Each task page gets one small bespoke SVG that shows its idea (a desk, a clock/auction, a seed
growing, a hand with cash, a rising chart). Keep them simple and on-brand (deep green accent).

## Verification each page MUST pass
- `node --check` on app-core.js (JS validity).
- Open in a browser tab at 1280x800 and at 390x844; confirm hero fits, panel renders, no console error,
  balance strip + wallet bar present. Read-only (no wallet) must still show live chain reads.
