# Kerb: 3-minute pitch and live demo script

## One sentence

Kerb is where you buy PKR stablecoin with the crypto you already hold, on Avalanche, at a fair rate you can see before you sign.

## The problem (20 seconds)

Pakistani freelancers and investors are paid in USDT, AVAX or dollars and need rupees. Today they wait days for a platform hold, lose 1 to 4 percent at the converter, or risk a frozen bank account on a peer-to-peer trade. There is no on-chain PKR with a rate you can check before you sign.

## The demo (2 minutes 10 seconds), in this order

Before you start: wallet connected on Fuji with a few cents of test AVAX, the app open on **Get PKR**, and the first USDT approval already done (it saves one wallet prompt on stage).

1. **Get test money (10 s).** Tap **Get 1,000 test dollars**. Say: "It is a test network, so this is free."
2. **Swap dollars for PKR (30 s).** Enter 100. Point at the rate (about PKR 276.6 per dollar from the on-chain oracle) and the 0.30% fee. Confirm. Open the transaction link. Say: "The rate and the fee are on the screen before I sign. First time it is two taps, allow then swap."
3. **Swap AVAX for PKR in one step (30 s).** Open **Pools**, AVAX. Sell 0.004 AVAX. Say: "Plain AVAX in, PKR out, no waiting. The pool is small on purpose, so I keep the trade small. The 0.30% fee goes to whoever adds to the pool."
4. **Show the hourly auction (20 s).** Open **Auction**. Show the countdown and the line "Last round cleared at ...". Say: "Every hour, everyone in the round trades at one price. There is no priority inside a round. The fee is 0.10%."
5. **Show it lives on-chain (20 s).** Say: "This page is served by a contract, `KerbSite.html()`. There is no web server to take down." Show the contract on the explorer and the byte count (about ~722 KB). Do not scroll the raw output.
6. **One more thing (20 s).** In **Pools**, switch to Gold and buy 100 PKR of gold. Say: "The same pool contract lists metals and Pakistani stocks against PKR."

## Why Avalanche (15 seconds)

Calls cost cents and confirm in about two seconds, which is what makes small swaps and an hourly auction practical. AVAX is a first-class asset in the app, and the whole site is served from a C-Chain contract.

## How Kerb earns (10 seconds)

The instant desk charges 0.30% each way on inventory the treasury funds. The auction charges 0.10%. Advances charge a flat 2%. Pools bring in users and pay their fee to liquidity providers.

## What is next (15 seconds)

A licensed PKR issuer and custody on mainnet, a bank or exchange off-ramp for kPKR, and a payout-verified advance for freelancers.

## If something goes wrong

- Wallet on the wrong network: press **Switch to Fuji** in the wallet bar.
- Swap says it would fail: check you have test dollars and a little test AVAX for fees.
- Rate banner "being refreshed": the oracle update is late. The auction and pools still work.
- No wallet or a bad connection: run `demo.html`, it simulates the same flows.
- The advance page needs a credit limit that the team sets per wallet. Skip it live and mention it in one line.

## Facts to have ready

- Network: Avalanche Fuji, chainId 43113. Contracts are listed in the README.
- Tests: 162 Foundry tests pass, including fuzz and invariant tests for the pools.
- The USD/PKR oracle is pushed every 6 hours by a push-only key. A push cannot move the price more than 5 percent, and reads revert when it goes stale (3 days).
- The auction holds at most 48 orders per round. Router orders skip the advance auto-repay hook, so demo auto-repay on the direct USDT market only.

## Leave-behind

Point judges at the Pitch page (`#/pitch`) for the reserve model, how PKR is balanced, the bear-market plan and the roadmap. It cites Tether, xStocks, the Federal Reserve note on USDC and PVARA.
