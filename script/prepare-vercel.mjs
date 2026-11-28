#!/usr/bin/env node
// Prepare a copy of site/ for Vercel: node script/prepare-vercel.mjs <outDir>
// Vercel's cleanUrls serves site/app/index.html at /app (no trailing slash), so its relative
// links (assets/app.css, auction.html, ../docs.html) resolve one level too high and 404.
// Rewrite that one page to root-absolute paths. Every other page is a plain file and is fine.
import { cpSync, readFileSync, writeFileSync, rmSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const out = resolve(process.argv[2] || "vercel-out");
rmSync(out, { recursive: true, force: true });
cpSync(join(root, "site"), out, { recursive: true, filter: (p) => !p.includes(".vercel/") && !p.endsWith("/.vercel") });

const page = join(out, "app", "index.html");
let html = readFileSync(page, "utf8");
let n = 0;
html = html.replace(/\b(href|src)="([^"#:]+)((?:#[^"]*)?)"/g, (m, attr, url, hash) => {
  if (url.startsWith("/") || /^[a-z][a-z0-9+.-]*:/i.test(url)) return m;
  const abs = new URL(url, "https://x.invalid/app/");
  let p = abs.pathname + abs.search;
  if (p === "/app/index.html") p = "/app";
  if (p === "/index.html") p = "/";
  n++;
  return `${attr}="${p}${hash}"`;
});
writeFileSync(page, html);
console.log(`rewrote ${n} paths in app/index.html -> ${out}`);
