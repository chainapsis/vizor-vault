import { origin, routes } from "../routes.js";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import pages from "../chapters.json" with { type: "json" };
const read = (file) => readFileSync(file, "utf8");
const get = async (path) => {
  const response = await fetch("http://127.0.0.1:3880" + path);
  assert.equal(response.status, 200, path);
  if (
    ["/llms.txt", "/llms-full.txt", "/developers.txt"].includes(path) ||
    path.endsWith(".md")
  )
    assert.equal(response.headers.get("x-robots-tag"), "noindex", path);
  return response.text();
};
const full = await get("/llms-full.txt");
assert.match(await get("/llms.txt"), /```rust/);
assert.equal(pages.filter((p) => p.section === "Developers").length, 11);
assert.equal(pages.length, 25);
const index = await get("/llms.txt");
let includes = 0,
  links = 0;
const docs = new Map();
for (const { slug, raw } of pages) {
  docs.set(routes[slug], await get(routes[slug]));
  assert.equal(await get("/" + slug + ".md"), raw);
  assert(full.includes(raw.trim()));
  assert(index.includes(origin + "/" + slug + ".md"), slug);
  if (!pages.find((p) => p.slug === slug && p.section === "Developers"))
    continue;
  const source = read("content/developers/" + slug + ".md");
  for (const [, path, name] of source.matchAll(
    /\{\{#include (.+?):(\w+)\}\}/g,
  )) {
    const snippet = read("content/developers/" + path)
      .split("ANCHOR: " + name + "\n")[1]
      .split("ANCHOR_END: " + name)[0]
      .split("\n")
      .slice(0, -1)
      .join("\n")
      .trim();
    assert(snippet && raw.includes(snippet), name);
    includes++;
  }
}
assert.equal(includes, 16);

const developers = await get("/developers.txt");
for (const page of pages)
  assert.equal(
    developers.includes(page.raw.trim()),
    page.section === "Developers",
    page.slug,
  );
const map = await get("/sitemap.xml");
assert.equal(map.match(/<loc>/g).length, 25);
assert(
  (await get("/robots.txt")).includes("Sitemap: " + origin + "/sitemap.xml"),
);
const cards = new Set();
const descriptions = new Set();
for (const { slug, url, parts } of pages) {
  const page = docs.get(url);
  assert(map.includes("<loc>" + origin + url + "</loc>"));
  assert.equal(
    new URL(page.match(/rel="canonical" href="([^"]+)"/)[1]).href,
    origin + url,
  );
  assert.equal(
    new URL(page.match(/property="og:url" content="([^"]+)"/)[1]).href,
    origin + url,
  );
  assert(
    page.includes('type="text/markdown" href="' + origin + "/" + slug + '.md"'),
    slug,
  );
  assert.equal((page.match(/<h1[ >]/g) || []).length, 1, slug);
  const data = JSON.parse(
    page.match(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/)[1],
  );
  assert(
    data["@graph"].some(
      (e) => e["@type"] === (slug === "home" ? "WebSite" : "BreadcrumbList"),
    ),
  );
  descriptions.add(page.match(/<meta name="description" content="([^"]+)"/)[1]);
  const path = "/cards/" + slug + ".png";
  const img = await fetch("http://127.0.0.1:3880" + path);
  assert.equal(img.headers.get("content-type"), "image/png");
  const buf = Buffer.from(await img.arrayBuffer());
  assert.equal(buf.readUInt32BE(16), 1200);
  assert.equal(buf.readUInt32BE(20), 630);
  cards.add(buf.toString("base64"));
  assert(page.includes('property="og:image" content="' + origin + path + '"'));
  for (const part of parts.filter((p) => p.url)) {
    assert(page.includes('id="' + part.url.slice(1) + '"'), slug + part.url);
    if (slug !== "home")
      assert(page.includes('data-section="' + part.url.slice(1) + '"'));
  }
  for (const [, href] of page.matchAll(/<a\b[^>]*\bhref="([^"]+)"/g)) {
    const dest = new URL(href, origin + url);
    if (
      dest.origin !== origin ||
      (!href.startsWith("/") && !href.startsWith("#"))
    )
      continue;
    const target = docs.get(dest.pathname) ?? (await get(dest.pathname));
    if (dest.hash)
      assert(
        target.includes('id="' + dest.hash.slice(1) + '"'),
        slug + " -> " + href,
      );
    links++;
  }
}
assert.equal(cards.size, 25);
assert.equal(descriptions.size, 25);
const missing = await fetch("http://127.0.0.1:3880/unknown-page");
assert.equal(missing.status, 404);
assert((await missing.text()).includes("Page not found"));
const queries = {
  "lost phone": "/guide/troubleshooting#what-if-i-lose-a-phone",
  "seed phrase": "/guide/backup-and-recovery#create-and-back-up",
  "scan failed": "/guide/troubleshooting#the-scan-is-stuck",
  pairing: "/guide/connect-vizor-wallet#pair-the-phones",
  restore: "/guide/backup-and-recovery#restore-a-vault",
  "verify address": "/guide/receive-zcash#verify-the-receiving-qr",
  "quantum safe": "/guide/quantum-safe-funds#enable-receiving",
  "post-quantum": "/guide/quantum-safe-funds#enable-receiving",
  vault_protocol: "/developers/api-reference#vault_protocol",
};
for (const [query, expected] of Object.entries(queries)) {
  const results = JSON.parse(
    await get("/api/search?query=" + encodeURIComponent(query)),
  );
  assert.equal(results[0].url, expected);
  assert(results[0].preview);
  if (expected.startsWith(routes.bonsai + "#"))
    assert.equal(results[0].title, "Post-quantum funds");
}
const filtered = JSON.parse(
  await get("/api/search?query=pairing&section=Developers"),
);
assert(filtered.length && filtered.every((r) => r.section === "Developers"));
assert.equal(
  JSON.parse(await get("/api/search?query=pairing&current=Developers"))[0].url,
  "/developers/account-pairing#scan-the-account",
);
console.log({
  pages: pages.length,
  includes,
  links,
  cards: cards.size,
  queries: Object.keys(queries).length,
});
const screens = new Set();
for (const { html, raw } of pages) {
  for (const [, name] of raw.matchAll(
    /!\[[^\]]+\]\((screenshots\/gallery-[\w-]+-light\.png)/g,
  )) {
    assert(!screens.has(name), name);
    screens.add(name);
    for (const theme of ["light", "dark"]) {
      const file = name.replace("-light.png", "-" + theme + ".png");
      assert(html.includes('src="/' + file + '"'), file);
      const response = await fetch("http://127.0.0.1:3880/" + file);
      assert.equal(response.headers.get("content-type"), "image/png");
      assert.deepEqual(
        Buffer.from(await response.arrayBuffer()),
        readFileSync("public/" + file),
      );
    }
  }
}
console.log({ screens: screens.size });

const landing = docs.get("/");
assert.equal(
  (await fetch("http://127.0.0.1:3880/", { redirect: "manual" })).status,
  200,
);
assert(!landing.includes('id="nd-docs-layout"'));
for (const url of [routes.prepare, routes.introduction, routes.security]) {
  assert(landing.includes('href="' + url + '"'));
  assert(docs.get(url).includes('id="nd-docs-layout"'));
}
for (const [slug, page] of docs) {
  assert.match(page, /<link rel="icon" href="\/favicon\.ico/, slug);
  assert.match(
    page,
    /<link rel="apple-touch-icon" href="\/apple-icon\.png/,
    slug,
  );
  assert.match(page, /<meta name="description" content="[^"]+"/, slug);
  assert.match(
    page,
    /<meta name="twitter:card" content="summary_large_image"/,
    slug,
  );
}
for (const asset of ["favicon.ico", "apple-icon.png"]) {
  const response = await fetch("http://127.0.0.1:3880/" + asset);
  assert.equal(response.status, 200, asset);
  assert.match(response.headers.get("content-type"), /^image\//);
}
