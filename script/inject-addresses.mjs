#!/usr/bin/env node
// Reads the Foundry broadcast for Deploy.s.sol and writes the deployed addresses into
// site/assets/app.js (ADDR block) and frontend/kerb.built.html (KERB_ADDR markers).
// Usage: node script/inject-addresses.mjs [chainId=43113]
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const chainId = process.argv[2] || "43113";
const broadcast = join(root, "broadcast/Deploy.s.sol", chainId, "run-latest.json");

const KEY_BY_CONTRACT = {
  kPKR: "kpkr",
  MockUSDT: "usdt",
  PkrOracle: "oracle",
  PegModule: "pegModule",
  BatchFX: "batchFx",
  KerbRouter: "router",
  AdvancePool: "advancePool",
  PsxTracker: "psxTracker",
  KerbSite: "kerbSite",
};

const run = JSON.parse(readFileSync(broadcast, "utf8"));
const addr = {};
for (const tx of run.transactions) {
  const key = KEY_BY_CONTRACT[tx.contractName];
  if (tx.transactionType === "CREATE" && key) addr[key] = tx.contractAddress;
}
const missing = Object.values(KEY_BY_CONTRACT).filter((k) => !addr[k]);
if (missing.length) throw new Error(`broadcast lacks addresses for: ${missing.join(", ")}`);

const keys = Object.values(KEY_BY_CONTRACT);
const body = (list, indent) =>
  list.map((k) => `${indent}${k}: "${addr[k]}"`).join(",\n");

// site/assets/app.js: replace the `var ADDR = { ... };` block.
const appPath = join(root, "site/assets/app.js");
const app = readFileSync(appPath, "utf8");
const appRe = /var ADDR = \{[\s\S]*?\n  \};/;
if (!appRe.test(app)) throw new Error("ADDR block not found in app.js");
writeFileSync(appPath, app.replace(appRe, `var ADDR = {\n${body(keys, "    ")}\n  };`));

// frontend/kerb.built.html: the on-chain copy (KerbSite is not needed inside it).
const srcPath = join(root, "frontend/kerb.html");
const src = readFileSync(srcPath, "utf8");
const START = "/*KERB_ADDR_START*/";
const END = "/*KERB_ADDR_END*/";
const s = src.indexOf(START);
const e = src.indexOf(END);
if (s < 0 || e < s || src.indexOf(START, s + 1) >= 0) throw new Error("KERB_ADDR markers missing or duplicated");
const onchain = keys.filter((k) => k !== "kerbSite");
const built = src.slice(0, s + START.length) + `var ADDR = {\n${body(onchain, "  ")}\n};` + src.slice(e);
writeFileSync(join(root, "frontend/kerb.built.html"), built);

console.log(JSON.stringify(addr, null, 2));
console.log(`kerb.built.html: ${Buffer.byteLength(built)} bytes`);
