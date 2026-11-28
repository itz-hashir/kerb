#!/usr/bin/env node
// Builds frontend/kerb.built.html: ONE self-contained document for KerbSite.html() (ERC-8244).
// Reads site/ (+ site/assets/fonts/*.woff2), writes frontend/kerb.built.html. Deterministic, offline.
//   node script/build-site.mjs
// Document layout: the first document IS the rendered index page (CSS, fonts, favicon inline).
// All other pages live in the same file as inert text blobs and are swapped in by
// script/site-router.js through hash routes (#/app/swap) with document.open/write/close.
import { readFileSync, writeFileSync, existsSync, copyFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { createHash } from "node:crypto";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const rd = (p) => readFileSync(join(root, p), "utf8").replace(/\r\n/g, "\n");
const noV = (s) => s.replace(/\?v=\d+/g, "");

// ---- routes: url path -> source file and the scripts the page ran (in original order) -------
const ROUTES = {
  "/": { file: "index.html", js: ["app", "motion", "showcase"] },
  "/docs": { file: "docs.html", js: ["app"] },
  "/demo": { file: "demo.html", js: ["app", "demo"] },
  "/pitch": { file: "pitch.html", js: ["app", "showcase"] },
  "/app": { file: "app/index.html", js: ["app", "core"], appcss: true },
  "/app/swap": { file: "app/swap.html", js: ["app", "core"], appcss: true },
  "/app/auction": { file: "app/auction.html", js: ["app", "core"], appcss: true },
  "/app/earn": { file: "app/earn.html", js: ["app", "core", "earn"], appcss: true },
  "/app/credit": { file: "app/credit.html", js: ["app", "core"], appcss: true },
  "/app/stocks": { file: "app/stocks.html", js: ["app", "core", "stocks"], appcss: true },
  "/app/pools": { file: "app/pools.html", js: ["app", "core", "pools"], appcss: true },
};
const JS = {
  app: "site/assets/app.js",
  motion: "site/assets/motion.js",
  showcase: "site/assets/showcase.js",
  core: "site/app/assets/app-core.js",
  earn: "site/app/assets/earn.js",
  stocks: "site/app/assets/stocks.js",
  pools: "site/app/assets/pools.js",
  demo: "site/assets/demo.js",
};

// ---- escaping for text inlined into <script>/<style>/text blobs ------------------------------
// enc: keep the HTML tokenizer out of trouble. dec (in the router) reverses it exactly.
const enc = (s) => s.replace(/<(!--|\/(?:script|style)|script)/gi, "<\\$1");
const assertNoPre = (name, s) => {
  if (/<\\(?:!--|\/(?:script|style)|script)/i.test(s)) throw new Error(`${name}: contains an already escaped token`);
};

// ---- fonts ----------------------------------------------------------------------------------
const FONTS = [
  ["Clash Display", 500, "clash-display-500"],
  ["Clash Display", 600, "clash-display-600"],
  ["Clash Display", 700, "clash-display-700"],
  ["Switzer", 400, "switzer-400"],
  ["Switzer", 500, "switzer-500"],
  ["Switzer", 600, "switzer-600"],
];
let fontBytes = 0;
const fontCss = FONTS.map(([fam, w, f]) => {
  const p = join(root, "site/assets/fonts", f + ".woff2");
  if (!existsSync(p)) throw new Error("missing font " + p);
  const b64 = readFileSync(p).toString("base64");
  fontBytes += b64.length;
  return `@font-face{font-family:"${fam}";font-style:normal;font-weight:${w};font-display:swap;src:url(data:font/woff2;base64,${b64}) format("woff2")}`;
}).join("\n");

// ---- CSS ------------------------------------------------------------------------------------
const cssStyles = noV(rd("site/assets/styles.css")); // starts with the Hallmark stamp
const cssApp = noV(rd("site/app/assets/app.css"));
const cssKerb = noV(rd("site/assets/kerb.css")) + "\n" + fontCss + "\n";
const cssHidden = "[hidden]{display:none !important;}";
for (const [n, s] of [["styles", cssStyles], ["app", cssApp], ["kerb", cssKerb]]) assertNoPre("css " + n, s);
if (!cssStyles.startsWith("/* Hallmark")) throw new Error("Hallmark stamp must be the first bytes of styles.css");

const favicon = "data:image/svg+xml;base64," + readFileSync(join(root, "site/favicon.svg")).toString("base64");

// ---- pages ----------------------------------------------------------------------------------
const manifest = { routes: {} };
const blobs = []; // [name, text]
let indexBody = "";
let indexHead = "";
for (const [route, r] of Object.entries(ROUTES)) {
  const src = noV(rd("site/" + r.file));
  const htmlAttrs = (src.match(/<html([^>]*)>/i) || [, ""])[1];
  const bodyM = src.match(/<body([^>]*)>([\s\S]*)<\/body>/i);
  if (!bodyM) throw new Error("no <body> in " + r.file);
  const headSrc = src.slice(0, bodyM.index);
  const metas = (headSrc.match(/<meta\b[^>]*>/gi) || []).filter((m) => !/http-equiv/i.test(m)).join("");
  const title = (headSrc.match(/<title>[\s\S]*?<\/title>/i) || [""])[0];
  const raw = `<meta charset="utf-8">${metas.replace(/<meta charset="utf-8">/i, "")}${title}<link rel="icon" type="image/svg+xml" href="${favicon}">`;
  const body = bodyM[2].replace(/<!--[\s\S]*?-->/g, "").replace(/^\s+|\s+$/g, "");
  if (route === "/") { indexBody = body; indexHead = raw; }
  assertNoPre("body " + route, body);
  blobs.push(["r:" + route, enc(body)]); // "/" is kept too: the live index DOM is mutated by scripts
  const head = [{ k: "raw", h: raw }, { k: "css", n: "css:styles" }];
  if (r.appcss) head.push({ k: "css", n: "css:app" });
  head.push({ k: "css", n: "css:kerb" });
  if (r.appcss) head.push({ k: "style", t: cssHidden });
  head.push({ k: "js", t: 'document.documentElement.classList.add("js")' });
  manifest.routes[route] = {
    file: r.file,
    htmlAttrs,
    bodyAttrs: bodyM[1],
    head,
    tail: r.js.map((j) => ({ n: "js:" + j })),
  };
}
// css blobs are looked up by the router from live <style data-k> (index) or these blobs
blobs.push(["css:app", enc(cssApp)]);
for (const k of ["earn", "stocks", "pools", "demo", "core", "showcase"]) {
  const js = noV(rd(JS[k]));
  assertNoPre("js " + k, js);
  blobs.push(["js:" + k, enc(js)]);
}
const jsApp = enc(noV(rd(JS.app)));
const jsMotion = enc(noV(rd(JS.motion)));
const jsShowcase = enc(noV(rd(JS.showcase)));
const router = rd("script/site-router.js");
if (/<\/script/i.test(router)) throw new Error("router contains </script");

// ---- assemble -------------------------------------------------------------------------------
const manifestJson = JSON.stringify(manifest).replace(/</g, "\\u003c");
const indexAttrs = manifest.routes["/"].htmlAttrs;
const out =
  `<!doctype html><html${indexAttrs}><head>${indexHead}` +
  `<style data-k="css:styles">${enc(cssStyles)}</style>` +
  `<style data-k="css:kerb">${enc(cssKerb)}</style>` +
  `<script>document.documentElement.classList.add("js")</script>` +
  `</head><body${manifest.routes["/"].bodyAttrs}>${indexBody}\n` +
  blobs.map(([n, t]) => `<script type="text/plain" data-k="${n}">${t}</script>`).join("\n") + "\n" +
  `<script type="application/json" id="k-manifest">${manifestJson}</script>\n` +
  `<script data-k="js:app">${jsApp}</script>\n` +
  `<script data-k="js:motion">${jsMotion}</script>\n` +
  `<script data-k="js:showcase-live">${jsShowcase}</script>\n` +
  `<script id="k-router">${router}</script>\n</body></html>\n`;

const legacy = join(root, "frontend/kerb.built.legacy.html");
const target = join(root, "frontend/kerb.built.html");
if (!existsSync(legacy) && existsSync(target)) copyFileSync(target, legacy);
writeFileSync(target, out);

const bytes = Buffer.byteLength(out);
const sha = createHash("sha256").update(out).digest("hex");
console.log(JSON.stringify({ output: "frontend/kerb.built.html", bytes, chunks24000: Math.ceil(bytes / 24000), fontBase64Bytes: fontBytes, sha256: sha }, null, 2));
