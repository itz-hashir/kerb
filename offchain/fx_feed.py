#!/usr/bin/env python3
"""Pushes the USD/PKR rate to the Kerb PkrOracle on Fuji.

Source: open.er-api.com (free, no key). The contract still enforces its own limits: a push is
rejected if it moves the price more than `maxDeviationBps` from the last one, and reads revert when
the last push is older than `maxStalePeriod`. This script only ever holds the push-only UPDATER key.

  UPDATER_ENV=/root/.kerb/updater.env python3 offchain/fx_feed.py
cron:  7 */6 * * *  /usr/bin/python3 /path/to/offchain/fx_feed.py >> /root/.kerb/fx_feed.log 2>&1
"""
import os, sys, json, time, subprocess, urllib.request

ORACLE = os.environ.get("KERB_ORACLE", "0xcbf3e98458a1e8263c945B1aACE3a37E67d925Ee")
RPC = os.environ.get("FUJI_RPC", "https://avalanche-fuji-c-chain-rpc.publicnode.com")
ENV = os.environ.get("UPDATER_ENV", "/root/.kerb/updater.env")
REFRESH_AFTER = int(os.environ.get("REFRESH_AFTER", 6 * 3600))  # re-push an unchanged rate this often so it never goes stale


def cast(*a):
    r = subprocess.run(["cast", *a], capture_output=True, text=True, timeout=90)
    return r.returncode, (r.stdout + r.stderr).strip()


key = dict(l.strip().split("=", 1) for l in open(ENV) if "=" in l)["UPDATER_PK"]
rate = json.load(urllib.request.urlopen("https://open.er-api.com/v6/latest/USD", timeout=25))["rates"]["PKR"]
if not (100 < rate < 1000):
    sys.exit(f"implausible USD/PKR {rate}")
new = int(round(rate * 1e8))

rc, out = cast("call", ORACLE, "latest()(uint256,uint256)", "--rpc-url", RPC)
cur, upd = (int(out.split()[0]), int(out.split()[2])) if rc == 0 else (0, 0)
age = time.time() - upd
if cur:
    dev = abs(new - cur) * 10000 // cur
    if dev > 500:  # the contract's per-push limit; step toward the target instead of being rejected
        new = cur + (cur * 450 // 10000) * (1 if new > cur else -1)
    elif dev == 0 and age < REFRESH_AFTER:
        print(f"unchanged {cur / 1e8:.4f}, {int(age)}s old"); sys.exit(0)
rc, out = cast("send", ORACLE, "setPrice(uint256)", str(new), "--private-key", key, "--rpc-url", RPC)
print("posted" if rc == 0 else "FAILED", f"{new / 1e8:.4f} (market {rate:.4f})", [l for l in out.splitlines() if l.startswith(("status", "transactionHash", "Error"))])
sys.exit(0 if rc == 0 else 1)
