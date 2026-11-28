# Kerb

Kerb is a place to buy PKR stablecoin (`kPKR`, 6 decimals) with other crypto, on Avalanche. Swap USDT or AVAX for digital PKR at today's rate, join an hourly auction for a better price, lend PKR, take an advance against a payout, trade tokenized Pakistani stocks, or add to open pools for AVAX, gold, silver, platinum and stocks. The whole app is also served from a contract (`KerbSite.html()`, ERC-8244).

Status: prototype of the real application, running on Avalanche Fuji (chainId 43113). The test dollars, the reserve figure and the metal and stock tokens are testnet scaffolding for the mainnet design.

## Try it in two minutes

1. Open the app. The on-chain copy is `KerbSite.html()` (steps below). A hosted copy runs from `site/` with `python3 -m http.server -d site`.
2. Connect a wallet that is on Avalanche Fuji (the page offers a one-click switch). Use the Core or MetaMask browser on a phone.
3. Get test money: the **Get test AVAX** button opens the Avalanche faucet, and **Get 1,000 test dollars** mints free test USDT to your wallet.
4. On **Get PKR**, swap dollars for PKR at the desk rate (oracle rate, 0.30% fee). On **Pools**, swap AVAX for PKR and back in one step.
5. No wallet? `demo.html` runs the same flows as a simulation.

## Pitch and demo script

See [docs/pitch.md](docs/pitch.md).

## Architecture

- **MockUSDT** — test USDT token (6 decimals) standing in for bridged USDT on Fuji.
- **kPKR** — reserve-backed PKR stablecoin (6 decimals). Supply can only grow up to an attested `reserveCap`, and is never minted against crypto.
- **PkrOracle** — PKR/USD price feed, 1e8-scaled.
- **PegModule** — instant USDT ↔ kPKR from funded inventory at the oracle price, with a 0.30% fee each way. It never mints.
- **BatchFX** — hourly uniform-price FX auction (markets: 0 USDT/kPKR, 1 WAVAX/kPKR, 2 OGDC/kPKR), 48 orders per round, 0.10% fee, fees are booked per token and are the only thing the owner can withdraw.
- **KerbRouter** — AVAX ↔ kPKR via BatchFX (`swapAvaxIn`/`swapAvaxOut`) plus permissionless `claimFor`.
- **AdvancePool** — ERC-4626 kPKR vault funding freelancer invoice advances (`drawAdvance`/`repay`).
- **PsxTracker** — xStocks-style tokenized PSX share with a dividend multiplier, minted only by an authorized participant up to an attested reserve.
- **KerbPair / KerbAvaxRouter / KerbCommodity** — open constant-product pools against kPKR for AVAX, metals and stocks, a router so people can use plain AVAX, and a custody-capped token for each metal.
- **KerbSite** — ERC-8244 on-chain site exposing the dapp through `html()`.

## Live deployment

Network: Avalanche Fuji testnet (chainId **43113**). Deployer: [`0x9d1C0A06C2f2e61955A61dAcDd7ACf542097f472`](https://testnet.snowtrace.io/address/0x9d1C0A06C2f2e61955A61dAcDd7ACf542097f472).

| Name | Address | Snowtrace |
| --- | --- | --- |
| MockUSDT | `0xe84F226eD7CF2cD16cA4992A3Bcb1E4C5b33FcB1` | [link](https://testnet.snowtrace.io/address/0xe84F226eD7CF2cD16cA4992A3Bcb1E4C5b33FcB1) |
| kPKR | `0xda410CC1DE0a2461567133065a8C420BA4710FFe` | [link](https://testnet.snowtrace.io/address/0xda410CC1DE0a2461567133065a8C420BA4710FFe) |
| PkrOracle | `0xcbf3e98458a1e8263c945B1aACE3a37E67d925Ee` | [link](https://testnet.snowtrace.io/address/0xcbf3e98458a1e8263c945B1aACE3a37E67d925Ee) |
| PegModule | `0xdc16294e8Ea02a8DCbf28775c17465B6dE8e7AF5` | [link](https://testnet.snowtrace.io/address/0xdc16294e8Ea02a8DCbf28775c17465B6dE8e7AF5) |
| BatchFX | `0x0c576D8f590e3F61f4C7B05d490ea497Ca665Df9` | [link](https://testnet.snowtrace.io/address/0x0c576D8f590e3F61f4C7B05d490ea497Ca665Df9) |
| KerbRouter | `0x2CaDAc0b644B034732956E159a4e18b5B27Cf111` | [link](https://testnet.snowtrace.io/address/0x2CaDAc0b644B034732956E159a4e18b5B27Cf111) |
| AdvancePool | `0xbaD00e63A585fafd25456583A095d9cd67bd8da5` | [link](https://testnet.snowtrace.io/address/0xbaD00e63A585fafd25456583A095d9cd67bd8da5) |
| PsxTracker | `0xc6bca4F6d996F6EAC5eeB12062251A099DCf1ecE` | [link](https://testnet.snowtrace.io/address/0xc6bca4F6d996F6EAC5eeB12062251A099DCf1ecE) |
| KerbSite | `0x4e4c544DAC174C505524cE90Ae00f8b099590048` | [link](https://testnet.snowtrace.io/address/0x4e4c544DAC174C505524cE90Ae00f8b099590048) |

Pools and price feed (added during the hackathon). Every pool is a constant-product pool with a 0.30% fee that goes to the people who add liquidity. None has an owner or admin.

| Name | Address |
| --- | --- |
| KerbPool (kPKR/USDT) | `0xbb26c059889b9335d180645a1625fadb72c5fc15` |
| AVAX/PKR pool | `0x220f6De8fe19627F9428D2d11AF001363765B5F8` |
| KerbAvaxRouter (use plain AVAX with the AVAX pool) | `0x653b2f3428F55339dD6F310DD0221de526A8065C` |
| Gold/PKR pool, token kXAU | `0xcb20945aF27fc13eE4BAE122eBe94e7cadf4a255`, `0x4d0C458a155E3bc0Add12b0a7c4189606E0C4C40` |
| Silver/PKR pool, token kXAG | `0x6aCBf77c21238a1CF4e47746ee74F3B520A7b8E6`, `0xaE37fAF4a3A0d2A6eCd91421862A47db88Dc48FE` |
| Platinum/PKR pool, token kXPT | `0x070BAdFb360Cea81E192638b4e10518aEF3fE8CD`, `0x0A2fe303564a1A3e630B7bc2f0D5f11544ceB8d5` |
| OGDC/PKR pool (xOGDC is the PsxTracker above) | `0xfA9DB899386834E5Ab5ef16048513530A2d21553` |
| HUBC/PKR pool, token xHUBC | `0x8217033953B2F7874E8852a17Ee9eE7279200b76`, `0xCF85230022c974da7bF875Cc822B089b2E7d5A09` |
| LUCK/PKR pool, token xLUCK | `0xA19092b11410516c9b8910DCfc4feB2c62e300a8`, `0xd8F0B711381B7623945224c2387AcF3e68e8C648` |
| PsxFeed (OGDC share price) | `0x0D6B428e30d064431BA8caED7BE5c94c46f7fF92` |

PsxFeed is a second `PkrOracle` instance. `/root/.kerb/bin/psx_feed.py` reads the last close from the public PSX company page and pushes it with a push-only key (cron, every 30 minutes on weekdays). The gold, silver, platinum and extra stock tokens are testnet stand-ins issued by the deployer up to a self-set reserve cap. There is no real custody or KYC.

`forge test` passes 162/162. The on-chain `html()` on `KerbSite` returns the built site byte-for-byte (609,920 bytes), verified on Fuji.

## Hosted site

Temporary preview: https://kent-hugo-map-onto.trycloudflare.com (Cloudflare quick tunnel to a local `python3 -m http.server --bind 127.0.0.1 --directory site 8731`, started 2026-11-28). It works only while that host keeps both the server and `cloudflared tunnel --url http://127.0.0.1:8731` running, and the URL changes on every restart. The earlier anonymous Vercel preview returned 403 Forbidden to visitors and was dropped. To serve it yourself, run the two commands above; `site/.vercelignore` still applies if you deploy from a logged-in Vercel account.

The contract serves the full new site as one document (609,920 bytes, 26 chunks, fonts embedded, no external requests). Pages are hash routes: `#/` (overview), `#/docs`, `#/demo`, `#/app`, `#/app/swap`, `#/app/auction`, `#/app/earn`, `#/app/credit`, `#/app/stocks`, `#/app/pools`. Rebuild with `node script/build-site.mjs`, then publish with `PublishSite.s.sol`. The previous single-file build is kept as `frontend/kerb.built.legacy.html`. Read it from the contract:

```bash
cast call 0x4e4c544DAC174C505524cE90Ae00f8b099590048 'html()(string)'
```

## Commands

```bash
# Build and test
forge build
forge test

# Deploy the full contract set to Fuji (requires DEPLOYER_PK in env)
forge script script/Deploy.s.sol --rpc-url $FUJI_RPC --broadcast --slow

# Inject deployed addresses (chainId 43113) into the site and frontend
node script/inject-addresses.mjs 43113

# Publish the built site on-chain to KerbSite
KERB_SITE=0x4e4c544DAC174C505524cE90Ae00f8b099590048 \
  forge script script/PublishSite.s.sol --rpc-url $FUJI_RPC --broadcast

# Preview the static site locally
python3 -m http.server -d site
```

## Repo layout

```
src/        Solidity: kPKR, PkrOracle, PegModule, BatchFX, KerbRouter, AdvancePool, PsxTracker,
            KerbPool, KerbPair, KerbAvaxRouter, KerbCommodity, KerbSite; interfaces/, mocks/
test/       Foundry tests (13 suites, fuzz and invariant tests for the pools)
script/     Deploy.s.sol, DeployPool(s).s.sol, DeployBatch.s.sol, DeployPsxFeed.s.sol,
            PublishSite.s.sol, build-site.mjs (single-file build), site-router.js
offchain/   fx_feed.py (USD/PKR to PkrOracle), psx_feed.py (OGDC price to PsxFeed)
site/       Static dapp: index, docs, demo, app/{swap,auction,earn,pools,credit,stocks}.html
frontend/   kerb.built.html (the single document served by KerbSite)
docs/       spec.md, plan.md, pitch.md
```

Run the two feed scripts with `UPDATER_ENV` pointing at a file that holds a push-only `UPDATER_PK` (see `offchain/README.md`). Read the on-chain site with `cast call 0x4e4c544DAC174C505524cE90Ae00f8b099590048 'html()(string)'` and save the output as `index.html`.

## License

MIT, see `LICENSE`.
