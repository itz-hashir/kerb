# Kerb: 3-minute pitch and live demo script

## One sentence

Kerb is where you buy PKR stablecoin with the crypto you already hold, on Avalanche, at a fair rate you can see before you sign.

## The problem (20 seconds)

Pakistani freelancers and investors are paid in USDT, AVAX or dollars and need rupees. Today they wait days for a platform hold, lose 1 to 4 percent at the converter, or risk a frozen bank account on a peer-to-peer trade. There is no on-chain PKR with a rate you can check.

## The demo (2 minutes), in this order

Before you start: wallet on Fuji, a few cents of test AVAX, the app open on **Get PKR**.

1. **Get test money (10 s).** Tap **Get 1,000 test dollars**. Say: "It is a test network, so this is free."
2. **Swap dollars for PKR (30 s).** Enter 100. Point at the rate (PKR 276.6 per dollar from the on-chain oracle) and the 0.30% fee. Confirm. Open the transaction link. Say: "One transaction, the rate and the fee are on the screen before I sign."
3. **Swap AVAX for PKR in one step (30 s).** Open **Pools**, AVAX. Sell 0.01 AVAX. Say: "Plain AVAX in, PKR out, no waiting. The pool pays its 0.30% fee to whoever adds liquidity."
4. **Show the better price (20 s).** Open **Get a better price**. Say: "Every hour everyone trades at one clearing price, so nobody can jump the queue. This is the hourly auction." Show the countdown and the last settled round.
5. **Show it lives on-chain (20 s).** Show `KerbSite.html()` on the explorer or the `cast call` output. Say: "This page itself is served by a contract. There is no web server to take down."
6. **One more thing (10 s).** Open **Pools** and switch to Gold or OGDC. Say: "The same pool contract lists metals and Pakistani stocks against PKR."

## Why Avalanche (15 seconds)

Calls cost cents and confirm in about two seconds, which is what makes an hourly auction and small swaps practical. AVAX is a first-class asset in the app, and the site itself runs from a C-Chain contract.

## What is next (15 seconds)

A regulated PKR issuer and licensed custody on mainnet, a bank or exchange off-ramp for kPKR, and a payout-verified advance for freelancers.

## If something goes wrong

- Wallet on the wrong network: press **Switch to Fuji** in the banner.
- Swap says it would fail: check you have test dollars and a little test AVAX for fees.
- No wallet or a bad connection: run `demo.html`, it simulates the same flows.
- The advance page needs a credit limit that the team sets per wallet. Skip it live and mention it in one line.

## Facts to have ready

- Network: Avalanche Fuji, chainId 43113. Contracts are listed in the README.
- Tests: 162 Foundry tests pass, including fuzz and invariant tests for the pools.
- The USD/PKR oracle is pushed every 6 hours by a push-only key. A push cannot move the price more than 5 percent, and reads revert when it goes stale.
