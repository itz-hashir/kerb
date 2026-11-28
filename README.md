# Kerb

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Live site](https://img.shields.io/badge/live-vercel--kerb.vercel.app-0b3d2e.svg)](https://vercel-kerb.vercel.app)
[![Network: Avalanche Fuji](https://img.shields.io/badge/network-Avalanche%20Fuji%20(43113)-e84142.svg)](#deployed-contracts)

Kerb lets you buy PKR stablecoin with other crypto. Swap USDT or AVAX for `kPKR` at today's rate, then lend it, borrow against a payout, hold tokens that track Pakistani stocks and metals, or add to a pool and collect swap fees. It runs on Avalanche, and the website itself is served by a contract.

It started at BASECAMP 2026 (Avalanche Team1 and GDGoC GIKI) with a simple gap. A crypto trader has no easy way into Pakistani rupees, and unless you have a local brokerage account you cannot reach the Pakistan Stock Exchange at all. Kerb is a working prototype of the application that would close that gap, and everything below runs on the Fuji testnet today.

![How Kerb connects your wallet, the kPKR token and the reserve behind it](docs/img/how-it-works.png)

## What you can do

- Swap USDT for kPKR and back at the desk. The rate comes from the oracle and the fee is 0.30% each way.
- Join the hourly auction. Orders collect for an hour and everyone in the round settles at one price, with up to 48 orders per round.
- Swap in open pools that pair kPKR with AVAX, gold, silver, platinum and three PSX stocks (OGDC, HUBC, LUCK). Liquidity providers keep the 0.30% fee, and the pool contracts have no owner.
- Lend into an ERC-4626 vault, or draw a cash advance against a payout that is on its way. The vault is repaid from the auction proceeds.
- Hold a tracker token for OGDC, HUBC or LUCK with a price feed and a dividend multiplier.
- Read the whole app from the chain. `KerbSite.html()` returns it as one HTML document, so a single contract call is enough.

## Try it in two minutes

1. Open the live site at https://vercel-kerb.vercel.app. The same app is also served by the contract itself, see [Read the site from the contract](#read-the-site-from-the-contract). For a local copy, run `python3 -m http.server -d site` and open `http://localhost:8000`.
2. Connect a wallet on Avalanche Fuji. The page offers a one-click network switch. On a phone, use the Core or MetaMask browser.
3. Press **Get test AVAX** (it opens the Avalanche faucet), then **Get 1,000 test dollars** (it mints free test USDT to your wallet).
4. On **Get PKR**, swap the test dollars for kPKR. On **Pools**, swap AVAX for kPKR and back.
5. No wallet? Open `demo.html`. It runs the same flows as a simulation in your browser.

The three-minute demo script is in [docs/pitch.md](docs/pitch.md).

## How it works

| Contract | Job |
| --- | --- |
| `kPKR` | PKR stablecoin, 6 decimals. Supply can only grow up to an attested `reserveCap`, and it is never minted against crypto. Peer transfers can be paused. |
| `PkrOracle` | USD/PKR price, 1e8 scaled. Rejects a price older than 3 days or one that jumps more than 5% in a single update. A second instance carries the OGDC share price. |
| `PegModule` | Instant USDT to kPKR desk that trades from funded inventory at the oracle price. It never mints. |
| `BatchFX` | Hourly uniform-price auction. Markets: 0 USDT/kPKR, 1 WAVAX/kPKR, 2 xOGDC/kPKR. Fees are booked per token and are the only thing the owner can withdraw. |
| `KerbRouter` | Lets people pay in plain AVAX through BatchFX, with a permissionless `claimFor`. |
| `AdvancePool` | ERC-4626 kPKR vault. Freelancers draw advances against credit lines, and repayment is taken from auction proceeds. |
| `PsxTracker` | A tokenized PSX share with a dividend multiplier. It is minted up to an attested reserve. |
| `KerbPair` | Open constant-product pool, one per asset. It tracks reserves itself and measures deposits by balance difference, so rebasing stock tokens are safe. `sync()` credits dividends to liquidity providers. |
| `KerbAvaxRouter` | Lets users send plain AVAX to the AVAX pool. |
| `KerbCommodity` | Custody-capped token for each metal (gold, silver, platinum). |
| `KerbPool` | The first kPKR/USDT pool. |
| `KerbSite` | ERC-8244 host that serves the dapp from `html()`. |

Design notes and the full specification are in [docs/spec.md](docs/spec.md). The business case, the reserve model and the bear-market plan are on the Pitch page of the site (`#/pitch`), with the sources it cites.

## Key numbers

| | Value |
| --- | --- |
| Desk fee | 0.30% each way (`tin` and `tout` are 30 bps) |
| Auction fee | 0.10%, one round per hour, 48 orders per round |
| Pool fee | 0.30%, kept in the pool for liquidity providers |
| Advance fee | 2% once, credit line set per wallet |
| FX feed | USD/PKR pushed every 6 hours from a public rate source |
| Stock feed | OGDC last close pushed every 30 minutes on weekdays |
| Test suite | 162 Foundry tests in 13 suites, with fuzz and invariant tests for the pools |
| Auction gas | `settle` with 48 orders uses about 2.64M gas, well under the 15M block limit |

## Deployed contracts

Everything is on Avalanche Fuji, chain ID **43113**. The deployer and owner is [`0x9d1C…f472`](https://testnet.snowtrace.io/address/0x9d1C0A06C2f2e61955A61dAcDd7ACf542097f472). Each address below has contract code on Fuji, and each matches the address table the app uses.

### Core

| Contract | Address |
| --- | --- |
| MockUSDT | [`0xe84F226eD7CF2cD16cA4992A3Bcb1E4C5b33FcB1`](https://testnet.snowtrace.io/address/0xe84F226eD7CF2cD16cA4992A3Bcb1E4C5b33FcB1) |
| kPKR | [`0xda410CC1DE0a2461567133065a8C420BA4710FFe`](https://testnet.snowtrace.io/address/0xda410CC1DE0a2461567133065a8C420BA4710FFe) |
| PkrOracle (USD/PKR) | [`0xcbf3e98458a1e8263c945B1aACE3a37E67d925Ee`](https://testnet.snowtrace.io/address/0xcbf3e98458a1e8263c945B1aACE3a37E67d925Ee) |
| PegModule | [`0xdc16294e8Ea02a8DCbf28775c17465B6dE8e7AF5`](https://testnet.snowtrace.io/address/0xdc16294e8Ea02a8DCbf28775c17465B6dE8e7AF5) |
| BatchFX | [`0x0c576D8f590e3F61f4C7B05d490ea497Ca665Df9`](https://testnet.snowtrace.io/address/0x0c576D8f590e3F61f4C7B05d490ea497Ca665Df9) |
| KerbRouter | [`0x2CaDAc0b644B034732956E159a4e18b5B27Cf111`](https://testnet.snowtrace.io/address/0x2CaDAc0b644B034732956E159a4e18b5B27Cf111) |
| AdvancePool | [`0xbaD00e63A585fafd25456583A095d9cd67bd8da5`](https://testnet.snowtrace.io/address/0xbaD00e63A585fafd25456583A095d9cd67bd8da5) |
| KerbSite | [`0x4e4c544DAC174C505524cE90Ae00f8b099590048`](https://testnet.snowtrace.io/address/0x4e4c544DAC174C505524cE90Ae00f8b099590048) |

### Pools

| Pool | Pool address | Token address |
| --- | --- | --- |
| kPKR/USDT (KerbPool) | [`0xbb26C059889B9335d180645A1625fadB72c5fc15`](https://testnet.snowtrace.io/address/0xbb26C059889B9335d180645A1625fadB72c5fc15) | MockUSDT, above |
| AVAX/kPKR | [`0x220f6De8fe19627F9428D2d11AF001363765B5F8`](https://testnet.snowtrace.io/address/0x220f6De8fe19627F9428D2d11AF001363765B5F8) | WAVAX [`0xd00ae08403B9bbb9124bB305C09058E32C39A48c`](https://testnet.snowtrace.io/address/0xd00ae08403B9bbb9124bB305C09058E32C39A48c) |
| Gold/kPKR | [`0xcb20945aF27fc13eE4BAE122eBe94e7cadf4a255`](https://testnet.snowtrace.io/address/0xcb20945aF27fc13eE4BAE122eBe94e7cadf4a255) | kXAU [`0x4d0C458a155E3bc0Add12b0a7c4189606E0C4C40`](https://testnet.snowtrace.io/address/0x4d0C458a155E3bc0Add12b0a7c4189606E0C4C40) |
| Silver/kPKR | [`0x6aCBf77c21238a1CF4e47746ee74F3B520A7b8E6`](https://testnet.snowtrace.io/address/0x6aCBf77c21238a1CF4e47746ee74F3B520A7b8E6) | kXAG [`0xaE37fAF4a3A0d2A6eCd91421862A47db88Dc48FE`](https://testnet.snowtrace.io/address/0xaE37fAF4a3A0d2A6eCd91421862A47db88Dc48FE) |
| Platinum/kPKR | [`0x070BAdFb360Cea81E192638b4e10518aEF3fE8CD`](https://testnet.snowtrace.io/address/0x070BAdFb360Cea81E192638b4e10518aEF3fE8CD) | kXPT [`0x0A2fe303564a1A3e630B7bc2f0D5f11544ceB8d5`](https://testnet.snowtrace.io/address/0x0A2fe303564a1A3e630B7bc2f0D5f11544ceB8d5) |
| OGDC/kPKR | [`0xfA9DB899386834E5Ab5ef16048513530A2d21553`](https://testnet.snowtrace.io/address/0xfA9DB899386834E5Ab5ef16048513530A2d21553) | xOGDC (PsxTracker) [`0xc6bca4F6d996F6EAC5eeB12062251A099DCf1ecE`](https://testnet.snowtrace.io/address/0xc6bca4F6d996F6EAC5eeB12062251A099DCf1ecE) |
| HUBC/kPKR | [`0x8217033953B2F7874E8852a17Ee9eE7279200b76`](https://testnet.snowtrace.io/address/0x8217033953B2F7874E8852a17Ee9eE7279200b76) | xHUBC [`0xCF85230022c974da7bF875Cc822B089b2E7d5A09`](https://testnet.snowtrace.io/address/0xCF85230022c974da7bF875Cc822B089b2E7d5A09) |
| LUCK/kPKR | [`0xA19092b11410516c9b8910DCfc4feB2c62e300a8`](https://testnet.snowtrace.io/address/0xA19092b11410516c9b8910DCfc4feB2c62e300a8) | xLUCK [`0xd8F0B711381B7623945224c2387AcF3e68e8C648`](https://testnet.snowtrace.io/address/0xd8F0B711381B7623945224c2387AcF3e68e8C648) |

### Helpers

| Contract | Address |
| --- | --- |
| KerbAvaxRouter (plain AVAX into the AVAX pool) | [`0x653b2f3428F55339dD6F310DD0221de526A8065C`](https://testnet.snowtrace.io/address/0x653b2f3428F55339dD6F310DD0221de526A8065C) |
| PsxFeed (OGDC share price, a second PkrOracle) | [`0x0D6B428e30d064431BA8caED7BE5c94c46f7fF92`](https://testnet.snowtrace.io/address/0x0D6B428e30d064431BA8caED7BE5c94c46f7fF92) |

The first BatchFX and KerbRouter were replaced during the hackathon. A gas test showed the original auction could not settle 128 orders in one block, so the cap is now 48. The addresses above are the live ones.

### Read the site from the contract

```bash
cast call 0x4e4c544DAC174C505524cE90Ae00f8b099590048 'html()(string)' \
  --rpc-url https://avalanche-fuji-c-chain-rpc.publicnode.com
```

The output is the whole app as one document (about 739 KB in 31 chunks, fonts embedded, no external requests). Save it as `index.html` and open it. The pages are hash routes: `#/`, `#/pitch`, `#/docs`, `#/demo`, `#/app` and `#/app/{swap,auction,earn,credit,stocks,pools}`.

## Run it yourself

You need [Foundry](https://book.getfoundry.sh/) and Node 18 or newer. The Solidity libraries are vendored in `lib/`, so a plain clone builds.

```bash
git clone https://github.com/itz-hashir/kerb.git && cd kerb

forge build
forge test                      # 162 tests

python3 -m http.server -d site  # preview the static site

node script/build-site.mjs      # rebuild frontend/kerb.built.html
```

To deploy your own copy, put `DEPLOYER_PK` in a `.env` file (it is gitignored) and run:

```bash
forge script script/Deploy.s.sol --rpc-url $FUJI_RPC --broadcast --slow
node script/inject-addresses.mjs 43113
KERB_SITE=<your KerbSite> forge script script/PublishSite.s.sol --rpc-url $FUJI_RPC --broadcast
```

The two price feeds are small Python scripts in `offchain/`. They use a push-only key that can call `setPrice` and nothing else. See [offchain/README.md](offchain/README.md).

## What is real and what is scaffolding

The contracts, the fee and price rules, the auction maths, the pools and the app are real and tested. The demo page runs the same integer arithmetic as the contracts.

Some parts are testnet stand-ins. USDT is a mock with an open faucet. The reserve figure, the metal tokens and the extra stock tokens are set by the deployer, and there is no custody, identity check or licence yet.

In production kPKR is meant to be fully backed by PKR cash and short government bills, with the reserve published and checked by an independent firm. The Pitch page covers that model, how the price is held, and what happens in a bear market. Nothing here is an offer of securities, deposits or investment advice.

Known limits you will hit in a demo:

- The AVAX pool is small (about 0.2 AVAX), so keep test trades near 0.004 AVAX.
- Orders sent through `KerbRouter` skip the advance auto-repay. Use the Advance page for loans.
- Only buy swaps were exercised for the platinum, HUBC and LUCK pools.
- The app has been tested with a mock wallet on a forked chain, not yet in a phone wallet.

## Repo layout

```
src/        Solidity contracts, interfaces/ and mocks/
test/       Foundry tests (13 suites)
script/     Deploy, publish and site-build scripts; gen_diagrams.py draws the SVGs
offchain/   fx_feed.py (USD/PKR) and psx_feed.py (OGDC price)
site/       The dapp: overview, pitch, docs, demo and app/ pages
frontend/   kerb.built.html, the single document that KerbSite serves
docs/       spec.md, plan.md, pitch.md and img/
```

## License

MIT. See [LICENSE](LICENSE).
